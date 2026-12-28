#!/usr/bin/env bash
# Measures how many people the live server's limits can carry: PostgreSQL,
# Redis, the API and the proxy with the CPU and memory limits of
# ../compose.digitalocean.yml, 10,000 invented patients, rising traffic.
#
# Run by .github/workflows/load-test.yml:
#   BACKEND_IMAGE=... LOADGEN_IMAGE=... LOAD_OUT=<folder with capacity_test> run.sh
set -euo pipefail
# It creates volumes and folders and overloads the machine on purpose.
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "This runs only on GitHub's throwaway machine." >&2; exit 2; }
cd "$(dirname "$0")/.."

export BACKEND_RUNTIME_IMAGE="${BACKEND_IMAGE:?}" LOADGEN_IMAGE="${LOADGEN_IMAGE:?}" LOAD_OUT="${LOAD_OUT:?}"
export OPEN_VISITS=150 STEP_SECS="${STEP_SECS:-180}"
export RPS_STEPS="${RPS_STEPS:-10,20,30,40,60,80,120}" UPLOAD_STEPS="${UPLOAD_STEPS:-0.1,0.1,0.2,0.2,0.3,0.4,0.5}"
W="$RUNNER_TEMP/load-test"
mkdir -p "$W"
rnd() { openssl rand -hex 24; }

export POSTGRES_USER=postgres POSTGRES_DB=hellodoctor POSTGRES_PASSWORD
POSTGRES_PASSWORD="$(rnd)"
export BACKEND_ENV_FILE="$W/backend.env" STORAGE_HOST_DIR="$W/storage" ERASURE_JOURNAL_DIR="$W/erasure"
export API_HOST=api.localhost ADMIN_HOST=admin.localhost DOCTOR_HOST=doctor.localhost ACME_EMAIL=test@example.invalid
# The two websites are not started; compose.yml still wants their settings.
export ADMIN_WEB_IMAGE=unused DOCTOR_WEB_IMAGE=unused WEB_PROXY_SECRET=unused TURNSTILE_SITE_KEY=unused
export TURNSTILE_SECRET_KEY=unused WEB_AUTH_ASSERTION_SECRET=unused
export POSTGRES_VOLUME=load-pg REDIS_VOLUME=load-redis CADDY_DATA_VOLUME=load-caddy CADDY_CONFIG_VOLUME=load-caddy-config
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

echo "== Invented people"
SEEDS=../../services/backend/scripts
for f in seed_capacity_dataset seed_capacity_dataset_scaleup_10k seed_capacity_peers; do psql < "$SEEDS/$f.sql" > "$W/$f.log"; done
psql -v visits="$OPEN_VISITS" < load-test/open_visits.sql
# A server that has been running for a while, not one that has just been filled.
psql -c 'VACUUM' -c 'CHECKPOINT' -c 'CREATE EXTENSION IF NOT EXISTS pg_stat_statements' -c 'SELECT pg_stat_statements_reset()' > /dev/null

rows() { psql -tA -c "SELECT json_build_object('bookings', (SELECT count(*) FROM appointments),
  'chat_messages', (SELECT count(*) FROM chat_messages), 'peer_messages', (SELECT count(*) FROM peer_messages))"; }
rows > "$W/rows-before.json"

echo "== Load"
python3 load-test/usage.py "$LOAD_OUT/usage.csv" "$W/stop" \
  $(for s in postgres redis backend proxy; do echo "$s=$("${DC[@]}" ps -q "$s")"; done) &
USAGE=$!
code=0
"${DC[@]}" run --rm -T --no-deps loadgen > "$LOAD_OUT/load.log" 2>&1 || code=$?
tail -n 40 "$LOAD_OUT/load.log"
touch "$W/stop"
wait "$USAGE"
rows > "$W/rows-after.json"

for s in postgres redis backend proxy; do
  docker inspect -f "{\"service\": \"$s\", \"restarts\": {{.RestartCount}}, \"out_of_memory\": {{.State.OOMKilled}}}" "$("${DC[@]}" ps -aq "$s")"
done > "$LOAD_OUT/containers.jsonl"
psql -tA -F ' | ' -c "SELECT calls, round(total_exec_time) AS total_ms, round(mean_exec_time::numeric, 1) AS mean_ms,
  regexp_replace(left(query, 110), '\s+', ' ', 'g') FROM pg_stat_statements ORDER BY total_exec_time DESC LIMIT 15" > "$LOAD_OUT/statements.txt" || true
"${DC[@]}" logs --no-color --no-log-prefix backend > "$LOAD_OUT/backend.log" 2>&1 || true
[ "$code" = 0 ] || { echo "The load program stopped with code $code" >&2; exit "$code"; }

python3 load-test/verdict.py "$LOAD_OUT" "$W/rows-before.json" "$W/rows-after.json"
