#!/usr/bin/env bash
# How much work 20 Admins at once give the server: PostgreSQL, Redis, the API
# and the proxy with the CPU and memory limits of ../compose.digitalocean.yml,
# ten months of an invented programme (history.sql), and every situation of
# pressure.py one after the other.
#
# Run by .github/workflows/admin-pressure.yml:  BACKEND_IMAGE=... OUT=<folder> run.sh
set -euo pipefail
# It creates volumes and folders and overloads the machine on purpose.
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "This runs only on GitHub's throwaway machine." >&2; exit 2; }
cd "$(dirname "$0")/.."

export BACKEND_RUNTIME_IMAGE="${BACKEND_IMAGE:?}" OUT="${OUT:?}"
# ../load-test/compose.load-test.yml has the same settings; its load program is not started.
export LOADGEN_IMAGE=unused LOAD_OUT="$OUT" OPEN_VISITS=0 RPS_STEPS=0 UPLOAD_STEPS=0 STEP_SECS=0
W="$RUNNER_TEMP/admin-pressure"
mkdir -p "$W" "$OUT"
rnd() { openssl rand -hex 24; }

export POSTGRES_USER=postgres POSTGRES_DB=hellodoctor POSTGRES_PASSWORD
POSTGRES_PASSWORD="$(rnd)"
export BACKEND_ENV_FILE="$W/backend.env" STORAGE_HOST_DIR="$W/storage" ERASURE_JOURNAL_DIR="$W/erasure"
export API_HOST=api.localhost ADMIN_HOST=admin.localhost DOCTOR_HOST=doctor.localhost ACME_EMAIL=test@example.invalid
# The two websites are not started; compose.yml still wants their settings.
export ADMIN_WEB_IMAGE=unused DOCTOR_WEB_IMAGE=unused WEB_PROXY_SECRET=unused TURNSTILE_SITE_KEY=unused
export TURNSTILE_SECRET_KEY=unused WEB_AUTH_ASSERTION_SECRET=unused
export POSTGRES_VOLUME=pressure-pg REDIS_VOLUME=pressure-redis CADDY_DATA_VOLUME=pressure-caddy CADDY_CONFIG_VOLUME=pressure-caddy-config
for v in "$POSTGRES_VOLUME" "$REDIS_VOLUME" "$CADDY_DATA_VOLUME" "$CADDY_CONFIG_VOLUME"; do docker volume create "$v" > /dev/null; done
sudo install -d -m 0700 -o 10001 -g 10001 "$STORAGE_HOST_DIR" "$ERASURE_JOURNAL_DIR"

openssl genpkey -algorithm ed25519 -outform DER -out "$W/jwt"
openssl pkey -in "$W/jwt" -inform DER -pubout -outform DER -out "$W/jwt.pub"
cat > "$BACKEND_ENV_FILE" <<ENV
RUST_LOG=warn
DATABASE_URL=postgres://postgres:$POSTGRES_PASSWORD@postgres:5432/hellodoctor
DB_API_ROLE_PASSWORD=$(rnd)
DB_AUTH_WORKER_PASSWORD=$(rnd)
DB_PAYMENT_WORKER_PASSWORD=$(rnd)
DB_SYSTEM_WORKER_PASSWORD=$(rnd)
DB_FINANCE_WORKER_PASSWORD=$(rnd)
DB_POOL_MAX_CONNECTIONS_PER_ROLE=10
AGORA_APP_ID=$(openssl rand -hex 16)
AGORA_APP_CERTIFICATE=$(openssl rand -hex 16)
JWT_ED25519_PRIVATE_KEY_B64=$(base64 -w0 "$W/jwt")
JWT_ED25519_PUBLIC_KEY_B64=$(base64 -w0 "$W/jwt.pub")
TOTP_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)
STORAGE_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)
EXTERNAL_ERASURE_JOURNAL_HMAC_KEY_B64=$(openssl rand -base64 32)
EXTERNAL_ERASURE_JOURNAL_ANCHOR_KEY_B64=$(openssl rand -base64 32)
EXTERNAL_ERASURE_JOURNAL_KEY_VERSION=v1
WEB_AUTH_ASSERTION_SECRET=$(rnd)
RECOVERY_MODE=false
ENV

DC=(docker compose -f compose.yml -f compose.digitalocean.yml -f load-test/compose.load-test.yml)
psql() { "${DC[@]}" exec -T postgres psql -X -q -v ON_ERROR_STOP=1 -U postgres -d hellodoctor "$@"; }

echo "== Starting the server"
"${DC[@]}" up -d --wait --wait-timeout 180 postgres redis backend proxy

echo "== Invented programme"
# The server has made the tables. It is stopped while they are filled, so that
# none of its jobs works on tables the database does not know the size of yet.
"${DC[@]}" stop proxy backend
SEEDS=../../services/backend/scripts
for f in seed_capacity_dataset seed_capacity_dataset_scaleup_10k seed_capacity_peers; do psql < "$SEEDS/$f.sql" > "$W/$f.log"; done
psql < admin-pressure/history.sql
psql -c 'VACUUM ANALYZE' -c 'CHECKPOINT' -c 'CREATE EXTENSION IF NOT EXISTS pg_stat_statements' > /dev/null
"${DC[@]}" up -d --wait --wait-timeout 180 backend proxy

psql < admin-pressure/plans.sql 2>&1 | cut -c1-230

echo "== Situations"
id() { "${DC[@]}" ps -q "$1"; }
proxy="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(id proxy)" | cut -d' ' -f1)"
python3 admin-pressure/pressure.py "$W/jwt" "$OUT/report.md" "$(id postgres)" "$(id backend)" "$proxy"
