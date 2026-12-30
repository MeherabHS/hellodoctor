#!/usr/bin/env bash
# Restarts a part of the service that is running but no longer answers.
#
# Docker starts a container again when its process ends, not when its health
# check fails, so a server that hangs would stay hung. Run every minute by
# hellodoctor-watchdog.timer. The health check itself needs several failures
# in a row (../compose.yml), so one slow moment changes nothing.
#
# - A part is restarted at most once in WATCHDOG_PAUSE_MINUTES: if that does
#   not help, a person has to look.
# - PostgreSQL and Redis are never restarted here, only reported. While one of
#   them is not healthy, or not there at all, nothing is restarted: that would
#   not help, and without Redis the backend goes on from its own memory, which
#   a restart would wipe. One failed check is enough here: Docker calls a part
#   unhealthy only after several, and Redis is asked less often than the
#   backend, so the backend can be unhealthy first.
# - Each step rings the operator's phone on Telegram, if that is set up. The
#   message says what to do, and another one says when all is well again.
set -euo pipefail

PROJECT="${COMPOSE_PROJECT:-hellodoctor-vm}"
PAUSE_MINUTES="${WATCHDOG_PAUSE_MINUTES:-30}"
STATE_DIR="${WATCHDOG_STATE_DIR:-/run/hellodoctor-watchdog}"
TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}"

# <code> can be copied with one tap.
tell() {
  echo "$1"
  [ -n "$TELEGRAM_BOT_TOKEN" ] && [ -n "$TELEGRAM_CHAT_ID" ] || return 0
  curl -fsS -m 10 -o /dev/null --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" --data-urlencode "text=$1" -d parse_mode=HTML \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" 2>/dev/null || echo "could not reach Telegram"
}
# True once per pause for each part; the note survives until the next reboot.
first_time() {
  [ -z "$(find "$STATE_DIR/$1" -mmin "-$PAUSE_MINUTES" 2>/dev/null)" ] || return 1
  touch "$STATE_DIR/$1"
}
# Those of the given parts whose last health check did not pass.
not_well() { printf '%s\n' "$@" | grep -vxF "$well" | paste -sd ' ' || true; }
name() {
  case "$1" in
    backend) echo "the server part (backend)" ;;
    admin-web) echo "the Admin website" ;;
    doctor-web) echo "the Doctor website" ;;
    *) echo "the part \"$1\"" ;;
  esac
}
how_it_ends="You get a ✅ message when everything works again."

mkdir -p "$STATE_DIR"
sick="$(docker ps --filter "label=com.docker.compose.project=$PROJECT" --filter health=unhealthy \
  --format '{{.Label "com.docker.compose.service"}} {{.Names}}' | sort)"
[ -n "$sick" ] || [ -e "$STATE_DIR/told" ] || exit 0

well="$(docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter health=healthy | xargs -r docker inspect \
  -f '{{if eq .State.Health.FailingStreak 0}}{{index .Config.Labels "com.docker.compose.service"}}{{end}}')" || true
if [ -z "$sick" ]; then
  mapfile -t told < "$STATE_DIR/told"
  [ -z "$(not_well "${told[@]}")" ] || exit 0
  rm -f "$STATE_DIR/told" "$STATE_DIR/stores"
  tell "✅ AfyaMkononi: everything works again."
  exit 0
fi

stores="$(not_well postgres redis)"
if [ -n "$stores" ]; then
  touch "$STATE_DIR/waiting"
  first_time stores || exit 0
  printf '%s\n' $stores backend >> "$STATE_DIR/told"
  if [ "$stores" = redis ]; then
    tell "🚨 AfyaMkononi: Redis does not answer. Nothing was restarted.

The apps keep working, and people can still sign in.

What to do: open the aaPanel terminal and run
<code>docker restart $PROJECT-redis-1</code>

Do not restart the backend. Nobody could sign in then until Redis is back, or for up to 30 minutes.

$how_it_ends If none comes within 5 minutes, ask for help."
  else
    tell "🚨 AfyaMkononi: the database does not answer. Nothing was restarted.

The apps do not work until it is back.

What to do: open the aaPanel terminal and run this once
<code>docker restart$(printf " $PROJECT-%s-1" $stores)</code>

$how_it_ends If none comes within 5 minutes, do not run it again, ask for help."
  fi
  exit 0
fi
# They answer again. The backend finds that out at its own next check.
[ -z "$(find "$STATE_DIR/waiting" -mmin -2 2>/dev/null)" ] || exit 0
while read -r part container; do
  if first_time "$part"; then
    echo "$part" >> "$STATE_DIR/told"
    docker restart "$container" > /dev/null
    tell "⚠️ AfyaMkononi: $(name "$part") did not answer and was restarted.

You do not have to do anything. $how_it_ends If none comes within 5 minutes, ask for help."
  elif first_time "$part-again"; then
    echo "$part" >> "$STATE_DIR/told"
    tell "🚨 AfyaMkononi: $(name "$part") does not answer, although it was restarted in the last $PAUSE_MINUTES minutes.

What to do: ask for help. This shows the reason, in the aaPanel terminal:
<code>docker logs --tail 50 $container</code>"
  fi
done <<< "$sick"
