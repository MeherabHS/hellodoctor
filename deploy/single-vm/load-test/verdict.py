"""Turns one load run into a table and a yes or no:
   verdict.py <folder with result.json, usage.csv, containers.jsonl> rows-before.json rows-after.json"""
import csv
import datetime
import json
import os
import sys

# The targets of docs/assurance/PERFORMANCE_REPORT.md.
SLOW_MS, FAILED_PCT, REFUSED_PCT = 1000, 0.1, 1.0
# The server is planned for 20 to 40 requests a second
# (compose.digitalocean.yml); below 20 the run fails.
MUST_CARRY = 20
# Somebody using an app asks the server for something every 5 to 20 seconds.
SECONDS_PER_ACTION = 12
LIMITS = {"postgres": (0.55, 768), "backend": (0.50, 640), "redis": (0.15, 160), "proxy": (0.10, 128)}


def good(step):
    return (step["p95_ms"] <= SLOW_MS and step["server_error_rate_pct"] <= FAILED_PCT
            and step["controlled_rejection_rate_pct"] <= REFUSED_PCT)


def judge(result, rows_before, rows_after, containers):
    """The reasons why this run is not acceptable, and the highest rate carried."""
    wrong, carried = [], 0
    for step in result["steps"]:
        if not good(step):
            break
        carried = step["offered_rps"]
    if carried < MUST_CARRY:
        wrong.append(f"it carries only {carried:.0f} requests a second, {MUST_CARRY} are needed")
    for step in result["steps"]:
        # Too much traffic is refused with "try again later", never dropped.
        if step["server_error_rate_pct"] > FAILED_PCT:
            wrong.append(f"at {step['offered_rps']:.0f} a second {step['server_error_rate_pct']:.2f} % of requests failed")
    for c in containers:
        if c["restarts"] or c["out_of_memory"]:
            wrong.append(f"{c['service']} stopped during the run")

    at = {e["endpoint"]: e for e in result["endpoints"]}
    # What people were told must be what the database holds. An answer that
    # never arrived may have been stored; a stored one is never missing.
    for name, table, extra in (
        ("POST /appointments/book", "bookings", result["config"]["prebook_requested"]),
        ("POST chat message", "chat_messages", 0),
        ("POST peer chat message", "peer_messages", 0),
    ):
        e, new = at.get(name), rows_after[table] - rows_before[table]
        if not e or not e["success"]:
            wrong.append(f"{name} never worked, so it was not measured")
        elif not e["success"] <= new <= e["success"] + e["transport_no_response"] + extra:
            wrong.append(f"{name}: {e['success']} were confirmed, the database holds {new}")
    for name in ("GET chat messages", "POST chat message", "POST rtc-token", "POST telemetry",
                 "POST intake upload", "GET doctor duty", "GET admin telemetry"):
        e = at.get(name)
        turned_away = (e["business_reject"] + e["auth_reject"]) / e["requests"] if e and e["requests"] else 1
        if turned_away > 0.1:
            wrong.append(f"{name}: {turned_away:.0%} were turned away, so it was not really measured")
    return wrong, carried


def used(usage, start, end):
    """Processor and memory per service between two moments."""
    out = {}
    for service in LIMITS:
        rows = [r for r in usage if r["service"] == service and start <= float(r["time"]) <= end]
        if rows:
            # Without the file cache, which gives way when memory is needed.
            out[service] = (sum(float(r["cpus"]) for r in rows) / len(rows),
                            max(float(r["memory_mib"]) - float(r["file_cache_mib"]) for r in rows))
    return out


def main():
    folder, before, after = sys.argv[1:]

    def load(path):
        with open(path, encoding="utf-8") as f:
            return json.load(f)

    result = load(os.path.join(folder, "result.json"))
    with open(os.path.join(folder, "containers.jsonl"), encoding="utf-8") as f:
        containers = [json.loads(line) for line in f if line.strip()]
    with open(os.path.join(folder, "usage.csv"), encoding="ascii") as f:
        usage = list(csv.DictReader(f))
    wrong, carried = judge(result, load(before), load(after), containers)

    config = result["config"]
    end = datetime.datetime.fromisoformat(config["finished_at"][:19] + "+00:00").timestamp()
    start = end - config["duration_secs"]
    lines = [
        "# Load test with the live server's limits", "",
        "Invented people, one GitHub machine. The live server's processors may be faster or slower.", "",
        f"**Carried within the targets: {carried:.0f} requests a second, about "
        f"{carried * SECONDS_PER_ACTION:.0f} people using the apps at the same moment.**", "",
        "| Requests a second | About people | Half within | 95 % within | Told to try later | Failed "
        "| Database CPU | API CPU | API memory | Within targets |",
        "|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|",
    ]
    for i, step in enumerate(result["steps"]):
        u = used(usage, start + i * config["step_secs"], start + (i + 1) * config["step_secs"])
        cpu = {s: f"{100 * u[s][0] / LIMITS[s][0]:.0f} %" if s in u else "-" for s in LIMITS}
        memory = f"{u['backend'][1]:.0f} MiB" if "backend" in u else "-"
        lines.append(
            f"| {step['offered_rps']:.0f} | {step['offered_rps'] * SECONDS_PER_ACTION:.0f} | {step['p50_ms']:.0f} ms "
            f"| {step['p95_ms']:.0f} ms | {step['controlled_rejection_rate_pct']:.2f} % "
            f"| {step['server_error_rate_pct']:.2f} % | {cpu['postgres']} | {cpu['backend']} | {memory} "
            f"| {'yes' if good(step) else 'no'} |")
    lines += ["", "| Request | Count | Worked | Turned away | 95 % within |", "|---|---:|---:|---:|---:|"]
    for e in sorted(result["endpoints"], key=lambda e: -e["requests"]):
        lines.append(f"| {e['endpoint']} | {e['requests']} | {e['success']} "
                     f"| {e['business_reject'] + e['auth_reject']} | {e['p95_ms']:.0f} ms |")
    lines += ["", *([f"- Not acceptable: {w}" for w in wrong] or ["Every check passed."])]
    text = "\n".join(lines) + "\n"
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as f:
            f.write(text)
    sys.exit(1 if wrong else 0)


if __name__ == "__main__":
    main()
