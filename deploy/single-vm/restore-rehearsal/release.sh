#!/usr/bin/env bash
# Rehearses the next release, with invented people only: the version that is
# live, then this one with its database changes, then a step back to the
# version kept for that, on the same database and without restoring anything,
# and forward again. After each step everybody signs in and gets back their
# name, photo, booking and document.
#
# Run by .github/workflows/release-rehearsal.yml:
#   LIVE_IMAGE=... BACK_IMAGE=... NEW_IMAGE=... release.sh
set -euo pipefail
cd "$(dirname "$0")"
. ./server.sh

# A person gets one sign-in code a minute and three in 15 minutes. The people
# here come back sooner than real ones, so those counts start afresh each time.
everybody() {
  docker exec "$REDIS" sh -c "redis-cli --scan --pattern 'ratelimit:*' | xargs -r redis-cli del" > /dev/null
  people present "$@"
}
rows() {
  sql "SELECT format('SELECT %L, count(*) FROM %I', tablename, tablename)
       FROM pg_tables WHERE schemaname = 'public' ORDER BY 1 \gexec" > "$W/rows-$1"
}
# No table of the first version has lost a row since step $1.
nothing_lost() {
  rows now
  join -t'|' <(sort "$W/rows-$1") <(sort "$W/rows-now") | awk -F'|' '$3 < $2 { print $1 ": " $2 " -> " $3; bad = 1 } END { exit bad }' \
    || die "rows are missing since: $1"
  [ "$(cut -d'|' -f1 "$W/rows-$1" | sort | comm -23 - <(cut -d'|' -f1 "$W/rows-now" | sort) | wc -l)" = 0 ] || die "a table is gone"
}
changes() { sql "SELECT count(*) || ' database changes, the newest is ' || max(version) FROM _sqlx_migrations"; }

say "The version that is live today"
empty_server
settings SEED_DEV_DATA=true RECOVERY_MODE=false "STORAGE_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)" \
  "EXTERNAL_ERASURE_JOURNAL_HMAC_KEY_B64=$(openssl rand -base64 32)" \
  "EXTERNAL_ERASURE_JOURNAL_ANCHOR_KEY_B64=$(openssl rand -base64 32)" EXTERNAL_ERASURE_JOURNAL_KEY_VERSION=v1
IMAGE="${LIVE_IMAGE:?}" start_backend
people arrive
rows live
changes

say "The new version, with the same settings"
IMAGE="${NEW_IMAGE:?}" start_backend
everybody ada ben
people join dana
nothing_lost live
rows new
changes | tee "$W/changes"

say "Back, on the changed database"
IMAGE="${BACK_IMAGE:?}" start_backend
everybody ada ben dana
people join eric
nothing_lost new
rows back
[ "$(changes)" = "$(cat "$W/changes")" ] || die "going back changed the database"

say "Forward again"
IMAGE="$NEW_IMAGE" start_backend
everybody ada ben dana eric
nothing_lost back

say "REHEARSAL PASSED"
