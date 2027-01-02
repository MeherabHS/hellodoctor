"""How much work many Admins at once give the server: every situation is played, and the database's own
   counters and the processor time of each container are read before and after it.

   pressure.py <private key, DER> <report.md> <postgres container> <backend container> <proxy address>"""
import base64
import hashlib
import json
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from urllib.parse import urlencode

KEY, REPORT, POSTGRES, BACKEND, PROXY = sys.argv[1:6]
NAMES = ["wanjiku mwangi", "achieng otieno", "kamau njoroge", "zainab okoth", "brian mutua", "faith auma", "collins ouma",
         "mercy kariuki", "otieno wafula", "njeri maina"]


def sql(text):
    return subprocess.run(["docker", "exec", "-i", POSTGRES, "psql", "-X", "-q", "-tA", "-F", "\t", "-v", "ON_ERROR_STOP=1",
                           "-U", "postgres", "-d", "hellodoctor"], input=text, capture_output=True, text=True, check=True).stdout


def b64(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=")


PUBLIC = subprocess.run(["openssl", "pkey", "-inform", "DER", "-in", KEY, "-pubout", "-outform", "DER"],
                        capture_output=True, check=True).stdout[-32:]
HEAD = b64(json.dumps({"alg": "EdDSA", "typ": "JWT", "kid": hashlib.sha256(PUBLIC).hexdigest()[:16]}).encode())


def token(user, role):
    now = int(time.time())
    rights = {"ADMIN": ["admin:*"], "PATIENT": ["patient:self"]}.get(role, [])
    body = b64(json.dumps({"sub": user, "user_id": user, "sid": user, "role": role, "permissions": rights,
                           "iss": "hellodoctor-backend", "aud": "hellodoctor-mobile", "iat": now, "exp": now + 900}).encode())
    with open(KEY + ".msg", "wb") as f:
        f.write(HEAD + b"." + body)
    signed = subprocess.run(["openssl", "pkeyutl", "-sign", "-rawin", "-inkey", KEY, "-keyform", "DER", "-in", KEY + ".msg"],
                            capture_output=True, check=True).stdout
    return (HEAD + b"." + body + b"." + b64(signed)).decode()


class Person:
    def __init__(self, user, role):
        self.user, self.role, self.made = user, role, 0.0

    def ask(self, path, tries=6, change=None):
        """One answer, asked for as the website does it: a read that was turned away, or came too late, is asked again."""
        began, refused = time.time(), 0
        if path.startswith("/admin/programme-results"):
            tries = 13  # The page shows that it waits.
        while True:
            c = HTTPConnection(PROXY, 80, timeout=60)
            try:
                c.request("POST" if change else "GET", "/api/v1" + path, json.dumps(change) if change else None,
                          {"Host": "api.localhost", "Authorization": "Bearer " + self.token, "Content-Type": "application/json",
                           "X-Client-Type": "ADMIN_WEB" if self.role == "ADMIN" else "PATIENT_APP"})
                r = c.getresponse()
                status, body = r.status, r.read()
            except OSError as e:
                status, body = 0, str(e).encode()
            finally:
                c.close()
            if status not in (408, 429, 503) or tries == 1 or self.role != "ADMIN":
                return status, time.time() - began, refused + (status in (408, 429, 503)), body
            refused, tries = refused + 1, tries - 1
            time.sleep(min(0.4 * refused, 2))

    def ready(self):
        if time.time() - self.made > 600:
            self.token, self.made = token(self.user, self.role), time.time()


def people(role, count):
    return [Person(u, role) for u in sql(f"SELECT u.id FROM users u WHERE u.role = '{role}' AND is_active AND NOT EXISTS (SELECT 1 FROM peer_profiles p "
                                         f"WHERE p.user_id = u.id AND p.approval_status <> 'APPROVED') ORDER BY phone_number LIMIT {count}").split()]


def cpu(container):
    with open(f"/sys/fs/cgroup/system.slice/docker-{container}.scope/cpu.stat", encoding="ascii") as f:
        return int(f.readline().split()[1]) / 1e6


ROWS, TOP = [], []


def play(name, plans, still=False):
    """plans: one list of (seconds after the start, path[, what is written]) for each person. Each request starts on time, answered or not."""
    who = {p for p, _ in plans}
    for p in who:
        p.ready()
    time.sleep(0.5)
    sql("SELECT pg_stat_statements_reset()")
    db, api, began, lock, got = cpu(POSTGRES), cpu(BACKEND), time.time(), threading.Lock(), []

    def one(person, at, path, change=None):
        time.sleep(max(0, began + at - time.time()))
        answer = person.ask(path, 1, change) if change else person.ask(path)
        with lock:
            got.append((*answer[:3], person.role))
        if answer[0] >= 400 and answer[0] not in (429, 503):
            print("unexpected", answer[0], path, answer[3][:200])

    jobs = [(p, *step) for p, plan in plans for step in plan]
    with ThreadPoolExecutor(len(jobs)) as pool:
        list(pool.map(lambda j: one(*j), jobs))
    took = time.time() - began
    db, api = cpu(POSTGRES) - db, cpu(BACKEND) - api
    calls, ms = sql("SELECT coalesce(sum(calls), 0), coalesce(round(sum(total_exec_time)), 0) FROM pg_stat_statements WHERE toplevel "
                    "AND query NOT LIKE '%pg_stat_statements%'").split()
    top = sql("SELECT calls, round(total_exec_time), round(max_exec_time), left(regexp_replace(query, '\\s+', ' ', 'g'), 150) FROM pg_stat_statements "
              "WHERE toplevel AND query NOT LIKE '%pg_stat_statements%' ORDER BY total_exec_time DESC LIMIT 3").strip().split("\n")
    # Why requests were turned away, as the server notes it for the Admins.
    why = sql(f"SELECT error_message FROM system_error_logs WHERE last_seen_at > to_timestamp({began}) AND error_message LIKE '%admission: %'")
    reasons = sorted({line.split("admission: ")[1].rstrip("]") for line in why.split("\n") if "admission: " in line})
    kinds = sorted({role for *_, role in got})

    def slow(kind):
        times = sorted(t for s, t, _, role in got if s in (200, 201) and role in kind)
        return round(times[int(len(times) * .95)], 2) if times else None

    row = {"name": name, "requests": len(jobs), "statements": int(calls), "db_ms": float(ms), "db_cpu": round(db, 2), "api_cpu": round(api, 2),
           "slow": slow(kinds), "refused": sum(r for _, _, r, _ in got),
           "failed": sum(s not in (200, 201) for s, *_ in got), "seconds": round(took, 1), "why": reasons}
    if len(kinds) > 1:
        row["each"] = {kind: slow([kind]) for kind in kinds}
    ROWS.append(row)
    TOP.append((name, top))
    print(json.dumps(row), flush=True)
    return row


def q(path, **a):
    return path + "?" + urlencode(a)


def typed(path, text, pause=0.35):
    """Somebody who types slowly: the search is sent after every letter."""
    return [(i * pause, q(path, q=text[:i + 1], limit=20, offset=0)) for i in range(len(text))]


def main():
    admins, patients, peers = people("ADMIN", 20), people("PATIENT", 200), people("PEER", 50)
    first = admins[0]
    first.ready()
    new = first.ask("/admin/programme-results?days=30", 1)[0] == 200
    results = "/admin/programme-results" if new else "/admin/programme-kpis"
    months = "/admin/programme-months" if new else results + "/history"
    approvals = "/admin/peers/page?status=PENDING&limit=20&offset=0" if new else "/admin/peers"
    board = [(0, "/admin/overview"), (0, q(results, days=30))]
    always = ["/admin/system-errors?limit=50", "/admin/grievances", "/admin/doctors/pending-verification"]
    minute = [(at, p) for at in (0, 30) for p in always] + [(at, "/admin/notifications") for at in (0, 15, 30, 45)]
    d, p, n = "/admin/doctor-directory", "/admin/patient-directory", "/admin/peer-directory/page"
    page = lambda path, at: q(path, q="", limit=20, offset=20 * at)

    play("Dashboard: 1 Admin opens it", [(first, board)])
    play("Dashboard: 20 Admins open it at once", [(a, board) for a in admins])
    play("Dashboard: 20 Admins, 20 different periods", [(a, [(0, q(results, days=40 + i))]) for i, a in enumerate(admins)])
    play("Dashboard: all time, 20 Admins", [(a, [(0, q(results, period="all"))]) for a in admins])
    play("Dashboard: months for the report, 5 Admins", [(a, [(0, months)]) for a in admins[:5]])
    play("Dashboard: 20 Admins leave it open for a minute", [(a, minute + [(at, x) for at in (0, 30) for x in ("/admin/overview", "/admin/command/telemetry")]) for a in admins])
    for title, path, text in (("Patients", p, None), ("Doctors", d, None), ("Peer Navigators", n, None)):
        play(f"{title}: 1 Admin types a name slowly", [(first, typed(path, NAMES[0]))])
        play(f"{title}: 20 Admins type names slowly", [(a, typed(path, NAMES[i % 10])) for i, a in enumerate(admins)])
        play(f"{title}: 20 Admins turn 10 pages", [(a, [(i * .5, page(path, i)) for i in range(10)]) for a in admins])
        play(f"{title}: 20 Admins leave the page open for a minute", [(a, minute + [(at, page(path, 0)) for at in (0, 30)]) for a in admins])
    play("Patients: 20 Admins search for nobody, long and odd texts", [(a, [(0, q(p, q=t, limit=20, offset=0))])
         for a, t in zip(admins, ["zzz", "%%%", "'; --", "a" * 150, "\u00e9\u00e0\u00fc", "a b c d e f g h i j k l m n o p", "0712", "#PT-1A2B3", "_", "wanjiku " * 15] * 2)])
    play("Patients: 20 Admins open the last page", [(a, [(0, page(p, 499))]) for a in admins])
    play("Patients: 5 Admins make the PDF of all", [(a, [(0, q(p, q="", only="letters")), (1, q(p, q="", limit=5001, offset=0, order="name", names_from="A", names_to="K", only="people"))]) for a in admins[:5]])
    play("Approvals: 20 Admins open them at once", [(a, [(0, approvals)]) for a in admins])
    log, answers = "/admin/activity", "/admin/qna/answers"
    play("Activity Log: 20 Admins open it", [(a, [(0, q(log, limit=50))]) for a in admins])
    play("Activity Log: 20 Admins search for what is hardly there or nowhere", [(a, [(n * .5, q(log, limit=50, search=t)) for n, t in enumerate(("rare", "nowhere", f"none {i}"))]) for i, a in enumerate(admins)])
    play("Answers: 20 Admins type a word slowly", [(a, [(n * .35, q(answers, status="ALL", limit=20, search="nowhere"[:n + 1])) for n in range(7)]) for a in admins])
    if new:
        everybody = "/admin/programme-peers"
        play("All peers: 20 Admins open, sort and search them", [(a, [(0, q(everybody, days=30, limit=20, offset=0)), (1, q(everybody, days=30, limit=20, offset=0, sort="name"))]
             + [(2 + at, q(everybody, days=30, q=NAMES[i % 10][:n + 1], limit=20, offset=0)) for n, at in enumerate(x * .35 for x in range(8))]) for i, a in enumerate(admins)])
        # Everybody has a list and the dashboard open; the list is read again every 5 seconds.
        watch = lambda i: [(at + i * .25, x) for at in range(0, 30, 5) for x in (page(n if i % 2 else p, 0), q(results, days=30))]
        someone = sql("SELECT id FROM peer_profiles WHERE approval_status = 'APPROVED' ORDER BY id DESC LIMIT 20").split()
        play("20 Admins with a list open, nobody changes anything", [(a, watch(i)) for i, a in enumerate(admins)])
        play("The same, and every second somebody is opened", [(a, watch(i) + [(i + .5, "/admin/audit/views", {"resource_type": "PEER_NAVIGATOR", "resource_id": someone[i]})]) for i, a in enumerate(admins)])
        incidents = sql("INSERT INTO system_error_logs (trace_id, subsystem, component, severity, action_attempted, error_message, error_code, fingerprint, "
                        "occurrence_count, first_seen_at, last_seen_at, status) SELECT 'pressure-' || n, 'TEST', 'pressure', 'WARNING', 'pressure', 'Invented', "
                        "'PRESSURE', 'pressure-' || n, 1, now(), now(), 'OPEN' FROM generate_series(1, 20) n RETURNING id").split()
        play("The same, and every second an incident is taken on", [(a, watch(i) + [(i + .5, f"/admin/system-errors/{incidents[i]}/acknowledge", {"by": "me"})]) for i, a in enumerate(admins)])
    play("Patients app: 200 people open the list of peers", [(x, [(i % 10 / 2, "/peers?limit=25&offset=0" if new else "/peers")]) for i, x in enumerate(patients)])
    play("Peer app: 50 peers search for a doctor", [(x, [(i * .5, q("/peer/referral-doctors", search="wanjiku"[:i + 1], **({"limit": 25} if new else {}))) for i in range(7)]) for x in peers])
    play("Patients app: 200 people open the list of doctors", [(x, [(i % 10 / 2, "/doctors")]) for i, x in enumerate(patients)])
    # One session of each peer, without a referral so far.
    ids = ",".join(x.user for x in peers)
    chats = dict(line.split("\t") for line in sql("SELECT DISTINCT ON (c.peer_user_id) c.peer_user_id, c.id FROM peer_conversations c JOIN peer_requests r ON r.id = c.request_id "
                 f"WHERE r.status = 'COMPLETED' AND c.peer_user_id = ANY('{{{ids}}}') AND NOT EXISTS (SELECT 1 FROM peer_referrals f WHERE f.request_id = r.id)").strip().split("\n"))
    doctor = sql("SELECT id FROM doctor_public_directory WHERE professional_verification_status = 'VERIFIED' AND account_active AND NOT review_account ORDER BY id LIMIT 1").strip()
    play("50 peers send a referral within 5 seconds, 20 Admins watch the dashboard", [(x, [(i * .1, f"/peer-chats/{chats[x.user]}/referrals", {"doctor_id": doctor, "reason": "Invented reason for a test."})])
         for i, x in enumerate(peers) if x.user in chats] + [(a, [(at, q(results, days=30)) for at in range(6)]) for a in admins])
    visits = [(x, [(i % 20 + .05 * (i // 20), "/patients/me/appointments")]) for i, x in enumerate(patients)]
    play("200 patients open their visits, no Admin at work", visits)
    play("200 patients open their visits, 20 Admins search meanwhile", visits + [(a, [(s + at, x) for s in (0, 7, 14) for at, x in typed(p, NAMES[i % 10])]) for i, a in enumerate(admins)])
    play("200 patients open their visits, 20 Admins choose 20 different periods", visits + [(a, [(0, q(results, days=70 + i))]) for i, a in enumerate(admins)])

    print("\n== Tables read from end to end: how often, lines read, lines in the table")
    print(sql("SELECT relname, seq_scan, seq_tup_read, n_live_tup FROM pg_stat_user_tables WHERE n_live_tup > 1000 AND seq_scan > 0 ORDER BY seq_tup_read DESC LIMIT 15"))
    with open(REPORT, "w", encoding="utf-8") as f:
        print("| Situation | Requests | Database statements | Database time | Database CPU | Server CPU | 95 % answered in | Turned away | Failed |\n|---|--:|--:|--:|--:|--:|--:|--:|--:|", file=f)
        for r in ROWS:
            print(f"| {r['name']} | {r['requests']} | {r['statements']} | {r['db_ms'] / 1000:.2f} s | {r['db_cpu']} s | {r['api_cpu']} s | {r['slow']} s | {r['refused']} | {r['failed']} |", file=f)
    print("\n== The most expensive statements of each situation")
    for name, top in TOP:
        print(name, *("   " + " | ".join(t.split("\t")) for t in top), sep="\n")
    with open(REPORT + ".json", "w", encoding="utf-8") as f:
        json.dump(ROWS, f, indent=1)


main()
