# Load test

How many people can the live server carry? `.github/workflows/load-test.yml` starts PostgreSQL, Redis, the API and the
proxy on a throwaway GitHub machine with the processor and memory limits of `../compose.digitalocean.yml`, fills in
10,000 invented patients with 120 days of past visits, and raises the traffic every three minutes. The result is a table
in the run's summary.

| File | What it does |
|---|---|
| `run.sh` | Starts the server, the invented people and the load; refuses to run anywhere but in GitHub Actions |
| `open_visits.sql` | 150 visits and 150 peer sessions that are open during the test |
| `compose.load-test.yml` | What differs from the live setup, and the load program on the other two processors |
| `usage.py` | What each container uses, every 5 seconds |
| `verdict.py` | The table, and whether the run is acceptable |

The traffic comes from `services/backend/examples/capacity_test.rs`: doctors and free times, bookings, doctor chats, peer
chats, call tokens, call reports, photo uploads, reports, and what doctors and Admins open. One request a second stands
for about 12 people, because somebody using an app asks for something every 5 to 20 seconds.

**The run fails when**

- 20 requests a second are not carried within the targets (95 % within one second, at most 0.1 % failed, at most 1 % told
  to try later);
- requests fail, rather than being told to try later, at any level of traffic;
- a container stops or runs out of memory;
- the database does not hold exactly the bookings and messages that were confirmed;
- a part of the traffic was turned away, and therefore not measured.

**What it does not show:** the speed of the live server's own processors and disk, its neighbours on the same machine,
the way through Cloudflare and mobile networks, the two websites, signing in, push messages, emails and the video itself.
