#!/usr/bin/env bash
# Google Play review accounts on the DigitalOcean droplet (docs/PLAY_REVIEW_ACCESS.md).
#
# Run on the droplet, after the backend with migration
# 20261222000027_play_review_accounts is running:
#
#   sudo bash play-review.sh enable <patient-email> <doctor-email> <peer-email>
#   sudo bash play-review.sh status
#   sudo bash play-review.sh disable
#
# enable: validates the code and end date with the server's own rules, flags
#   the three accounts (users.is_play_review) in one transaction that is rolled
#   back if any of them is already linked to a real user, writes the
#   PLAY_REVIEW_* lines to the backend env file (the code is typed in, never
#   stored in the repository) and recreates the backend. If the backend does
#   not come back healthy on the same networks, the env file is restored.
# disable: removes the PLAY_REVIEW_* lines and recreates the backend. The
#   accounts stay flagged, so they stay fenced off from real users.
#
# Compose: the production wrapper /usr/local/sbin/hellodoctor-compose is used
# when it exists, so the backend is recreated with exactly the production
# overlays (Redis authentication, network segmentation). Without it the plain
# compose files in this directory are used. Override with HELLODOCTOR_COMPOSE.
#
# Database: psql runs inside the postgres container and authenticates over TCP
# with that container's own POSTGRES_USER/POSTGRES_PASSWORD/POSTGRES_DB, read
# there. No password is put on this host's command line or printed.
set -euo pipefail

cd "$(dirname "$0")"
COMPOSE_ENV=${HELLODOCTOR_COMPOSE_ENV:-/etc/hellodoctor/compose.env}
WRAPPER=${HELLODOCTOR_COMPOSE:-/usr/local/sbin/hellodoctor-compose}
if [ -x "$WRAPPER" ]; then
  C=("$WRAPPER")
else
  C=(docker compose --env-file "$COMPOSE_ENV" -f compose.yml -f compose.digitalocean.yml)
fi
MAX_DAYS=60

setting() { [ -f "$COMPOSE_ENV" ] && grep -E "^$1=" "$COMPOSE_ENV" | tail -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' || true; }
ENV_FILE=${BACKEND_ENV_FILE:-$(setting BACKEND_ENV_FILE)}
[ -n "$ENV_FILE" ] || { echo "Set BACKEND_ENV_FILE (or put it in $COMPOSE_ENV)." >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "Backend env file $ENV_FILE not found." >&2; exit 1; }

# psql inside the postgres container, authenticated with that container's own
# credentials. SQL arrives on stdin; extra arguments go to psql.
sql() {
  "${C[@]}" exec -T postgres sh -c \
    'PGPASSWORD="$POSTGRES_PASSWORD" exec psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -X -v ON_ERROR_STOP=1 -q "$@"' \
    psql "$@"
}

show_accounts() {
  sql <<'SQL'
SELECT u.email, u.role, u.is_active, u.is_play_review,
       COALESCE(d.professional_verification_status::text, p.approval_status, '') AS approval
  FROM users u
  LEFT JOIN doctor_profiles d ON d.user_id = u.id
  LEFT JOIN peer_profiles p ON p.user_id = u.id
 WHERE u.is_play_review
 ORDER BY u.role;
SQL
}

backend_container() { "${C[@]}" ps -q backend 2>/dev/null | head -1; }
backend_networks() {
  local id; id=$(backend_container)
  [ -n "$id" ] && docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$id" | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' '
}

wait_healthy() {
  for _ in $(seq 1 60); do
    local id; id=$(backend_container)
    if [ -n "$id" ] && [ "$(docker inspect -f '{{.State.Health.Status}}' "$id" 2>/dev/null)" = healthy ]; then
      return 0
    fi
    sleep 5
  done
  return 1
}

# Recreates the backend and checks it is healthy on the same networks.
# On failure, restores $1 (the env-file backup) and recreates again.
recreate_backend() {
  local backup=$1 before after
  before=$(backend_networks || true)
  "${C[@]}" up -d --no-deps --force-recreate backend
  echo "Waiting for the backend to report healthy..."
  if wait_healthy; then
    after=$(backend_networks || true)
    if [ -n "$before" ] && [ "$before" != "$after" ]; then
      echo "Backend networks changed ($before -> $after); restoring the previous env file." >&2
    else
      echo "backend: healthy (networks: ${after:-unknown})"
      return 0
    fi
  else
    echo "The backend did not become healthy; recent log:" >&2
    "${C[@]}" logs --tail 40 backend >&2 || true
    echo "Restoring the previous env file." >&2
  fi
  cp -p "$backup" "$ENV_FILE"
  "${C[@]}" up -d --no-deps --force-recreate backend
  wait_healthy && echo "Previous configuration restored; backend healthy." >&2
  exit 1
}

backup_env() {
  local backup; backup="$ENV_FILE.bak.$(date +%Y%m%d%H%M%S)"
  cp -p "$ENV_FILE" "$backup"
  echo "$backup"
}

remove_settings() {
  sed -i '/^PLAY_REVIEW_ACCOUNTS=/d;/^PLAY_REVIEW_CODE=/d;/^PLAY_REVIEW_UNTIL=/d' "$ENV_FILE"
}

# The server's own rules (src/config.rs validate_play_review); a value it
# would refuse must never reach the env file, or the backend would not start.
valid_code() {
  local c=$1 i up=1 down=1
  [[ "$c" =~ ^[0-9]{6}$ ]] || return 1
  [ -z "${c//${c:0:1}/}" ] && return 1
  for i in 1 2 3 4 5; do
    [ $(( ${c:i:1} - ${c:i-1:1} )) -eq 1 ] || up=0
    [ $(( ${c:i-1:1} - ${c:i:1} )) -eq 1 ] || down=0
  done
  [ "$up" -eq 0 ] && [ "$down" -eq 0 ]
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
    [ "$patient" != "$doctor" ] && [ "$patient" != "$peer" ] && [ "$doctor" != "$peer" ] || {
      echo "The three review accounts must be different." >&2; exit 1; }

    has_column=$(sql -tA <<<"SELECT count(*) FROM information_schema.columns WHERE table_name='users' AND column_name='is_play_review';")
    [ "$has_column" = "1" ] || {
      echo "Migration 20261222000027 is not applied yet: deploy the new backend image first." >&2; exit 1; }

    # Each address must be an existing, active account with the expected role.
    for pair in "$patient:PATIENT" "$doctor:DOCTOR" "$peer:PEER"; do
      email=${pair%:*}; role=${pair##*:}
      found=$(sql -tA <<<"SELECT role::text || CASE WHEN is_active THEN '' ELSE ' (inactive)' END FROM users WHERE lower(email) = '$email';")
      [ "$found" = "$role" ] || {
        echo "$email: expected an active $role account, found '${found:-none}'. Create it in the app first." >&2; exit 1; }
    done

    read -rsp "6-digit review code (not shown): " code; echo
    valid_code "$code" || { echo "The code must be 6 digits and not repeated or sequential (e.g. not 111111 or 123456)." >&2; exit 1; }
    default_until=$(date -u -d '+30 days' +%Y-%m-%dT21:00:00Z)
    read -rp "Review window ends (UTC, RFC 3339) [$default_until]: " until
    until=${until:-$default_until}
    until_s=$(date -u -d "$until" +%s 2>/dev/null) || { echo "Not a valid time: $until" >&2; exit 1; }
    [[ "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?(Z|[+-][0-9]{2}:[0-9]{2})$ ]] || {
      echo "Use RFC 3339, e.g. $default_until" >&2; exit 1; }
    now_s=$(date -u +%s)
    [ "$until_s" -gt "$now_s" ] || { echo "The review window must end in the future." >&2; exit 1; }
    [ "$until_s" -le $(( now_s + MAX_DAYS * 86400 - 60 )) ] || {
      echo "The review window can be at most $MAX_DAYS days ahead." >&2; exit 1; }

    # Flag and check isolation in one transaction: any link between a review
    # account and a real user (or a real question) aborts it unchanged.
    sql -v patient="$patient" -v doctor="$doctor" -v peer="$peer" <<'SQL'
BEGIN;
UPDATE users SET is_play_review = true
 WHERE lower(email) IN (:'patient', :'doctor', :'peer');
DO $check$
DECLARE cross_links bigint;
BEGIN
  SELECT
    (SELECT count(*) FROM appointments a
       JOIN patient_profiles p ON p.id = a.patient_id
       LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id
       JOIN users pu ON pu.id = COALESCE(p.user_id, g.user_id)
       JOIN doctor_profiles d ON d.id = a.doctor_id
       JOIN users du ON du.id = d.user_id
      WHERE pu.is_play_review <> du.is_play_review)
  + (SELECT count(*) FROM peer_requests r
       JOIN users pu ON pu.id = r.patient_user_id
       JOIN users nu ON nu.id = r.peer_user_id
      WHERE pu.is_play_review <> nu.is_play_review)
  + (SELECT count(*) FROM health_answers a
       JOIN health_questions q ON q.id = a.question_id
       JOIN doctor_profiles d ON d.id = a.doctor_id
       JOIN users du ON du.id = d.user_id
      WHERE q.review_cohort <> du.is_play_review)
  + (SELECT count(*) FROM health_questions q
       JOIN patient_profiles p ON p.id = q.author_patient_id
       LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id
       JOIN users pu ON pu.id = COALESCE(p.user_id, g.user_id)
      WHERE pu.is_play_review AND NOT q.review_cohort)
  + (SELECT count(*) FROM peer_referrals f
       JOIN users nu ON nu.id = f.peer_user_id
       JOIN doctor_profiles d ON d.id = f.doctor_id
       JOIN users du ON du.id = d.user_id
      WHERE nu.is_play_review <> du.is_play_review)
  + (SELECT count(*) FROM doctor_articles a
       JOIN doctor_profiles d ON d.id = a.author_id
       JOIN users du ON du.id = d.user_id
      WHERE du.is_play_review AND a.status = 'PUBLISHED')
  INTO cross_links;
  IF cross_links > 0 THEN
    RAISE EXCEPTION 'Not flagged: % link(s) between these accounts and real users or real content. Use fresh accounts.', cross_links;
  END IF;
END
$check$;
COMMIT;
SQL
    echo "Flagged review accounts (no links to real users found):"
    show_accounts

    backup=$(backup_env)
    remove_settings
    {
      echo "PLAY_REVIEW_ACCOUNTS=$patient,$doctor,$peer"
      echo "PLAY_REVIEW_CODE=$code"
      echo "PLAY_REVIEW_UNTIL=$until"
    } >> "$ENV_FILE"
    echo "Wrote PLAY_REVIEW_* to $ENV_FILE (backup: $backup)."
    recreate_backend "$backup"
    echo
    echo "Next: approve the review doctor and Peer Navigator in Admin, open demo slots,"
    echo "then sign in to both apps with the code to check it works."
    ;;
  disable)
    backup=$(backup_env)
    remove_settings
    echo "Removed PLAY_REVIEW_* from $ENV_FILE (backup: $backup)."
    recreate_backend "$backup"
    ;;
  status)
    show_accounts
    echo "Backend env file $ENV_FILE:"
    grep -E '^PLAY_REVIEW_(ACCOUNTS|UNTIL)=' "$ENV_FILE" || echo "  (no PLAY_REVIEW settings: the fixed code is off)"
    if grep -qE '^PLAY_REVIEW_CODE=' "$ENV_FILE"; then echo "PLAY_REVIEW_CODE is set (not shown)."; fi
    until=$(grep -E '^PLAY_REVIEW_UNTIL=' "$ENV_FILE" | tail -1 | cut -d= -f2- || true)
    if [ -n "$until" ]; then
      if [ "$(date -u -d "$until" +%s)" -le "$(date -u +%s)" ]; then
        echo "The review window has ended: the fixed code no longer works."
      else
        echo "The fixed code works until $until."
      fi
    fi
    echo "Backend networks: $(backend_networks || echo unknown)"
    ;;
  *)
    echo "usage: $0 enable <patient-email> <doctor-email> <peer-email> | status | disable" >&2
    exit 2
    ;;
esac
