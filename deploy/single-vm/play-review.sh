#!/usr/bin/env bash
# Google Play review accounts on the DigitalOcean droplet (docs/PLAY_REVIEW_ACCESS.md).
#
# Run from deploy/single-vm, after the backend with migration
# 20261222000027_play_review_accounts is running:
#
#   sudo bash play-review.sh enable <patient-email> <doctor-email> <peer-email>
#   sudo bash play-review.sh status
#   sudo bash play-review.sh disable
#
# enable: flags the three accounts (users.is_play_review), writes the
#   PLAY_REVIEW_* lines to the backend env file (asks for the 6-digit code;
#   it is never stored in the repository) and recreates the backend.
# disable: removes the PLAY_REVIEW_* lines and recreates the backend. The
#   accounts stay flagged, so they stay fenced off from real users.
set -euo pipefail

COMPOSE_ENV=/etc/hellodoctor/compose.env
cd "$(dirname "$0")"
C=(docker compose --env-file "$COMPOSE_ENV" -f compose.yml -f compose.digitalocean.yml)

setting() { grep -E "^$1=" "$COMPOSE_ENV" | tail -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//'; }
PGUSER=$(setting POSTGRES_USER)
PGDB=$(setting POSTGRES_DB)
ENV_FILE=$(setting BACKEND_ENV_FILE)
[ -n "$PGUSER" ] && [ -n "$PGDB" ] && [ -n "$ENV_FILE" ] || {
  echo "POSTGRES_USER, POSTGRES_DB and BACKEND_ENV_FILE must be set in $COMPOSE_ENV" >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "Backend env file $ENV_FILE not found" >&2; exit 1; }

sql() { "${C[@]}" exec -T postgres psql -v ON_ERROR_STOP=1 -U "$PGUSER" -d "$PGDB" -X "$@"; }

show_accounts() {
  sql -c "SELECT email, role, is_active, is_play_review FROM users WHERE is_play_review ORDER BY role;"
}

recreate_backend() {
  "${C[@]}" up -d --no-deps --force-recreate backend
  echo "Waiting for the backend to report healthy..."
  for _ in $(seq 1 60); do
    state=$("${C[@]}" ps --format '{{.Health}}' backend 2>/dev/null || true)
    [ "$state" = "healthy" ] && { echo "backend: healthy"; return 0; }
    sleep 5
  done
  echo "The backend did not become healthy; recent log:" >&2
  "${C[@]}" logs --tail 40 backend >&2
  exit 1
}

remove_settings() {
  cp -p "$ENV_FILE" "$ENV_FILE.bak.$(date +%Y%m%d%H%M%S)"
  sed -i '/^PLAY_REVIEW_ACCOUNTS=/d;/^PLAY_REVIEW_CODE=/d;/^PLAY_REVIEW_UNTIL=/d' "$ENV_FILE"
}

case "${1:-}" in
  enable)
    [ "$#" -eq 4 ] || { echo "usage: $0 enable <patient-email> <doctor-email> <peer-email>" >&2; exit 2; }
    patient=$(echo "$2" | tr '[:upper:]' '[:lower:]')
    doctor=$(echo "$3" | tr '[:upper:]' '[:lower:]')
    peer=$(echo "$4" | tr '[:upper:]' '[:lower:]')
    for email in "$patient" "$doctor" "$peer"; do
      [[ "$email" =~ ^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]+$ ]] || { echo "Not an email address: $email" >&2; exit 1; }
    done

    has_column=$(sql -tAc "SELECT count(*) FROM information_schema.columns WHERE table_name='users' AND column_name='is_play_review';")
    [ "$has_column" = "1" ] || {
      echo "Migration 20261222000027 is not applied yet: deploy the new backend image first." >&2; exit 1; }

    # Each address must be an existing account with the expected role.
    for pair in "$patient:PATIENT" "$doctor:DOCTOR" "$peer:PEER"; do
      email=${pair%:*}; role=${pair##*:}
      found=$(sql -tAc "SELECT role::text FROM users WHERE lower(email) = '$email';")
      [ "$found" = "$role" ] || {
        echo "$email: expected a $role account, found '${found:-none}'. Create it in the app first." >&2; exit 1; }
    done

    read -rsp "6-digit review code (not shown): " code; echo
    [[ "$code" =~ ^[0-9]{6}$ ]] || { echo "The code must be exactly 6 digits." >&2; exit 1; }
    default_until=$(date -u -d '+30 days' +%Y-%m-%dT21:00:00Z)
    read -rp "Review window ends [$default_until]: " until
    until=${until:-$default_until}

    sql -c "UPDATE users SET is_play_review = true WHERE lower(email) IN ('$patient', '$doctor', '$peer');"
    show_accounts

    remove_settings
    {
      echo "PLAY_REVIEW_ACCOUNTS=$patient,$doctor,$peer"
      echo "PLAY_REVIEW_CODE=$code"
      echo "PLAY_REVIEW_UNTIL=$until"
    } >> "$ENV_FILE"
    echo "Wrote PLAY_REVIEW_* to $ENV_FILE (a backup is next to it)."
    recreate_backend
    echo
    echo "Next: approve the review doctor and Peer Navigator in Admin, open demo slots,"
    echo "then sign in to both apps with the code to check it works."
    ;;
  disable)
    remove_settings
    echo "Removed PLAY_REVIEW_* from $ENV_FILE."
    recreate_backend
    ;;
  status)
    show_accounts
    echo "Backend env file:"
    grep -E '^PLAY_REVIEW_(ACCOUNTS|UNTIL)=' "$ENV_FILE" || echo "  (no PLAY_REVIEW settings: the fixed code is off)"
    if grep -qE '^PLAY_REVIEW_CODE=' "$ENV_FILE"; then echo "PLAY_REVIEW_CODE is set (not shown)."; fi
    ;;
  *)
    echo "usage: $0 enable <patient-email> <doctor-email> <peer-email> | status | disable" >&2
    exit 2
    ;;
esac
