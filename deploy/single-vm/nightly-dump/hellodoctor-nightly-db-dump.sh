#!/usr/bin/env bash
# Nightly PostgreSQL dump for the single-VM deployment.
#
# Run by hellodoctor-db-dump.timer every night at 03:00 Africa/Nairobi.
# Writes one compressed, timestamped dump per night, verifies it can be read
# back, keeps the newest BACKUP_KEEP nights and deletes older ones, so the
# VM's disk use stays bounded.
#
# The dump is pg_dump's custom format at maximum compression: smaller than a
# plain .sql.gz, and pg_restore can restore the whole database or a single
# table from it. Files are readable by root only.
#
# This replaces nothing in the database: pg_dump takes a consistent snapshot
# and does not block normal reads and writes.
set -euo pipefail

CONTAINER="${PG_CONTAINER:-hellodoctor-vm-postgres-1}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/hellodoctor}"
BACKUP_KEEP="${BACKUP_KEEP:-14}"
BACKUP_MIN_FREE_MB="${BACKUP_MIN_FREE_MB:-2048}"
BACKUP_WAIT_SECONDS="${BACKUP_WAIT_SECONDS:-300}"
# Day of the week for the full test restore (Mon..Sun), "always" or "never".
BACKUP_RESTORE_TEST_DAY="${BACKUP_RESTORE_TEST_DAY:-Sun}"
# Optional: a Slack/Teams/Discord-style webhook that receives failures.
BACKUP_ALERT_WEBHOOK_URL="${BACKUP_ALERT_WEBHOOK_URL:-}"
# Small status files (no data, no secrets) that Admin Web shows on the
# App Errors & Incidents page. Mounted read-only into the backend.
BACKUP_STATUS_DIR="${BACKUP_STATUS_DIR:-/var/lib/hellodoctor-backup-status}"
# Optional Telegram alerts: failures and overdue backups are sent with
# sound; the nightly "ok" is sent silently (BACKUP_TELEGRAM_ON_SUCCESS=off
# to skip it). A dead VM is reported by .github/workflows/uptime-watch.yml.
TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}"
BACKUP_TELEGRAM_ON_SUCCESS="${BACKUP_TELEGRAM_ON_SUCCESS:-silent}"
# The daily --check run alerts when the newest success is older than this.
BACKUP_OVERDUE_HOURS="${BACKUP_OVERDUE_HOURS:-26}"
# Off-site copy (deploy/single-vm/offsite-pull): when set, each verified dump
# is also encrypted for this public certificate (OpenSSL CMS, AES-256) into
# BACKUP_OFFSITE_DIR, which the download-only backup user can read. This VM
# holds only the certificate, so it can encrypt but never decrypt.
BACKUP_OFFSITE_CERT="${BACKUP_OFFSITE_CERT:-}"
BACKUP_OFFSITE_DIR="${BACKUP_OFFSITE_DIR:-/var/backups/hellodoctor-offsite}"
BACKUP_OFFSITE_GROUP="${BACKUP_OFFSITE_GROUP:-hdbackup}"
PREFIX="hellodoctor"
# The test restore must bring back the rows of these tables, not only the file.
KEY_TABLES="users patient_profiles appointments prescriptions chat_messages"

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
alert() {
  [ -n "$BACKUP_ALERT_WEBHOOK_URL" ] || return 0
  local text="HelloDoctor nightly DB dump on $(hostname): $1"
  text="${text//\\/\\\\}"; text="${text//\"/\\\"}"
  curl -fsS -m 10 -H 'Content-Type: application/json' \
    -d "{\"text\":\"$text\",\"content\":\"$text\"}" "$BACKUP_ALERT_WEBHOOK_URL" >/dev/null 2>&1 \
    || log "could not reach the alert webhook"
}
# JSON string escaping for the few values the status files carry.
json_str() { local v="$1"; v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; v="${v//$'\n'/ }"; printf '"%s"' "$v"; }
now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# Writes one status file atomically: readers never see a half-written file.
write_status() {
  local name="$1" body="$2"
  mkdir -p "$BACKUP_STATUS_DIR" 2>/dev/null && chmod 755 "$BACKUP_STATUS_DIR" 2>/dev/null || return 0
  printf '%s\n' "$body" > "$BACKUP_STATUS_DIR/.$name.tmp" && chmod 644 "$BACKUP_STATUS_DIR/.$name.tmp" \
    && mv -f "$BACKUP_STATUS_DIR/.$name.tmp" "$BACKUP_STATUS_DIR/$name.json" || true
}
# Sends a Telegram message; "loud" rings the phone, "silent" does not.
# Never lets a network problem fail the backup itself.
telegram() {
  [ -n "$TELEGRAM_BOT_TOKEN" ] && [ -n "$TELEGRAM_CHAT_ID" ] || return 0
  local quiet=false; [ "$1" = "silent" ] && quiet=true
  curl -fsS -m 10 --retry 3 -o /dev/null \
    --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" \
    --data-urlencode "text=$2" \
    --data-urlencode "disable_notification=$quiet" \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" 2>/dev/null \
    || log "could not reach Telegram"
}
fail() {
  log "FAILED: $*"
  telegram loud "🚨 HelloDoctor backup FAILED on $(hostname): $*"
  write_status last_run "{\"at\":$(json_str "$(now_utc)"),\"result\":\"failed\",\"message\":$(json_str "$*")}"
  alert "FAILED: $*"
  exit 1
}

# "users 12", one line per table of KEY_TABLES, of the named database.
count_rows() {
  local t sql=""
  for t in $KEY_TABLES; do sql+="SELECT '$t', count(*) FROM public.$t;"; done
  docker exec -i "$CONTAINER" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; exec psql -X -qAt -F ' ' -v ON_ERROR_STOP=1 -U \"\$POSTGRES_USER\" -d \"$1\"" <<< "$sql"
}

case "$BACKUP_KEEP" in ''|*[!0-9]*) fail "BACKUP_KEEP must be a whole number, got '$BACKUP_KEEP'";; esac
[ "$BACKUP_KEEP" -ge 1 ] || fail "BACKUP_KEEP must be at least 1"

if [ "${1:-}" = "--check" ]; then
  last="$(sed -n 's/.*"at":"\([^"]*\)".*/\1/p' "$BACKUP_STATUS_DIR/last_success.json" 2>/dev/null | head -n1 || true)"
  if [ -z "$last" ]; then
    telegram loud "⚠️ HelloDoctor: no successful backup recorded on $(hostname). Is the nightly dump installed?"
    log "check: no successful backup recorded"; exit 1
  fi
  age_h=$(( ( $(date -u +%s) - $(date -u -d "$last" +%s) ) / 3600 ))
  if [ "$age_h" -gt "$BACKUP_OVERDUE_HOURS" ]; then
    telegram loud "⚠️ HelloDoctor backup OVERDUE on $(hostname): last success $age_h hours ago ($last)."
    log "check: overdue, last success $age_h h ago"; exit 1
  fi
  log "check: ok, last success $age_h h ago"; exit 0
fi

umask 077
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# One run at a time.
exec 9>"$BACKUP_DIR/.lock"
flock -n 9 || fail "another dump is already running"

# Refuse to start when the disk is nearly full: a half-written dump that fills
# the disk would also stop PostgreSQL from writing.
free_mb="$(df -Pm "$BACKUP_DIR" | awk 'NR==2 {print $4}')"
[ "${free_mb:-0}" -ge "$BACKUP_MIN_FREE_MB" ] \
  || fail "only ${free_mb} MB free in $BACKUP_DIR, need at least ${BACKUP_MIN_FREE_MB} MB"

# After a reboot the timer's catch-up run can fire before Docker has started
# the database, so wait (up to BACKUP_WAIT_SECONDS) for it to accept
# connections instead of skipping the night.
waited=0
# Production PostgreSQL requires a password even on its local socket. Every
# call below takes it from the container's own POSTGRES_PASSWORD, inside the
# container, so it never appears on this host's command line or in logs.
until docker exec "$CONTAINER" sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; pg_isready -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' >/dev/null 2>&1; do
  [ "$waited" -lt "$BACKUP_WAIT_SECONDS" ] || fail "database in $CONTAINER not ready after ${BACKUP_WAIT_SECONDS}s"
  sleep 10
  waited=$((waited + 10))
done
[ "$waited" -eq 0 ] || log "database ready after ${waited}s"

stamp="$(TZ=Africa/Nairobi date +%Y-%m-%d_%H%M)"
final="$BACKUP_DIR/${PREFIX}-${stamp}.dump"
globals="$BACKUP_DIR/${PREFIX}-${stamp}.globals.sql"
partial="$BACKUP_DIR/.${PREFIX}-${stamp}.dump.partial"
trap 'rm -f "$partial"' EXIT

today="$(TZ=Africa/Nairobi date +%a)"
restore_test="" restore_problem=""
if [ "$BACKUP_RESTORE_TEST_DAY" = "always" ] || [ "$BACKUP_RESTORE_TEST_DAY" = "$today" ]; then restore_test=yes; fi
[ -z "$restore_test" ] || rows_before="$(count_rows '$POSTGRES_DB')" || fail "could not count the rows of the live database"

log "dumping $CONTAINER to $final"
# pg_dump runs inside the database container, outside this service's own
# limits, so lower its CPU and disk priority there: live traffic always wins.
docker exec "$CONTAINER" sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; exec nice -n 10 ionice -c 3 pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --format=custom --compress=9' > "$partial" \
  || fail "pg_dump exited with an error"

# A dump only counts once pg_restore can read its table of contents.
entries="$(docker exec -i "$CONTAINER" pg_restore --list < "$partial" | grep -c ';' || true)"
[ "${entries:-0}" -gt 0 ] || fail "the new dump could not be read back by pg_restore"

mv "$partial" "$final"
trap - EXIT

# Roles live outside the database, so pg_dump never includes them. Without
# them, a restore onto a NEW server fails on every GRANT and RLS policy that
# names hellodoctor_api and the other capability roles. Passwords are left
# out: the backend sets them from its environment at start-up.
docker exec "$CONTAINER" sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; pg_dumpall -U "$POSTGRES_USER" --globals-only --no-role-passwords' > "$globals" \
  || fail "could not dump database roles"
( cd "$BACKUP_DIR" && sha256sum "$(basename "$final")" "$(basename "$globals")" > "$(basename "$final").sha256" )
log "ok: $(du -h "$final" | cut -f1), $entries catalogue entries, roles saved"

# Weekly proof that the dump really restores: load it into a throwaway
# database, compare the rows of the main tables with the live ones, drop it.
# Reading the table of contents alone only proves the file opens.
if [ -n "$restore_test" ]; then
  rows_after="$(count_rows '$POSTGRES_DB')" || fail "could not count the rows of the live database"
  scratch="restore_check_$(date +%s)"
  log "test restore into scratch database $scratch"
  docker exec "$CONTAINER" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; createdb -U \"\$POSTGRES_USER\" $scratch" \
    || fail "could not create the scratch database for the test restore"
  if docker exec -i "$CONTAINER" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; exec nice -n 10 ionice -c 3 pg_restore -U \"\$POSTGRES_USER\" -d $scratch --no-owner --exit-on-error" < "$final" >/dev/null 2>&1; then
    rows="$(docker exec "$CONTAINER" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; psql -U \"\$POSTGRES_USER\" -d $scratch -Atc 'select count(*) from _sqlx_migrations'" 2>/dev/null || echo 0)"
    rows_restored="$(count_rows "$scratch" 2>/dev/null || true)"
    docker exec "$CONTAINER" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; dropdb -U \"\$POSTGRES_USER\" $scratch" || log "could not drop $scratch; drop it by hand"
    # The dump was taken between the two counts, so it lies between them.
    missing="$(paste -d ' ' <(echo "$rows_before") <(echo "$rows_after") <(echo "$rows_restored") | awk '
      { low = $2 < $4 ? $2 : $4; high = $2 < $4 ? $4 : $2 }
      $1 != $5 || $6 < low || $6 > high { printf "%s has %d rows instead of %d; ", $1, $6, low }')"
    if [ "${rows:-0}" -eq 0 ] || [ -n "$missing" ]; then
      write_status last_restore_test "{\"at\":$(json_str "$(now_utc)"),\"result\":\"failed\",\"file\":$(json_str "$(basename "$final")")}"
      # Reported at the end: this night's copy still goes to the operator's PC.
      restore_problem="the test restore is not complete: ${missing:-no migrations}"
      log "$restore_problem"
    else
      log "test restore ok: $rows migrations; rows: $(echo "$rows_restored" | paste -sd ',' | sed 's/,/, /g')"
      write_status last_restore_test "{\"at\":$(json_str "$(now_utc)"),\"result\":\"ok\",\"file\":$(json_str "$(basename "$final")"),\"migrations\":$rows}"
    fi
  else
    docker exec "$CONTAINER" sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; dropdb -U \"\$POSTGRES_USER\" --if-exists $scratch" >/dev/null 2>&1 || true
    write_status last_restore_test "{\"at\":$(json_str "$(now_utc)"),\"result\":\"failed\",\"file\":$(json_str "$(basename "$final")")}"
    fail "test restore of $(basename "$final") failed"
  fi
fi

# Encrypted off-site copy of the verified dump, for the operator to download.
if [ -n "$BACKUP_OFFSITE_CERT" ]; then
  [ -r "$BACKUP_OFFSITE_CERT" ] || fail "off-site certificate $BACKUP_OFFSITE_CERT is not readable"
  mkdir -p "$BACKUP_OFFSITE_DIR"
  chgrp "$BACKUP_OFFSITE_GROUP" "$BACKUP_OFFSITE_DIR" && chmod 750 "$BACKUP_OFFSITE_DIR" \
    || fail "could not prepare $BACKUP_OFFSITE_DIR for group $BACKUP_OFFSITE_GROUP"
  for src in "$final" "$globals"; do
    out="$BACKUP_OFFSITE_DIR/$(basename "$src").enc"
    nice -n 10 openssl cms -encrypt -binary -stream -aes256 -outform DER \
      -in "$src" -out "$out.partial" "$BACKUP_OFFSITE_CERT" \
      || { rm -f "$out.partial"; fail "could not encrypt $(basename "$src") for the off-site copy"; }
    { chgrp "$BACKUP_OFFSITE_GROUP" "$out.partial" && chmod 640 "$out.partial" && mv -f "$out.partial" "$out"; } \
      || fail "could not publish $(basename "$out")"
  done
  # The plaintext checksums let the download side prove each file decrypts intact.
  sums="$BACKUP_OFFSITE_DIR/$(basename "$final").sha256"
  { cp "$final.sha256" "$sums" && chgrp "$BACKUP_OFFSITE_GROUP" "$sums" && chmod 640 "$sums"; } \
    || fail "could not publish the off-site checksums"
  offsite_removed=0
  while IFS= read -r old; do
    [ -n "$old" ] || continue
    base="${old%.dump.enc}"
    rm -f -- "$old" "$base.globals.sql.enc" "$base.recovery.tar.xz.enc" "$base.dump.sha256"
    offsite_removed=$((offsite_removed + 1))
  done < <(ls -1t "$BACKUP_OFFSITE_DIR/${PREFIX}"-*.dump.enc 2>/dev/null | tail -n +"$((BACKUP_KEEP + 1))")
  log "off-site copy encrypted ($(du -h "$BACKUP_OFFSITE_DIR/$(basename "$final").enc" | cut -f1)); removed $offsite_removed older"
fi

# Keep the newest BACKUP_KEEP dumps; delete older ones and their checksums.
removed=0
while IFS= read -r old; do
  [ -n "$old" ] || continue
  rm -f -- "$old" "$old.sha256" "${old%.dump}.globals.sql"
  removed=$((removed + 1))
done < <(ls -1t "$BACKUP_DIR/${PREFIX}"-*.dump 2>/dev/null | tail -n +"$((BACKUP_KEEP + 1))")
[ "$removed" -eq 0 ] || log "removed $removed dump(s) older than the newest $BACKUP_KEEP"

kept="$(ls -1 "$BACKUP_DIR/${PREFIX}"-*.dump 2>/dev/null | wc -l | tr -d ' ')"
total_bytes="$(du -sb "$BACKUP_DIR" 2>/dev/null | cut -f1 || echo 0)"
size_bytes="$(wc -c < "$final" | tr -d ' ')"
log "kept $kept dump(s), $(du -sh "$BACKUP_DIR" | cut -f1) in total"
done_at="$(now_utc)"
write_status last_success "{\"at\":$(json_str "$done_at"),\"file\":$(json_str "$(basename "$final")"),\"size_bytes\":${size_bytes:-0},\"dumps_kept\":${kept:-0},\"total_bytes\":${total_bytes:-0},\"keep\":$BACKUP_KEEP}"

# Uploaded files, the record of deleted ones and their keys. Last, so that a
# problem here is reported without holding back the database's own copy.
if [ -n "$BACKUP_OFFSITE_CERT" ]; then
  export BACKUP_OFFSITE_CERT BACKUP_OFFSITE_DIR BACKUP_OFFSITE_GROUP
  recovery_sum="$(/usr/local/bin/hellodoctor-files-offsite.sh "$stamp")" || fail "the uploaded files could not be copied; the database backup is fine"
  { cat "$final.sha256"; printf '%s\n' "$recovery_sum"; } > "$sums.partial"
  { chgrp "$BACKUP_OFFSITE_GROUP" "$sums.partial" && chmod 640 "$sums.partial" && mv -f "$sums.partial" "$sums"; } \
    || fail "could not publish the checksum of the uploaded files' keys"
fi
[ -z "$restore_problem" ] || fail "$restore_problem"
write_status last_run "{\"at\":$(json_str "$done_at"),\"result\":\"ok\",\"message\":\"\"}"
if [ -z "$BACKUP_ALERT_WEBHOOK_URL" ] && { [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$TELEGRAM_CHAT_ID" ]; }; then
  log "WARNING: no alert is set up, so a failed backup tells nobody (see README.md, Telegram alerts)"
fi
[ "$BACKUP_TELEGRAM_ON_SUCCESS" = "off" ] || telegram silent "✅ HelloDoctor backup ok: $(basename "$final"), $(du -h "$final" | cut -f1), $kept kept"
