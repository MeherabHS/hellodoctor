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
# - Each step rings the operator's phone on Telegram, if that is set up.
set -euo pipefail

PROJECT="${COMPOSE_PROJECT:-hellodoctor-vm}"
PAUSE_MINUTES="${WATCHDOG_PAUSE_MINUTES:-30}"
STATE_DIR="${WATCHDOG_STATE_DIR:-/run/hellodoctor-watchdog}"
TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}"

tell() {
  echo "$1"
  [ -n "$TELEGRAM_BOT_TOKEN" ] && [ -n "$TELEGRAM_CHAT_ID" ] || return 0
  curl -fsS -m 10 -o /dev/null --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" --data-urlencode "text=$1" \
    "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" 2>/dev/null || echo "could not reach Telegram"
}
# True once per pause for each part; the note survives until the next reboot.
first_time() {
  [ -z "$(find "$STATE_DIR/$1" -mmin "-$PAUSE_MINUTES" 2>/dev/null)" ] || return 1
  touch "$STATE_DIR/$1"
}

mkdir -p "$STATE_DIR"
sick="$(docker ps --filter "label=com.docker.compose.project=$PROJECT" --filter health=unhealthy \
  --format '{{.Label "com.docker.compose.service"}} {{.Names}}' | sort)"
[ -n "$sick" ] || exit 0

well="$(docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter health=healthy | xargs -r docker inspect \
  -f '{{if eq .State.Health.FailingStreak 0}}{{index .Config.Labels "com.docker.compose.service"}}{{end}}')" || true
stores="$(printf '%s\n' postgres redis | grep -vxF "$well" | paste -sd ' ')" || true
if [ -n "$stores" ]; then
  touch "$STATE_DIR/waiting"
  ! first_time stores || tell "🚨 AfyaMkononi: $stores on $(hostname) is not healthy. Nothing was restarted; please look at the server."
  exit 0
fi
# They answer again. The backend finds that out at its own next check.
[ -z "$(find "$STATE_DIR/waiting" -mmin -2 2>/dev/null)" ] || exit 0
while read -r part container; do
  if first_time "$part"; then
    docker restart "$container" > /dev/null
    tell "⚠️ AfyaMkononi: $part on $(hostname) stopped answering and was restarted."
  elif first_time "$part-again"; then
    tell "🚨 AfyaMkononi: $part on $(hostname) is still not answering after a restart. Please look at the server."
  fi
done <<< "$sick"
