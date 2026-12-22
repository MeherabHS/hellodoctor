#!/usr/bin/env bash
# Throwaway end-to-end test server (see compose.e2e.yml).
#   session.sh up     fresh secrets, start (pulls a missing image), wait until healthy
#   session.sh down   stop and delete everything: database, uploads, secrets
# Secrets live only in /tmp/hellodoctor-e2e for the session, never in the repo.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
state=/tmp/hellodoctor-e2e
compose=(docker compose -p hellodoctor-e2e -f "$here/compose.e2e.yml")

# Removes every container, volume and secret of the stack. Works without the
# session's secrets file too (WSL clears /tmp when it restarts), so a
# leftover database can never outlive its password.
teardown() {
  E2E_DB_PASSWORD=unused E2E_ENV_FILE=/dev/null "${compose[@]}" down -v --remove-orphans
  rm -rf "$state"
}

case "${1:-}" in
up)
  umask 077
  teardown
  mkdir -p "$state"
  rnd() { openssl rand -hex 24; }
  openssl genpkey -algorithm ed25519 -outform DER -out "$state/jwt.der" 2>/dev/null
  openssl pkey -in "$state/jwt.der" -inform DER -pubout -outform DER -out "$state/jwt.pub.der"
  db=$(rnd)
  cat > "$state/backend.env" <<EOF
ENVIRONMENT=development
HOST=0.0.0.0
PORT=8080
RUST_LOG=info
SEED_DEV_DATA=true
DATABASE_URL=postgres://hellodoctor:${db}@postgres:5432/hellodoctor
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
PUBLIC_API_BASE_URL=http://10.0.2.2:58280
# Placeholders: the backend requires Agora settings to start, but video calls
# cannot connect in this stack (no real Agora project).
AGORA_APP_ID=$(openssl rand -hex 16)
AGORA_APP_CERTIFICATE=$(openssl rand -hex 16)
JWT_ED25519_PRIVATE_KEY_B64=$(base64 -w0 "$state/jwt.der")
JWT_ED25519_PUBLIC_KEY_B64=$(base64 -w0 "$state/jwt.pub.der")
TOTP_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)
WEB_AUTH_ASSERTION_SECRET=$(rnd)
STORAGE_PROVIDER=local
STORAGE_LOCAL_ROOT=/var/lib/hellodoctor/storage
STORAGE_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)
ALLOWED_ORIGINS=http://localhost
DEV_AUTH_OTP_ENABLED=true
PASSWORD_RESET_ENABLED=true
RECOVERY_MODE=false
DEV_SIMULATION_ENABLED=true
TRUSTED_PROXY_IPS=
EOF
  rm -f "$state/jwt.der" "$state/jwt.pub.der"
  printf 'E2E_DB_PASSWORD=%s\nE2E_ENV_FILE=%s\n' "$db" "$state/backend.env" > "$state/compose.env"
  "${compose[@]}" --env-file "$state/compose.env" up -d --wait
  curl -fsS http://127.0.0.1:58280/healthz
  echo
  ;;
down)
  teardown
  ;;
*)
  echo "usage: $0 up|down" >&2
  exit 2
  ;;
esac
