#!/usr/bin/env bash
# Takes Redis away from a running server, with invented people only: first it
# hangs, then it is stopped and the server restarts as well. Everybody signs
# in, books, adds a document and opens it meanwhile, and guessing passwords
# stays limited before, during and after.
#
# The server needs half an hour of memory before it lets anybody sign in
# without Redis (services/backend/src/short_memory.rs), so this waits for it.
#
# Run by .github/workflows/redis-outage.yml:  IMAGE=... without-redis.sh
set -euo pipefail
cd "$(dirname "$0")"
. ./server.sh

redis_answers() {
  for _ in $(seq 60); do
    if [ "$(docker exec "$REDIS" redis-cli ping 2> /dev/null)" = PONG ]; then sleep 3; return; fi
    sleep 1
  done
  die "Redis did not come back"
}
# Half an hour, and a little more than one sign-in code a minute allows.
half_an_hour() { sleep 1860; }
next_code() { sleep 65; }

say "A server that has been running for half an hour"
empty_server
settings SEED_DEV_DATA=true RECOVERY_MODE=false "STORAGE_ENCRYPTION_KEY_B64=$(openssl rand -base64 32)" \
  "EXTERNAL_ERASURE_JOURNAL_HMAC_KEY_B64=$(openssl rand -base64 32)" \
  "EXTERNAL_ERASURE_JOURNAL_ANCHOR_KEY_B64=$(openssl rand -base64 32)" EXTERNAL_ERASURE_JOURNAL_KEY_VERSION=v1
IMAGE="${IMAGE:?}" start_backend
people arrive
half_an_hour
people guess 3 ben

say "Redis hangs"
docker pause "$REDIS" > /dev/null
people present ada
people join dana
people guess 2 ben
people refused 429 ben
people signed-in ada dana

say "Redis is back"
docker unpause "$REDIS" > /dev/null
redis_answers
people refused 429 ben
next_code
people present ada
people join eric

say "Redis stops, and the server restarts"
docker stop "$REDIS" > /dev/null
docker restart "$BACKEND" > /dev/null
for _ in $(seq 60); do
  if curl -s -o /dev/null http://127.0.0.1:18080/healthz; then break; fi
  sleep 1
done
people refused 503 ada dana
people signed-in ada eric

say "Redis is back"
docker start "$REDIS" > /dev/null
redis_answers
next_code
people present dana eric

say "REHEARSAL PASSED"
