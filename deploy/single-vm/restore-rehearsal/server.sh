# A throwaway server for the rehearsals in this folder; they source this file
# and set IMAGE before start_backend.
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "This runs only on GitHub's throwaway machine." >&2; exit 2; }

PG=hellodoctor-vm-postgres-1 REDIS=hellodoctor-vm-redis-1 BACKEND=hellodoctor-vm-backend-1
W="$RUNNER_TEMP/rehearsal"
mkdir -p "$W"
image_of() { sed -n "s/.*\${$1:-\([^}]*\)}.*/\1/p" ../compose.yml; }
PG_IMAGE="$(image_of POSTGRES_IMAGE)" REDIS_IMAGE="$(image_of REDIS_IMAGE)"

say() { printf '\n==== %s\n' "$*"; }
die() { echo "REHEARSAL FAILED: $*" >&2; exit 1; }
rnd() { openssl rand -hex 24; }
people() { python3 people.py "$W/people.json" "$@"; }
# Like the live database: a password even inside the container.
in_pg() { docker exec -i "$PG" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; $1"; }
sql() { in_pg 'psql -X -qtA -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' <<< "$1"; }

# A machine with an empty database, an empty Redis and empty folders; with the
# database password $1, or a new one.
empty_server() {
  DB_PASSWORD="${1:-$(rnd)}"
  printf '%s\n' POSTGRES_USER=hellodoctor_owner POSTGRES_DB=hellodoctor "POSTGRES_PASSWORD=$DB_PASSWORD" > "$W/compose.env"
  docker network create hellodoctor > /dev/null
  docker run -d --name "$PG" --network hellodoctor --network-alias postgres \
    -e POSTGRES_USER=hellodoctor_owner -e POSTGRES_DB=hellodoctor -e POSTGRES_PASSWORD="$DB_PASSWORD" \
    -e POSTGRES_INITDB_ARGS=--auth-local=scram-sha-256 \
    "$PG_IMAGE" postgres -c jit=off -c shared_preload_libraries=pg_stat_statements > /dev/null
  docker run -d --name "$REDIS" --network hellodoctor --network-alias redis "$REDIS_IMAGE" > /dev/null
  sudo install -d -m 0700 -o 10001 -g 10001 /srv/hellodoctor/storage /srv/hellodoctor/erasure
  for _ in $(seq 60); do
    if in_pg 'pg_isready -q -h 127.0.0.1 -U "$POSTGRES_USER"'; then return; fi
    sleep 1
  done
  die "PostgreSQL did not start"
}

# backend.env with new secrets, as on the first day, and the given lines.
settings() {
  openssl genpkey -algorithm ed25519 -outform DER -out "$W/jwt" 2> /dev/null
  openssl pkey -in "$W/jwt" -inform DER -pubout -outform DER -out "$W/jwt.pub"
  cat > "$W/backend.env" <<EOF
ENVIRONMENT=development
HOST=0.0.0.0
PORT=8080
RUST_LOG=warn
DATABASE_URL=postgres://hellodoctor_owner:$DB_PASSWORD@postgres:5432/hellodoctor
APP_DB_HOST=postgres
APP_DB_PORT=5432
APP_DB_NAME=hellodoctor
DB_API_ROLE_PASSWORD=$(rnd)
DB_AUTH_WORKER_PASSWORD=$(rnd)
DB_PAYMENT_WORKER_PASSWORD=$(rnd)
DB_SYSTEM_WORKER_PASSWORD=$(rnd)
DB_FINANCE_WORKER_PASSWORD=$(rnd)
DB_POOL_MAX_CONNECTIONS_PER_ROLE=5
MAX_ACTIVE_USERS=15000
GLOBAL_IP_RATE_LIMIT_PER_MIN=100000
REDIS_URL=redis://redis:6379
AGORA_APP_ID=$(openssl rand -hex 16)
AGORA_APP_CERTIFICATE=$(openssl rand -hex 16)
JWT_ED25519_PRIVATE_KEY_B64=$(base64 -w0 "$W/jwt")
JWT_ED25519_PUBLIC_KEY_B64=$(base64 -w0 "$W/jwt.pub")
TOTP_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)
WEB_AUTH_ASSERTION_SECRET=$(rnd)
STORAGE_PROVIDER=local
STORAGE_LOCAL_ROOT=/var/lib/hellodoctor/storage
EXTERNAL_ERASURE_JOURNAL_PATH=/var/lib/hellodoctor/erasure/erasure.journal
ALLOWED_ORIGINS=http://localhost
DEV_AUTH_OTP_ENABLED=true
DEV_SIMULATION_ENABLED=false
TRUSTED_PROXY_IPS=
EOF
  printf '%s\n' "$@" >> "$W/backend.env"
}

start_backend() {
  local asked
  asked="$(date +%s)"
  docker rm -f "$BACKEND" > /dev/null 2>&1 || true
  docker run -d --name "$BACKEND" --network hellodoctor -p 127.0.0.1:18080:8080 --env-file "$W/backend.env" \
    -v /srv/hellodoctor/storage:/var/lib/hellodoctor/storage \
    -v /srv/hellodoctor/erasure:/var/lib/hellodoctor/erasure "$IMAGE" > /dev/null
  for _ in $(seq 60); do
    if curl -fsS http://127.0.0.1:18080/healthz > /dev/null 2>&1; then
      echo "the server answers after $(($(date +%s) - asked)) seconds"
      return
    fi
    sleep 2
  done
  docker logs --tail 60 "$BACKEND"
  die "the server did not start"
}
