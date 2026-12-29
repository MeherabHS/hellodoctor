# DigitalOcean Droplet Runbook (single host, x86_64)

**Replaces:** the Azure ARM64 VM (`AZURE_VM_OPERATOR_RUNBOOK.md`), Azure Blob Storage and
Azure Communication Services Email. **Fresh install**: no data is carried over from Azure.
**Target:** shared 2 vCPU / 4 GiB droplet that also runs other workloads; 20–40 RPS initially.
**Status:** instructions only. Nothing here has been run against the droplet yet.

| Concern | Azure (old) | DigitalOcean (new) |
|---|---|---|
| Host | Azure VM, ARM64, 4 vCPU / 8 GB | Droplet, x86_64 (`DO-Regular`), shared 2 vCPU / 4 GiB |
| Images | `arm64-<sha>` from `arm64-ghcr-publish.yml` | `amd64-<sha>` from `amd64-ghcr-publish.yml` |
| Prescriptions, chat files, documents, media | Azure Blob (2 containers) | Droplet disk: `STORAGE_HOST_DIR/{clinical,article-media}` |
| Encryption at rest | AES-256-GCM by the backend (`STORAGE_ENCRYPTION_KEY_B64`) | **Unchanged**: same ciphertext, same key |
| Email (OTP, invitations, transactional) | Azure ACS REST | Resend HTTPS API (the only provider; ACS code removed) |
| Error digest mail | SMTP 587 | Resend SMTP relay, port 2587 (DO blocks 25/465/587) |
| Compose | `compose.yml` | `compose.yml` + `compose.digitalocean.yml` (hard CPU/RAM caps, low-memory Postgres) |

Files: `deploy/single-vm/compose.digitalocean.yml`, `deploy/single-vm/digitalocean.env.example`,
`deploy/single-vm/backend.digitalocean.env.example`.

---

## 1. Droplet and resource envelope

The stack shares the droplet with other workloads, so every container has a **hard** limit
(`compose.digitalocean.yml`). A container that reaches its memory cap is OOM-killed and restarted
by Docker; it can never take memory from the other workloads. `mem_limit == memswap_limit` (no swap
above the cap), and `cpus` is a CFS quota, which holds even while the other workloads are idle.

| service | cpus | memory | measured peak (4 vCPU run, up to 800 RPS) |
|---|---|---|---|
| postgres | 0.55 | 768m | 1374 MiB, mostly reclaimable page cache |
| backend | 0.50 | 640m | 313 MiB (+ up to 256 MiB while decoding an uploaded image) |
| redis | 0.30 | 160m | 44 MiB (64 MB data cap + AOF-rewrite fork headroom) |
| admin-web | 0.10 | 224m | 163 MiB (V8 heap capped at 128 MB) |
| doctor-web | 0.10 | 224m | 154 MiB (V8 heap capped at 128 MB) |
| proxy | 0.10 | 128m | 90 MiB at 80 RPS (`GOMEMLIMIT=110MiB`) |
| **total** | **1.65** | **2144m** | leaves ≥ 0.35 vCPU and ~1.9 GiB for the OS, Docker and the other workloads |

Why this is enough for 20–40 RPS: the 4 vCPU baseline (`docs/assurance/PERFORMANCE_REPORT.md`)
sustained 250 RPS using about 1.3 backend cores and 1.1 Postgres cores, which is roughly 0.005
core per RPS for each. At 40 RPS that is about 0.2 core each, well inside the 0.5 quotas. This is
an extrapolation, so check V10 (§8) on the real droplet confirms it.

**Measured on this envelope, with Redis still at 0.15** (local x86 run, CPUs pinned to 2, 10k-user synthetic dataset,
evidence in `docs/assurance/evidence/do_envelope_*`). The CPU split above is the third one tried;
the other two are kept for the record:

| CPU split (pg / backend / redis / admin / doctor / proxy) | 40 RPS p95 | turned away | 5xx | OOM |
|---|---|---|---|---|
| 0.50 / 0.50 / 0.10 / 0.15 / 0.15 / 0.10 (90 min, 20→40→80) | 429 ms | 2.3% | 0 | 0 |
| 0.65 / 0.40 / 0.15 / 0.12 / 0.08 / 0.10 (80 min, 20→40→80) | 763 ms | 4.0% | 0 | 0 |
| **0.55 / 0.50 / 0.15 / 0.10 / 0.10 / 0.10** (25 min at 40) | **242 ms** | **1.25%** | 0 | 0 |

Turned-away requests are 503/429 with `Retry-After` (admission control shedding load); the apps show
them as a network error. At 80 RPS (first split) 14% was turned away with p95 748 ms and still no
5xx. Starving the backend below 0.5 vCPU (second split) made CFS throttling the bottleneck.

Postgres low-memory settings (all in the compose `command`): `max_connections=60` (5 role pools ×
10 + migrator + reserved, so change it together with `DB_POOL_MAX_CONNECTIONS_PER_ROLE`),
`shared_buffers=128MB`, `work_mem=4MB`, `maintenance_work_mem=32MB` with `autovacuum_max_workers=2`,
parallel query off, `jit=off` kept from the base file. Redis stores at most 64 MB and then refuses
writes (`noeviction`). It never evicts, because evicting would drop rate-limit and sign-in state.

Before installing, check what the other workloads use (`free -m`, `docker stats --no-stream`).
The envelope above assumes they fit in the remaining ~1.9 GiB.

- **Disk:** the encrypted files live on the same disk as Postgres. Watch `df -h /srv` (the error
  digest warns at `DIGEST_DISK_WARN_PERCENT`).
- Confirm the architecture: `dpkg --print-architecture` → `amd64`.

## 2. Network

Use a **DigitalOcean Cloud Firewall** (Networking → Firewalls) attached to the droplet:

| Inbound | Source |
|---|---|
| TCP 22 | your admin IP(s) only |
| TCP 80, 443 | all (Caddy, ACME certificates) |

Everything else is denied. Use the Cloud Firewall rather than `ufw`. Docker-published ports
bypass `ufw`'s INPUT rules, so `ufw` alone does not protect the proxy ports. Postgres and Redis
are never published; they sit on the internal `data` network.

Outbound HTTPS (443) must be open (GHCR pulls, Resend API, FCM, Agora). Outbound SMTP is blocked
by DigitalOcean, and nothing here needs it.

## 3. Host setup (once)

```bash
# Docker Engine + compose plugin from Docker's apt repo (docs.docker.com/engine/install/ubuntu)
docker version && docker compose version

# GHCR read-only pull token (read:packages only)
echo "$GHCR_READONLY_TOKEN" | docker login ghcr.io -u <github-user> --password-stdin

# Persistent directories: owned by the backend image user (uid/gid 10001), owner-only
install -d -o 10001 -g 10001 -m 0700 /srv/hellodoctor/storage /srv/hellodoctor/erasure
# Only if the droplet has no swap yet (check `swapon --show`): a small swap file
# protects the OTHER workloads from a host-level OOM. Containers get no swap.
fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
install -d -m 0755 /var/lib/hellodoctor-backup-status

# Named volumes (compose.yml refuses to create them implicitly)
for v in hellodoctor_pgdata hellodoctor_redisdata hellodoctor_caddydata hellodoctor_caddyconfig; do
  docker volume create "$v"; done

# Config
install -d -m 0700 /etc/hellodoctor
cp deploy/single-vm/digitalocean.env.example         /etc/hellodoctor/compose.env
cp deploy/single-vm/backend.digitalocean.env.example /etc/hellodoctor/backend.env
chmod 600 /etc/hellodoctor/*.env    # then fill both in
```

The backend creates `clinical/` and `article-media/` itself at startup and **refuses to start**
if the directory is missing, not writable by uid 10001, or not a directory. A wrong owner shows up
at deploy time, not at the first prescription upload.

## 4. Resend (email)

1. Resend → Domains → add a sending domain or subdomain (e.g. `mail.example.com`).
2. Add the DNS records Resend shows (DKIM TXT, SPF TXT/MX on the `send.` subdomain, optional
   DMARC) and wait until the domain shows **Verified**.
3. Resend → API Keys → create a key with **Sending access** only, restricted to that domain.
4. In `/etc/hellodoctor/backend.env`: set `RESEND_API_KEY` and
   `RESEND_SENDER="Afya Mkononi <no-reply@mail.example.com>"`. Outside development the backend
   refuses to start without both.
5. Error digest (optional): `DIGEST_SMTP_HOST=smtp.resend.com`, `DIGEST_SMTP_PORT=2587`,
   `DIGEST_SMTP_USER=resend`, password file = an API key (see `error-digest.env.example`).

How sending behaves: each send carries `Idempotency-Key: email-outbox:<outbox id>`, so a retry
after a timeout does not deliver the same message twice. HTTP 429/5xx/408/409 and network errors
are retried through the existing outbox policy. 400/401/403/404/422 are permanent failures:
check the key and the domain verification.

## 5. DNS

`A` records for `API_HOST`, `ADMIN_HOST` and `DOCTOR_HOST` point to the droplet's IPv4. If
Cloudflare proxies them, use SSL mode **Full (strict)**. Caddy obtains its own certificates.

**The live droplet differs (checked 2026-12-28).** Visitors arrive through a Cloudflare Tunnel, and Caddy
runs with `/etc/hellodoctor/Caddyfile.digitalocean`, not the Caddyfile in this repository. That file
already gives the backend each visitor's own address and refuses anything that did not come through the
tunnel. Never replace it with the repository's Caddyfile: that one passes on the address that connected.

## 6. Images

Dispatch **AMD64 GHCR digest publish** (`.github/workflows/amd64-ghcr-publish.yml`) with a SHA that
contains these DigitalOcean changes and has green CI. The publish gate requires, on that exact SHA,
the backend migration suite (`backend-migrations.yml`) and the three x86_64 checks from
`amd64-compatibility.yml` (Rust tests and backend AMD64 image, Admin Web AMD64 image, Doctor Web
AMD64 image). ARM64 results do not count. The backend job also checks that the DigitalOcean
overlay merges and stays within 1.65 vCPU / 2144 MiB. Copy the three printed digests into
`compose.env` (`BACKEND_RUNTIME_IMAGE`, `ADMIN_WEB_IMAGE`, `DOCTOR_WEB_IMAGE`). An ARM64 digest
will not run on the droplet. The workflow must be on the default branch before it can be dispatched.

## 7. Start

```bash
cd <repo>/deploy/single-vm
C="docker compose --env-file /etc/hellodoctor/compose.env -f compose.yml -f compose.digitalocean.yml"
$C config >/dev/null          # interpolation + merge check, prints nothing on success
$C pull
$C up -d
$C ps                         # all six healthy
$C logs backend | tail -50    # migrations, role bootstrap, no FATAL
```

First Admin: `$C run --rm --no-deps -it backend /app/admin_bootstrap`.

## 8. Verification (record results; source review is not runtime proof)

| # | Check | Pass |
|---|---|---|
| V1 | `curl -fsS https://$API_HOST/healthz` | 200 |
| V2 | Patient sign-in: OTP email arrives; Resend dashboard shows it *Delivered* | code received |
| V3 | Doctor uploads a prescription photo; patient downloads it | same image |
| V4 | A new file exists under `/srv/hellodoctor/storage/clinical/rx/…` and is not readable as an image (`file <path>` → `data`) | ciphertext on disk |
| V5 | Chat attachment send + open; Admin article cover + facility photo upload + display | OK |
| V6 | `$C restart backend`, then repeat V3's download | still served |
| V7 | `ls -ld /srv/hellodoctor/storage /srv/hellodoctor/storage/*` | `drwx------ 10001 10001` |
| V8 | From another machine: `nc -vz <droplet-ip> 5432` and `6379` | refused/filtered |
| V9 | `docker stats --no-stream`: every container under its cap; `free -m`: the other workloads still have their memory | under caps |
| V10 | Short load check at the target (40 RPS for 10 min) while watching `docker stats` | p95 ≤ 1 s, 0 5xx, `docker inspect -f '{{.State.OOMKilled}}'` false for all |

## 9. Rollback

This is a fresh install with no earlier host to fall back to. If verification fails, stop the stack
(`$C down`, which keeps the volumes and `/srv/hellodoctor`), fix the configuration and start
again. If a cap proves too tight (an OOM-kill in V9/V10), raise that one service's `mem_limit` and
`memswap_limit` together, and check the totals still leave room for the other workloads.

### Going back to the previous version

For an update that went wrong on a running system. The previous image digests are in the copy of
`compose.env` made before the update.

1. Note the time, and take a database dump (`../../deploy/single-vm/nightly-dump`), whatever you do next.
2. Look at the changes the new version made to the database:
   `SELECT version, description FROM _sqlx_migrations ORDER BY version DESC LIMIT 10;`
3. **No new line, or every new line starts with "additive":** put the previous digests back into
   `compose.env`, run `$C up -d`, then V1 to V3 of section 8. Nothing entered since the update is lost.
   **When going back past `additive admin levels`,** first switch every Content Admin off (Admin Team), because
   the older version gives every Admin all rights. Switch them on again after the next update.
   Past `additive name change requests`, a checked Doctor or Peer Navigator who saves a new name gets
   an error; names that wait for an Admin go on waiting. Past `additive peer erasure`, an unfinished
   deletion of a Peer Navigator waits, too. Both go on after the next update.
   Past `additive peer request admin`, an Admin cannot cancel a support session, and a Patient deleted
   meanwhile keeps their first name in old support requests: open their deletion again after the next update.
   Past `additive missed visit files`, a doctor's lists go on leaving out the files of a missed visit after
   20 days. Past `additive old technical rows`, old rows just stay.
4. **Any other new line:** the previous version refuses to start, on purpose. Fix the new version and
   release again. Restore the dump from before the update only when that cannot wait: everything
   entered since then is lost.

This works from the first version that has `migration_status::migrate` (2026-12-28). An older image
refuses every database change it does not know.

**The rule for database changes: add first, remove one release later.** A migration that the previous
version can live with is named `<version>_additive_<what>.up.sql`. It adds tables, columns that are
optional or have a default, indexes, wider rules, or functions under a new name. It does not remove or rename
anything, narrow a rule, add a value the previous version cannot read, or change what a function the
previous version calls does. The one exception is a lock on something nobody may do anyway; what the
previous version then refuses is written under step 3. What is no longer used goes in the next release, without that name. A
unit test refuses the obvious mistakes; the rest is for the reviewer. A trigger may be replaced only by one
that does the same for everything the previous version does.

**Locks.** A change waits at most 5 seconds for a table another query is using. Then it stops, nothing of
that migration is kept, and the backend starts again and tries once more by itself. If it keeps restarting,
`$C logs backend` names the change that waits: release it at a quieter moment.
On a table with many rows, add a rule as `NOT VALID` and check it with `VALIDATE CONSTRAINT` in the next
migration, so nobody waits while the old rows are read.

### The seconds while the server restarts

The proxy can hold a request for a moment instead of answering 502. In the live
`/etc/hellodoctor/Caddyfile.digitalocean` (not the repository's Caddyfile), inside the `reverse_proxy` of the API:

```
lb_try_duration 5s
lb_try_interval 250ms
```

Keep a copy of the file and run `caddy validate` on the new one. Then restart the proxy container, which takes
about a second: the file says `admin off`, so `caddy reload` does not work. Write into the existing file
(`cat new > file`), because a replaced file is not seen inside the container until it is created again.

If the server or its disk is lost, see [SERVER_RECOVERY.md](../SERVER_RECOVERY.md).
