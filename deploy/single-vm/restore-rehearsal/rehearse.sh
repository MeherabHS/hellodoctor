#!/usr/bin/env bash
# Rehearses losing the whole server, with invented people only: two nights of
# the real backup scripts and the real download to "the operator's PC", then a
# new server built from nothing but that folder, by the steps in
# ../offsite-pull/README.md ("Restore"). It proves the method and the written
# steps, never the backups of the live server.
#
# Run by .github/workflows/restore-rehearsal.yml:  BACKEND_IMAGE=... rehearse.sh
set -euo pipefail
# It installs services, makes a user and deletes /srv/hellodoctor; server.sh
# refuses to run anywhere but in GitHub Actions.
cd "$(dirname "$0")"

. ./server.sh
IMAGE="${BACKEND_IMAGE:?set the backend image}"
DUMPS=/var/backups/hellodoctor
PC="$W/pc" KEY="$W/pc-keys"
mkdir -p "$PC" "$KEY"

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

# ../error-digest reads the errors with nothing but what the container knows.
error_alert_reads_the_database() {
  sql "INSERT INTO system_error_logs (trace_id, subsystem, component, severity, action_attempted, error_message, error_code, fingerprint)
       VALUES ('rehearsal', 'REHEARSAL', 'Alert', 'ERROR', 'Rehearsal', 'Invented', 'INVENTED', 'rehearsal')"
  (cd ../error-digest && python3 -m unittest -q test_error_digest.py test_error_alert.py &&
    python3 -c 'from error_alert import QUERY, psql; rows = psql(QUERY); assert ["rehearsal", "ERROR", "REHEARSAL", "Alert", "INVENTED", "1"] in (rows or []), rows') \
    || die "the error alert cannot read the database"
  sql "DELETE FROM system_error_logs WHERE trace_id = 'rehearsal'"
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
# `part redis 1000` still counts as healthy after many failed checks.
part() {
  docker run -d --name "watched-$1" --label com.docker.compose.project=watched --label "com.docker.compose.service=$1" \
    --health-cmd "test ! -e /tmp/sick" --health-interval 1s --health-retries "${2:-2}" "$REDIS_IMAGE" > /dev/null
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
well_again() {
  for _ in $(seq 30); do
    if [ "$(docker inspect -f '{{.State.Health.Status}}' "watched-$1")" = healthy ]; then return; fi
    sleep 1
  done
  die "watched-$1 never became healthy again"
}
# Until Redis is healthy with its last check failed ($1 = false) or passed.
redis_check() {
  for _ in $(seq 30); do
    if [ "$(docker inspect -f '{{.State.Health.Status}} {{eq .State.Health.FailingStreak 0}}' watched-redis)" = "healthy $1" ]; then return; fi
    sleep 1
  done
  die "watched-redis never was: healthy $1"
}
watch() { COMPOSE_PROJECT=watched WATCHDOG_STATE_DIR="$W/watchdog" bash ../watchdog/hellodoctor-watchdog.sh; }
try_watchdog() {
  local web api
  part backend; part doctor-web; part postgres; part redis 1000
  redis_check true
  [ -z "$(watch)" ] || die "the watchdog acted on healthy parts"
  web="$(starts doctor-web)" api="$(starts backend)"
  sicken backend
  watch | tee "$W/said" | grep -q '(backend) .* was restarted' || die "a hung part was not restarted: $(cat "$W/said")"
  [ "$(starts backend)" != "$api" ] && [ "$(starts doctor-web)" = "$web" ] || die "the wrong part was restarted"
  # The file that makes it sick is still there.
  api="$(starts backend)"; sicken backend
  watch | grep -q 'docker logs --tail 50 watched-backend' || die "a restart that did not help was not reported"
  [ -z "$(watch)" ] && [ "$(starts backend)" = "$api" ] || die "a part was restarted again and again"
  # Redis hangs. Docker still calls it healthy, the backend is sick already.
  rm -rf "$W/watchdog"; docker exec watched-redis touch /tmp/sick; redis_check false
  watch | grep -q 'docker restart watched-redis-1' || die "the first failed check of Redis was not enough"
  # It is back, but the backend has not noticed yet.
  docker exec watched-redis rm /tmp/sick; redis_check true
  [ -z "$(watch)" ] && [ "$(starts backend)" = "$api" ] || die "something was restarted although Redis had only just come back"
  touch -d '3 minutes ago' "$W/watchdog/waiting"
  watch | grep -q '(backend) .* was restarted' || die "a hung part stayed hung after Redis had come back"
  docker rm -f -v watched-redis > /dev/null; part redis
  rm -rf "$W/watchdog"; api="$(starts backend)"; sicken backend; sicken redis
  watch | grep -q 'Redis .* Nothing was restarted' || die "a sick store was not reported"
  [ "$(starts backend)" = "$api" ] || die "something was restarted although Redis was sick"
  rm -rf "$W/watchdog"; docker stop watched-redis > /dev/null
  watch | grep -q 'Redis .* Nothing was restarted' || die "a stopped store was not reported"
  [ "$(starts backend)" = "$api" ] || die "something was restarted although Redis was stopped"
  # The end of it is told once, and not before the backend is well, too.
  docker start watched-redis > /dev/null; docker exec watched-redis rm -f /tmp/sick; redis_check true
  [ -z "$(watch)" ] || die "the all-clear came too early"
  docker exec watched-backend rm /tmp/sick; well_again backend
  watch | grep -q 'everything works again' || die "nobody was told that it is over"
  [ -z "$(watch)" ] || die "the all-clear came twice"
  docker rm -f -v watched-backend watched-doctor-web watched-postgres watched-redis > /dev/null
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
error_alert_reads_the_database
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
