#!/usr/bin/env bash
# Rehearses losing the whole server, with invented people only: two nights of
# the real backup scripts and the real download to "the operator's PC", then a
# new server built from nothing but that folder, by the steps in
# ../offsite-pull/README.md ("Restore"). It proves the method and the written
# steps, never the backups of the live server.
#
# Run by .github/workflows/restore-rehearsal.yml:  BACKEND_IMAGE=... rehearse.sh
set -euo pipefail
# It installs services, makes a user and deletes /srv/hellodoctor.
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "This runs only on GitHub's throwaway machine." >&2; exit 2; }
cd "$(dirname "$0")"

IMAGE="${BACKEND_IMAGE:?set the backend image}"
PG=hellodoctor-vm-postgres-1 REDIS=hellodoctor-vm-redis-1 BACKEND=hellodoctor-vm-backend-1
DUMPS=/var/backups/hellodoctor
W="$RUNNER_TEMP/rehearsal" PC="$RUNNER_TEMP/rehearsal/pc" KEY="$RUNNER_TEMP/rehearsal/pc-keys"
mkdir -p "$W" "$PC" "$KEY"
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
  docker rm -f "$BACKEND" > /dev/null 2>&1 || true
  docker run -d --name "$BACKEND" --network hellodoctor -p 127.0.0.1:18080:8080 --env-file "$W/backend.env" \
    -v /srv/hellodoctor/storage:/var/lib/hellodoctor/storage \
    -v /srv/hellodoctor/erasure:/var/lib/hellodoctor/erasure "$IMAGE" > /dev/null
  for _ in $(seq 60); do
    if curl -fsS http://127.0.0.1:18080/healthz > /dev/null 2>&1; then return; fi
    sleep 2
  done
  docker logs --tail 60 "$BACKEND"
  die "the server did not start"
}

# The steps of ../nightly-dump/README.md and ../offsite-pull/README.md.
install_backups() {
  sudo install -d -m 0700 /etc/hellodoctor
  sudo install -m 0600 "$W/backend.env" "$W/compose.env" /etc/hellodoctor/
  echo 'BACKUP_RESTORE_TEST_DAY=always' | sudo tee /etc/default/hellodoctor-db-dump > /dev/null
  sudo bash ../offsite-pull/setup-droplet.sh "$(cat "$KEY/pull.pub")" "$KEY/backup-cert.pem" > /dev/null
  sudo install -m 0750 ../nightly-dump/hellodoctor-nightly-db-dump.sh /usr/local/bin/
  sudo install -m 0644 ../nightly-dump/hellodoctor-db-dump.service /etc/systemd/system/
  sudo systemctl daemon-reload
}

# One night: the backup on the server, then the download by the PC. Sets NIGHT.
night() {
  # A backup is named after its minute: wait for one that neither the server nor the PC has.
  local name
  while name="hellodoctor-$(TZ=Africa/Nairobi date +%Y-%m-%d_%H%M).dump"
    sudo test -e "$DUMPS/$name" || [ -e "$PC/$name.enc" ]; do sleep 5; done
  sudo systemctl start hellodoctor-db-dump.service \
    || { sudo journalctl -u hellodoctor-db-dump.service -n 40 --no-pager; die "the nightly backup"; }
  sudo journalctl -u hellodoctor-db-dump.service -n 12 --no-pager -o cat
  AFYA_BACKUP_DEST="$PC" AFYA_BACKUP_REMOTE=hdbackup@127.0.0.1 AFYA_BACKUP_SSH_KEY="$KEY/pull" \
    AFYA_BACKUP_DECRYPT_KEY="$KEY/backup-key.pem" AFYA_BACKUP_CERT="$KEY/backup-cert.pem" \
    bash ../offsite-pull/pull-backups.sh
  NIGHT="$(basename "$(find "$PC" -maxdepth 1 -name '*.dump.enc' | sort | tail -n 1)" .dump.enc)"
}

# Every row of every table, every table, rule and right, and every role.
fingerprint() {
  sql "SELECT format('SELECT %L, count(*), md5(coalesce(string_agg(t::text, chr(10) ORDER BY t::text), '''')) FROM %I.%I t',
         schemaname || '.' || tablename, schemaname, tablename)
       FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1 \gexec"
  sql "SELECT schemaname, sequencename, last_value FROM pg_sequences ORDER BY 1, 2"
  sql "SELECT rolname, rolsuper, rolbypassrls, rolinherit, rolcreaterole, rolcreatedb, rolcanlogin, rolconfig
         FROM pg_roles WHERE rolname !~ '^pg_' ORDER BY 1"
  in_pg 'pg_dump --schema-only -U "$POSTGRES_USER" -d "$POSTGRES_DB"' | grep -vE '^\\(un)?restrict ' \
    | python3 same_rules.py | sort
}

lose_server() {
  docker rm -f -v "$BACKEND" "$REDIS" "$PG" > /dev/null
  docker network rm hellodoctor > /dev/null
  sudo rm -rf /srv/hellodoctor /etc/hellodoctor "$DUMPS" "$DUMPS-offsite" /var/lib/hellodoctor-backup-status
}

open_file() {
  openssl cms -decrypt -binary -inform DER -in "$PC/$1.enc" -inkey "$KEY/backup-key.pem" -recip "$KEY/backup-cert.pem"
}

# A new server from the PC's folder: the database of night $1, the uploaded
# files, and the settings and the record of erased accounts of night $2.
restore() {
  rm -rf "$W/recovery"; mkdir "$W/recovery"
  open_file "$2.recovery.tar.xz" | xz -d | tar -C "$W/recovery" -xf -
  empty_server "$(sed -n 's/^POSTGRES_PASSWORD=//p' "$W/recovery/settings/compose.env")"
  open_file "$1.globals.sql" | in_pg 'psql -X -q -U "$POSTGRES_USER" -d postgres' 2> "$W/roles.err" || true
  if grep ERROR "$W/roles.err" | grep -v 'role "hellodoctor_owner" already exists'; then die "the roles"; fi
  open_file "$1.dump" \
    | in_pg 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --exit-on-error' || die "the database"
  sudo cp -r "$PC/files/." /srv/hellodoctor/storage/
  sudo cp -r "$W/recovery/erasure/." /srv/hellodoctor/erasure/
  sudo chown -R 10001:10001 /srv/hellodoctor/storage /srv/hellodoctor/erasure
  sudo find /srv/hellodoctor/storage /srv/hellodoctor/erasure -type d -exec chmod 0700 {} +
  sudo find /srv/hellodoctor/storage /srv/hellodoctor/erasure -type f -exec chmod 0644 {} +
}

# Closed first, to erase again whoever was erased after the backup; then open.
open_server() {
  local token
  token="$(rnd)"
  [ "$(grep -cxFf "$W/recovery/keys.txt" "$W/recovery/settings/backend.env")" = "$(wc -l < "$W/recovery/keys.txt")" ] \
    || die "the saved settings do not hold the keys that were in use"
  grep -vE '^(SEED_DEV_DATA|RECOVERY_MODE)=' "$W/recovery/settings/backend.env" > "$W/backend.env"
  printf '%s\n' SEED_DEV_DATA=false RECOVERY_MODE=true RECOVERY_INSTANCE_ID=rehearsal \
    "RECOVERY_OPERATOR_TOKEN_SHA256=$(printf %s "$token" | sha256sum | cut -d' ' -f1)" >> "$W/backend.env"
  start_backend
  people refused 503 ada
  sed -i 's/^RECOVERY_MODE=.*/RECOVERY_MODE=false/' "$W/backend.env"
  RECOVERY_OPERATOR_TOKEN="$token" docker exec -e RECOVERY_OPERATOR_TOKEN "$BACKEND" \
    /app/dr_reconcile --recovery-instance-id rehearsal --recovery-point "$1" || die "erasing again"
  start_backend
}

# The database and Redis restart, as after an update of either: the running
# server has to find them again by itself.
restart_stores() {
  local started
  started="$(docker inspect -f '{{.State.StartedAt}}' "$BACKEND")"
  docker restart "$PG" "$REDIS" > /dev/null
  for _ in $(seq 60); do
    if curl -fsS http://127.0.0.1:18080/healthz > /dev/null 2>&1; then break; fi
    sleep 1
  done
  # One code a minute per person, and Redis still knows about the last one.
  sleep 60
  people present ada carol
  [ "$started" = "$(docker inspect -f '{{.State.StartedAt}}' "$BACKEND")" ] || die "the server had to restart, too"
}

# ../watchdog on real containers whose health check fails or passes on demand.
part() {
  docker run -d --name "watched-$1" --label com.docker.compose.project=watched --label "com.docker.compose.service=$1" \
    --health-cmd "test ! -e /tmp/sick" --health-interval 1s --health-retries 2 "$REDIS_IMAGE" > /dev/null
}
starts() { docker inspect -f '{{.State.StartedAt}}' "watched-$1"; }
sicken() {
  docker exec "watched-$1" touch /tmp/sick
  for _ in $(seq 30); do
    if [ "$(docker inspect -f '{{.State.Health.Status}}' "watched-$1")" = unhealthy ]; then return; fi
    sleep 1
  done
  die "watched-$1 never became unhealthy"
}
watch() { COMPOSE_PROJECT=watched WATCHDOG_STATE_DIR="$W/watchdog" bash ../watchdog/hellodoctor-watchdog.sh; }
try_watchdog() {
  local web api
  part backend; part doctor-web; part redis
  [ -z "$(watch)" ] || die "the watchdog acted on healthy parts"
  web="$(starts doctor-web)" api="$(starts backend)"
  sicken backend
  watch | tee "$W/said" | grep -q 'backend .* was restarted' || die "a hung part was not restarted: $(cat "$W/said")"
  [ "$(starts backend)" != "$api" ] && [ "$(starts doctor-web)" = "$web" ] || die "the wrong part was restarted"
  # The file that makes it sick is still there.
  api="$(starts backend)"; sicken backend
  watch | grep -q 'still not answering' || die "a restart that did not help was not reported"
  [ -z "$(watch)" ] && [ "$(starts backend)" = "$api" ] || die "a part was restarted again and again"
  rm -rf "$W/watchdog"; sicken redis
  watch | grep -q 'redis .* Nothing was restarted' || die "a sick store was not reported"
  [ "$(starts backend)" = "$api" ] || die "something was restarted although Redis was sick"
  docker rm -f -v watched-backend watched-doctor-web watched-redis > /dev/null
}

say "A part that no longer answers"
try_watchdog

say "The operator's PC makes its keys"
openssl genrsa -out "$KEY/backup-key.pem" 4096 2> /dev/null
openssl req -x509 -new -key "$KEY/backup-key.pem" -out "$KEY/backup-cert.pem" -days 30 -subj "/CN=rehearsal"
ssh-keygen -q -t ed25519 -N "" -f "$KEY/pull" -C rehearsal
command -v sshd > /dev/null || { sudo apt-get update -qq && sudo apt-get install -y -qq openssh-server; }
sudo systemctl start ssh
mkdir -p ~/.ssh && ssh-keyscan -t ed25519 127.0.0.1 >> ~/.ssh/known_hosts 2> /dev/null

say "The old server, with invented people"
empty_server
settings SEED_DEV_DATA=true RECOVERY_MODE=false "STORAGE_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)" \
  "EXTERNAL_ERASURE_JOURNAL_HMAC_KEY_B64=$(openssl rand -base64 32)" \
  "EXTERNAL_ERASURE_JOURNAL_ANCHOR_KEY_B64=$(openssl rand -base64 32)" EXTERNAL_ERASURE_JOURNAL_KEY_VERSION=v1
start_backend
people arrive
install_backups
night
first="$NIGHT"

say "The next day: Ben is erased, Carol arrives"
people change
for _ in $(seq 40); do
  if sudo grep -qs COMPLETED /srv/hellodoctor/erasure/erasure.journal; then break; fi
  sleep 5
done
sudo grep -qs COMPLETED /srv/hellodoctor/erasure/erasure.journal || die "the erasure was not recorded outside the database"
# Stopped, so that nothing is written between measuring and the backup.
docker stop "$BACKEND" > /dev/null
fingerprint > "$W/old"
night
second="$NIGHT"
echo "$(grep -c '^public\.' "$W/old") tables measured, $(find "$PC/files" -type f | wc -l) uploaded files on the PC"

say "The server is lost; a new one from the newest backup"
lose_server
SECONDS=0
restore "$second" "$second"
fingerprint > "$W/new"
diff "$W/old" "$W/new" || die "the restored database is not the same"
echo "database: every table, rule, right and role is the same"
open_server "$second"
echo "restored and open after $SECONDS seconds"
people present ada carol
people refused 401 ben

say "The database and Redis restart while the server runs"
restart_stores

say "The new server makes backups again"
install_backups
night
[ "$NIGHT" != "$second" ] || die "the PC did not fetch the new server's backup"

say "Lost again, and only the database of the first night is usable"
lose_server
restore "$first" "$second"
[ "$(sql "SELECT count(*) FROM users WHERE email LIKE 'ben.%' AND is_active")" = 1 ] || die "Ben should be in the older backup"
open_server "$first"
people present ada
people refused 401 ben
left="$(sql "SELECT (SELECT count(*) FROM users WHERE email LIKE 'ben.%') + (SELECT count(*) FROM patient_profiles WHERE full_name LIKE 'Ben %')")"
[ "$left" = 0 ] || die "Ben's details came back with the older backup"
echo "ben: erased again"

say "REHEARSAL PASSED"
