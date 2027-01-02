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

    def ask(self, path, tries=6):
        """One answer, asked for as the website does it: a read that was turned away, or came too late, is asked again."""
        began, refused = time.time(), 0
        while True:
            c = HTTPConnection(PROXY, 80, timeout=60)
            try:
                c.request("GET", "/api/v1" + path, headers={"Host": "api.localhost", "Authorization": "Bearer " + self.token,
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
            time.sleep(0.4 * refused)

    def ready(self):
        if time.time() - self.made > 600:
            self.token, self.made = token(self.user, self.role), time.time()


def people(role, count):
    return [Person(u, role) for u in sql(f"SELECT u.id FROM users u WHERE u.role = '{role}' AND is_active ORDER BY phone_number LIMIT {count}").split()]


def cpu(container):
    with open(f"/sys/fs/cgroup/system.slice/docker-{container}.scope/cpu.stat", encoding="ascii") as f:
        return int(f.readline().split()[1]) / 1e6


ROWS, TOP = [], []


def play(name, plans, still=False):
    """plans: one list of (seconds after the start, path) for each person. Each request starts on time, answered or not."""
    who = {p for p, _ in plans}
    for p in who:
        p.ready()
    time.sleep(0.5)
    sql("SELECT pg_stat_statements_reset()")
    db, api, began, lock, got = cpu(POSTGRES), cpu(BACKEND), time.time(), threading.Lock(), []

    def one(person, at, path):
        time.sleep(max(0, began + at - time.time()))
        answer = person.ask(path)
        with lock:
            got.append(answer[:3])
        if answer[0] >= 400 and answer[0] not in (429, 503):
            print("unexpected", answer[0], path, answer[3][:200])

    jobs = [(p, at, path) for p, plan in plans for at, path in plan]
    with ThreadPoolExecutor(len(jobs)) as pool:
        list(pool.map(lambda j: one(*j), jobs))
    took = time.time() - began
    db, api = cpu(POSTGRES) - db, cpu(BACKEND) - api
    calls, ms = sql("SELECT coalesce(sum(calls), 0), coalesce(round(sum(total_exec_time)), 0) FROM pg_stat_statements WHERE toplevel "
                    "AND query NOT LIKE '%pg_stat_statements%'").split()
    top = sql("SELECT calls, round(total_exec_time), left(regexp_replace(query, '\\s+', ' ', 'g'), 150) FROM pg_stat_statements "
              "WHERE toplevel AND query NOT LIKE '%pg_stat_statements%' ORDER BY total_exec_time DESC LIMIT 3").strip().split("\n")
    # Why requests were turned away, as the server notes it for the Admins.
    why = sql(f"SELECT error_message FROM system_error_logs WHERE last_seen_at > to_timestamp({began}) AND error_message LIKE '%admission: %'")
    reasons = sorted({line.split("admission: ")[1].rstrip("]") for line in why.split("\n") if "admission: " in line})
    times = sorted(t for s, t, _ in got if s == 200)
    row = {"name": name, "requests": len(jobs), "statements": int(calls), "db_ms": float(ms), "db_cpu": round(db, 2), "api_cpu": round(api, 2),
           "slow": round(times[int(len(times) * .95)], 2) if times else None, "refused": sum(r for _, _, r in got),
           "failed": sum(s != 200 for s, _, _ in got), "seconds": round(took, 1), "why": reasons}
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
    play("Patients app: 200 people open the list of peers", [(x, [(i % 10 / 2, "/peers?limit=25&offset=0" if new else "/peers")]) for i, x in enumerate(patients)])
    play("Peer app: 50 peers search for a doctor", [(x, [(i * .5, q("/peer/referral-doctors", search="wanjiku"[:i + 1], **({"limit": 25} if new else {}))) for i in range(7)]) for x in peers])
    visits = [(x, [(i % 20 + .05 * (i // 20), "/patients/me/appointments")]) for i, x in enumerate(patients)]
    play("200 patients open their visits, no Admin at work", visits)
    play("200 patients open their visits, 20 Admins search meanwhile", visits + [(a, [(s + at, x) for s in (0, 7, 14) for at, x in typed(p, NAMES[i % 10])]) for i, a in enumerate(admins)])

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
