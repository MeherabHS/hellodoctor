# When something is broken on the server

One page for the server that runs AfyaMkononi today: one DigitalOcean droplet with six containers (`postgres`, `redis`,
`backend`, `admin-web`, `doctor-web`, `proxy`), behind a Cloudflare Tunnel. Older recovery documents describe a
planned Azure setup that was never used.

**Who decides.** The product owner. Restarting a part (A to D) needs no permission. Going back to an older database
(E, F) loses what was entered since, so the owner says yes first.

**What can be lost.** The database is copied every night at 03:00 Kenyan time. If the database or the whole server is
lost, up to one day of entries is lost with it. Uploaded files and the server's settings are in the same copy.

## Look first

```bash
ssh root@<server>
C="hellodoctor-compose"          # docker compose with this server's settings files
$C ps                            # which part is not "healthy"?
df -h / && free -m               # full disk? no memory?
$C logs --since 15m backend | tail -50
$C exec proxy wget -qO- http://backend:8080/healthz
```

Admin Web → **App Errors & Incidents** says the same with less detail, and shows the last backup. Never paste a log
with patient details into a chat or a ticket.

## A. The API does not answer

If the watchdog is installed (`../deploy/single-vm/watchdog`), it has already restarted a hung part once and told the
operator on Telegram. Otherwise `$C restart backend`, then look at its log. "FATAL" at the start says why it cannot start: a missing setting, or the
database (see B). After an update, go back to the previous version instead:
`deployment/DIGITALOCEAN_DROPLET_RUNBOOK.md`, "Going back to the previous version".

If only Admin Web or Doctor Web is down, restart that one. The phones do not need it.

## B. PostgreSQL does not answer

1. `$C logs --since 30m postgres | tail -50`, and `df -h /`: a full disk is the usual reason, see D.
2. `$C restart postgres`. It repairs itself from its own journal; let it finish, however long it takes.
3. The backend finds it again by itself. If not after a minute: `$C restart backend`.
4. If the log speaks of damaged pages or files, stop everything that writes (`$C stop backend`), copy the volume
   before trying anything else, and go to E.

## C. Redis does not answer

`$C restart redis`. It holds sign-in attempts, limits and running holds, nothing that cannot be made again. While it is
away people who are signed in go on working where that is safe; signing in answers "try again".

"OOM command not allowed" in its log means that its 64 MB are full: `$C exec redis redis-cli info memory`. Restarting
does not empty it. Raise `--maxmemory` in `compose.digitalocean.yml` a little, together with its `mem_limit`.

## D. The disk is full

```bash
df -h / ; du -xh --max-depth=2 /var /srv /root 2>/dev/null | sort -h | tail -15
journalctl --vacuum-size=200M
ls -lh /var/backups/hellodoctor        # 14 nights are kept; delete the oldest by hand if there is no other way
```

Never run `docker system prune` or `docker image prune`: the older images are the way back to the previous version.
Never delete anything in `/srv/hellodoctor` or a Docker volume.

## E. The database is damaged, or something was deleted by mistake

1. Stop writing: `$C stop backend admin-web doctor-web`. Note the time.
2. Take a dump of what is there, even if it is damaged: `systemctl start hellodoctor-db-dump.service`.
3. For a few deleted rows, restore last night's dump into a **new, separate** database and copy the rows back:
   `../deploy/single-vm/nightly-dump/README.md`. Never restore over the live database.
4. For the whole database, follow F from step 3 on this server.

## F. The server is gone

`../deploy/single-vm/offsite-pull/README.md`, "Restore on a new server". It needs the operator's PC (or its copy on
drive E) and the private key `backup-key.pem`, which must also be in the password manager. GitHub rehearses these
steps with invented data whenever the scripts change (`restore-rehearsal.yml`).

## The background work has stopped

`/api/v1/health/background` answers 503, and no reminders, emails or push messages go out. The backend's log names the
job ("background job"). `$C restart backend`; nothing is lost, waiting messages are sent afterwards.

## Someone got in, or a password leaked

1. Switch the account off: `INCIDENT_RESPONSE_RUNBOOK.md`.
2. For the server itself: new passwords and keys, as described in F for a server that was broken into.
3. Kenya's Data Protection Act asks for a notice to the Data Commissioner within 72 hours when personal data was
   exposed. Tell the owner at once and ask a lawyer.

## Afterwards

Check V1 to V5 of the droplet runbook, section 8. Write down what happened, from when to when, and what was lost.
