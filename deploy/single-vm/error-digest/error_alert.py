#!/usr/bin/env python3
"""Tells the operator on Telegram, within minutes, that something new broke.

Runs every two minutes (error-alert.timer) beside the nightly report and uses
its read-only database access. A new problem is one open CRITICAL or ERROR row
of the Admin's App Errors page. Each problem is reported once, and again only
if it is still going on REMIND_HOURS later, so a repeating failure cannot
flood the phone. A message that could not be sent is tried again next time.

The message names the part of the system, the error code and how often it
happened. It never carries the error text: Telegram is an outside service and
the text could contain something personal. The details are on the Admin page.

Python 3.10+, standard library only.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from error_digest import psql

STATE_FILE = os.environ.get("ALERT_STATE_FILE", "/var/lib/hellodoctor-error-alert/sent.json")
REMIND_HOURS = int(os.environ.get("ALERT_REMIND_HOURS", "6"))
# Longer than the timer's pause, so an hour without Telegram loses nothing.
LOOK_BACK_MINUTES = 60
MAX_LINES = 8

QUERY = (
    "SELECT fingerprint, min(severity), max(subsystem), max(component), "
    "coalesce(max(error_code), '-'), sum(occurrence_count) "
    "FROM system_error_logs "
    "WHERE severity IN ('CRITICAL', 'ERROR') AND status = 'OPEN' "
    "AND fingerprint IS NOT NULL "
    f"AND last_seen_at > now() - interval '{LOOK_BACK_MINUTES} minutes' "
    "GROUP BY fingerprint ORDER BY min(severity), max(last_seen_at) DESC"
)


def plain(value: str) -> str:
    """Names of parts and codes only; anything else is cut out."""
    return re.sub(r"[^A-Za-z0-9_:. -]", "", value)[:60]


def new_problems(rows: list[list[str]], sent: dict[str, float], now: float) -> list[list[str]]:
    return [row for row in rows if now - sent.get(row[0], 0) >= REMIND_HOURS * 3600]


def message(rows: list[list[str]]) -> str:
    lines = [f"🚨 AfyaMkononi: {len(rows)} new problem(s) on the server"]
    for _, severity, subsystem, component, code, count in rows[:MAX_LINES]:
        lines.append(
            f"• {plain(severity)} {plain(subsystem)}/{plain(component)} {plain(code)} ({plain(count)}×)"
        )
    if len(rows) > MAX_LINES:
        lines.append(f"• and {len(rows) - MAX_LINES} more")
    lines.append("Details: Admin, App Errors & Incidents.")
    return "\n".join(lines)


def send(text: str) -> bool:
    token, chat = os.environ["TELEGRAM_BOT_TOKEN"], os.environ["TELEGRAM_CHAT_ID"]
    body = urllib.parse.urlencode({"chat_id": chat, "text": text}).encode()
    try:
        url = f"https://api.telegram.org/bot{token}/sendMessage"
        with urllib.request.urlopen(url, body, timeout=15) as reply:
            return reply.status == 200
    except (urllib.error.URLError, TimeoutError, OSError):
        return False  # Never print the error: its text can hold the token.


def load() -> dict[str, float]:
    try:
        with open(STATE_FILE, encoding="utf-8") as fh:
            return {str(k): float(v) for k, v in json.load(fh).items()}
    except (OSError, ValueError, AttributeError, TypeError):
        return {}


def save(sent: dict[str, float], now: float) -> None:
    kept = {k: v for k, v in sent.items() if now - v < 7 * 24 * 3600}
    waiting = f"{STATE_FILE}.new"
    with open(waiting, "w", encoding="utf-8") as fh:
        json.dump(kept, fh)
    os.replace(waiting, STATE_FILE)


def main() -> int:
    if not (os.environ.get("TELEGRAM_BOT_TOKEN") and os.environ.get("TELEGRAM_CHAT_ID")):
        print("error-alert: TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are not set", file=sys.stderr)
        return 1
    rows = psql(QUERY)
    if rows is None:
        # The uptime watch reports a database that is away.
        print("error-alert: database not reachable", file=sys.stderr)
        return 1
    now, sent = time.time(), load()
    fresh = new_problems(rows, sent, now)
    if not fresh:
        return 0
    if not send(message(fresh)):
        print("error-alert: could not reach Telegram; trying again next time", file=sys.stderr)
        return 1
    save(sent | {row[0]: now for row in fresh}, now)
    print(f"error-alert: reported {len(fresh)} problem(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
