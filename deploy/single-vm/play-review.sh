#!/usr/bin/env bash
# Google Play review accounts on the DigitalOcean droplet (docs/PLAY_REVIEW_ACCESS.md).
#
# Run on the droplet, after the backend with migration
# 20261222000027_play_review_accounts is running:
#
#   sudo bash play-review.sh provision <patient-email> <doctor-email> <peer-email>
#   sudo bash play-review.sh provision --from-file /root/play-review-accounts
#   sudo bash play-review.sh enable <patient-email> <doctor-email> <peer-email>
#   sudo bash play-review.sh status
#   sudo bash play-review.sh disable
#
# provision: creates the three accounts in one transaction (play-review-
#   provision.sql), flagged as review accounts from creation. Asks for each
#   account's phone number and password (twice, not shown), checks them with
#   the server's own rules and hashes the password with Argon2id using the
#   backend's exact parameters (needs the `argon2` tool: apt-get install
#   argon2). Never changes an existing account: it stops if any email, phone
#   or the demo licence is already in use. The doctor and Peer Navigator stay
#   pending until approved in Admin Web.
# provision --from-file: the same, non-interactively, from a file readable by
#   its owner only (chmod 600), then also enables the review code when the
#   file has a `code` line. Lines (# comments allowed):
#     patient <email> <phone> <password>
#     doctor  <email> <phone> <password>
#     peer    <email> <phone> <password>
#     code    <6 digits>                (optional: also runs `enable`)
#     until   <RFC 3339 end>            (optional; default 30 days)
#   Delete the file afterwards (shred -u). It never belongs in git.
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
export LC_ALL=C

cd "$(dirname "$0")"

# Argon2id exactly as the backend's `argon2` crate defaults make it
# (src/crypto.rs hash_password): v=19, m=19456 KiB, t=2, p=1, 32-byte hash,
# 16-byte random salt. Password on stdin; prints the PHC string.
argon2_hash() {
  command -v argon2 >/dev/null || {
    echo "The argon2 tool is missing. Install it with: sudo apt-get install -y argon2" >&2; return 1; }
  local salt
  salt=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  argon2 "$salt" -id -v 13 -t 2 -k 19456 -p 1 -l 32 -e
}

# The server's password rule (src/domain/validation.rs validate_password_strength).
strong_password() {
  local p=$1 i specials='!@#$%^&*()_+-=[]{};:,.<>/?\|~`'"'"'"'
  [ "${#p}" -ge 8 ] && [[ $p =~ [A-Z] ]] && [[ $p =~ [a-z] ]] && [[ $p =~ [0-9] ]] || return 1
  for ((i = 0; i < ${#p}; i++)); do
    [[ "$specials" == *"${p:i:1}"* ]] && return 0
  done
  return 1
}

# The server's phone rule (normalize_kenya_phone_number): prints +254XXXXXXXXX.
kenya_phone() {
  local clean=${1//[ ()-]/} national
  case "$clean" in
    +254*) national=${clean#+254} ;;
    254*) national=${clean#254} ;;
    0*) national=${clean#0} ;;
    *) return 1 ;;
  esac
  [[ "$national" =~ ^[0-9]{9}$ ]] || return 1
  echo "+254$national"
}

if [ "${1:-}" = hash ]; then
  # Used by the API tests to hash exactly as `provision` does.
  argon2_hash
  exit
fi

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

usage() {
  cat >&2 <<USAGE
usage: $0 provision <patient-email> <doctor-email> <peer-email>
       $0 provision --from-file <root-only file>
       $0 enable <patient-email> <doctor-email> <peer-email>
       $0 status | disable
USAGE
  exit 2
}

lower() { echo "$1" | tr '[:upper:]' '[:lower:]'; }

# Three distinct, well-formed addresses.
check_emails() {
  local email
  for email in "$@"; do
    [[ "$email" =~ ^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]+$ ]] || { echo "Not an email address: $email" >&2; exit 1; }
  done
  [ "$1" != "$2" ] && [ "$1" != "$3" ] && [ "$2" != "$3" ] || {
    echo "The three review accounts must be different." >&2; exit 1; }
}

require_migration() {
  local has_column
  has_column=$(sql -tA <<<"SELECT count(*) FROM information_schema.columns WHERE table_name='users' AND column_name='is_play_review';")
  [ "$has_column" = "1" ] || {
    echo "Migration 20261222000027 is not applied yet: deploy the new backend image first." >&2; exit 1; }
}

# Normalises and checks one account's phone and password; sets PHONE/HASH.
set_credentials() {
  local r=$1 raw_phone=$2 password=$3
  PHONE[$r]=$(kenya_phone "$raw_phone") || { echo "$r: not a Kenyan phone number: $raw_phone" >&2; exit 1; }
  strong_password "$password" || {
    echo "$r: the password needs at least 8 characters with an upper-case letter, a lower-case letter, a digit and a special character." >&2
    exit 1; }
  HASH[$r]=$(printf '%s' "$password" | argon2_hash)
  [[ "${HASH[$r]}" == '$argon2id$v=19$m=19456,t=2,p=1$'* ]] || { echo "Hashing failed." >&2; exit 1; }
}

# Creates the three accounts (play-review-provision.sql, one transaction).
do_provision() {
  local existing
  command -v argon2 >/dev/null || {
    echo "The argon2 tool is missing. Install it with: sudo apt-get install -y argon2" >&2; exit 1; }
  [ -f play-review-provision.sql ] || { echo "play-review-provision.sql not found next to this script (git pull)." >&2; exit 1; }
  require_migration
  existing=$(sql -tA <<<"SELECT string_agg(email || ' (' || role || ')', ', ') FROM users WHERE lower(email) IN ('${EMAIL[patient]}', '${EMAIL[doctor]}', '${EMAIL[peer]}');")
  [ -z "$existing" ] || {
    echo "Nothing created: these accounts already exist: $existing" >&2
    echo "provision never changes an existing account. Use fresh emails, or use 'enable' if they were created in the apps." >&2
    exit 1; }
}

run_provision_sql() {
  echo "Creating the three accounts in one transaction..."
  sql -v patient_email="${EMAIL[patient]}" -v doctor_email="${EMAIL[doctor]}" -v peer_email="${EMAIL[peer]}" \
      -v patient_phone="${PHONE[patient]}" -v doctor_phone="${PHONE[doctor]}" -v peer_phone="${PHONE[peer]}" \
      -v patient_hash="${HASH[patient]}" -v doctor_hash="${HASH[doctor]}" -v peer_hash="${HASH[peer]}" \
      < play-review-provision.sql
}

# Checks the code and end date with the server's rules; sets UNTIL.
check_window() {
  local code=$1 until=$2 until_s now_s
  valid_code "$code" || { echo "The code must be 6 digits and not repeated or sequential (e.g. not 111111 or 123456)." >&2; exit 1; }
  [[ "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?(Z|[+-][0-9]{2}:[0-9]{2})$ ]] || {
    echo "Use RFC 3339 for the end date, e.g. $(date -u -d '+30 days' +%Y-%m-%dT21:00:00Z)" >&2; exit 1; }
  until_s=$(date -u -d "$until" +%s 2>/dev/null) || { echo "Not a valid time: $until" >&2; exit 1; }
  now_s=$(date -u +%s)
  [ "$until_s" -gt "$now_s" ] || { echo "The review window must end in the future." >&2; exit 1; }
  [ "$until_s" -le $(( now_s + MAX_DAYS * 86400 - 60 )) ] || {
    echo "The review window can be at most $MAX_DAYS days ahead." >&2; exit 1; }
  UNTIL=$until
}

# Flags the accounts (isolation-checked), writes PLAY_REVIEW_* and recreates
# the backend.
do_enable() {
  local patient=$1 doctor=$2 peer=$3 code=$4 until=$5 pair email role found backup
  # Each address must be an existing, active account with the expected role.
  for pair in "$patient:PATIENT" "$doctor:DOCTOR" "$peer:PEER"; do
    email=${pair%:*}; role=${pair##*:}
    found=$(sql -tA <<<"SELECT role::text || CASE WHEN is_active THEN '' ELSE ' (inactive)' END FROM users WHERE lower(email) = '$email';")
    [ "$found" = "$role" ] || {
      echo "$email: expected an active $role account, found '${found:-none}'. Create it first." >&2; exit 1; }
  done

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
  + (SELECT count(*) FROM health_answers a
       JOIN health_questions q ON q.id = a.question_id
       JOIN peer_profiles n ON n.id = a.peer_id
       JOIN users nu ON nu.id = n.user_id
      WHERE q.review_cohort <> nu.is_play_review)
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
  echo "Review sign-in is on until $until. Next: approve the review doctor and"
  echo "Peer Navigator in Admin Web, open demo slots, and sign in to both apps"
  echo "with the code to check it works."
}

declare -A EMAIL PHONE HASH
case "${1:-}" in
  provision)
    if [ "${2:-}" = --from-file ]; then
      # One command: create, flag and enable. The file holds the secrets; it
      # must be readable by its owner only, and is never read into git.
      [ "$#" -eq 3 ] || usage
      file=$3
      [ -f "$file" ] || { echo "$file not found." >&2; exit 1; }
      mode=$(stat -c '%a' "$file")
      (( (8#$mode & 8#077) == 0 )) || {
        echo "$file is readable by other users (mode $mode). Run: sudo chmod 600 $file" >&2; exit 1; }
      code='' until=''
      declare -A RAW_PHONE PASSWORD
      while IFS= read -r line || [ -n "$line" ]; do
        line=${line%$'\r'}   # strip a Windows CR: it must never become part of a password
        read -r key a b c <<<"$line" || true
        case "${key:-}" in
          ''|'#'*) continue ;;
          patient|doctor|peer)
            [ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] || {
              echo "$file: '$key' needs: $key <email> <phone> <password>" >&2; exit 1; }
            EMAIL[$key]=$(lower "$a"); RAW_PHONE[$key]=$b; PASSWORD[$key]=$c ;;
          code) code=$a ;;
          until) until=$a ;;
          *) echo "$file: unknown line starting with '$key'." >&2; exit 1 ;;
        esac
      done < "$file"
      for r in patient doctor peer; do
        [ -n "${EMAIL[$r]:-}" ] || { echo "$file: missing the '$r' line." >&2; exit 1; }
      done
      check_emails "${EMAIL[patient]}" "${EMAIL[doctor]}" "${EMAIL[peer]}"
      if [ -n "$code" ]; then
        check_window "$code" "${until:-$(date -u -d '+30 days' +%Y-%m-%dT21:00:00Z)}"
      fi
      do_provision
      for r in patient doctor peer; do
        set_credentials "$r" "${RAW_PHONE[$r]}" "${PASSWORD[$r]}"
      done
      unset PASSWORD
      run_provision_sql
      if [ -n "$code" ]; then
        echo
        do_enable "${EMAIL[patient]}" "${EMAIL[doctor]}" "${EMAIL[peer]}" "$code" "$UNTIL"
      else
        echo "Created. Turn on the review code with:"
        echo "  sudo bash play-review.sh enable ${EMAIL[patient]} ${EMAIL[doctor]} ${EMAIL[peer]}"
      fi
      echo
      echo "Now delete the credentials file: sudo shred -u $file"
      exit 0
    fi

    [ "$#" -eq 4 ] || usage
    EMAIL[patient]=$(lower "$2"); EMAIL[doctor]=$(lower "$3"); EMAIL[peer]=$(lower "$4")
    check_emails "${EMAIL[patient]}" "${EMAIL[doctor]}" "${EMAIL[peer]}"
    do_provision
    for r in patient doctor peer; do
      echo
      echo "== ${r^} account: ${EMAIL[$r]}"
      while :; do
        read -rp "Phone number (Kenyan, e.g. 0712 345 678; must not belong to any other account): " raw
        kenya_phone "$raw" >/dev/null && break
        echo "  Enter a Kenyan number with 9 digits after +254." >&2
      done
      while :; do
        read -rsp "Password (not shown): " pw1; echo
        read -rsp "Same password again: " pw2; echo
        if [ "$pw1" != "$pw2" ]; then echo "  The two entries differ; try again." >&2; continue; fi
        if ! strong_password "$pw1"; then
          echo "  Use at least 8 characters with an upper-case letter, a lower-case letter, a digit and a special character." >&2
          continue
        fi
        break
      done
      set_credentials "$r" "$raw" "$pw1"
      unset pw1 pw2
    done
    echo
    run_provision_sql
    echo
    echo "Created. Next:"
    echo "  1. sudo bash play-review.sh enable ${EMAIL[patient]} ${EMAIL[doctor]} ${EMAIL[peer]}"
    echo "  2. Approve the doctor and the Peer Navigator in Admin Web."
    echo "  3. Sign in to both apps with the review code and open demo slots."
    ;;
  enable)
    [ "$#" -eq 4 ] || usage
    patient=$(lower "$2"); doctor=$(lower "$3"); peer=$(lower "$4")
    check_emails "$patient" "$doctor" "$peer"
    require_migration
    read -rsp "6-digit review code (not shown): " code; echo
    default_until=$(date -u -d '+30 days' +%Y-%m-%dT21:00:00Z)
    read -rp "Review window ends (UTC, RFC 3339) [$default_until]: " until
    check_window "$code" "${until:-$default_until}"
    do_enable "$patient" "$doctor" "$peer" "$code" "$UNTIL"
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
    usage
    ;;
esac
