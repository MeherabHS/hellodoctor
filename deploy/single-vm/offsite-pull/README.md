# Encrypted off-site backups on the operator's PC

The nightly dump (`../nightly-dump`) keeps 14 days of backups **on the VM**, which does not help
if the VM itself is lost. This adds an encrypted copy that the operator's PC downloads every day.

```
VM, 03:00 Nairobi                                   Operator's PC (Windows)
  nightly dump ──verify──> encrypt for the operator's      scheduled task "AfyaMkononi backup pull"
                           PUBLIC certificate               daily 12:00 + at logon, catches up
                           /var/backups/hellodoctor-offsite        │
                                     ▲                             │ ssh, download-only key
                                     └── hdbackup (forced command: list / get) ◄─┘
                                                            E:\AfyaMkononi-Backups  (30 days)
                                                            each new file test-decrypted, then
                                                            only the encrypted copy is kept
```

## Uploaded files (since 2026-12-28)

`hellodoctor-files-offsite.sh` runs at the end of every nightly dump.

- **One copy of each file.** Clinical files are already encrypted by the backend, so compressing them makes them
  slightly bigger. They are written once and never changed, so the PC fetches each file once into `files\`, and the VM
  shares it by hard link: no extra disk space there.
- **Deleted files** leave the VM's copy the next night. The PC moves them to `files-removed\<date>\` and deletes them
  after 30 days, like the database backups.
- **The keys** that open the files, and the record of deleted ones, travel in `hellodoctor-<night>.recovery.tar.xz.enc`,
  encrypted for the operator's certificate. So does the server's settings folder, `/etc/hellodoctor` (`backend.env`,
  `compose.env`, the live Caddyfile): without it a new server would need new keys, and Admins could no longer use
  their authenticator apps.
- Every file is checked against the VM's SHA-256 before it is kept.

A NetGuard-style firewall that allows this download by exact command must also allow `files`, `files-after <number>`
and `get …recovery.tar.xz.enc`.

## What protects what

| Piece | Where | Why it is safe |
|---|---|---|
| Public certificate | VM `/etc/hellodoctor/backup-offsite-cert.pem` | Can only **encrypt**. The VM can never read the copies it makes. |
| Private key | PC `%USERPROFILE%\.afyamkononi\backup-key.pem` (only the Windows user can read it) | The only thing that opens the backups. **Also keep a copy in your password manager**: if the PC dies, the backups cannot be opened without it. |
| Download key | PC `%USERPROFILE%\.ssh\afyamkononi_backup_pull` | On the VM it is forced to run `hellodoctor-backup-pull` with `restrict`: it can **list and download the encrypted backups, nothing else** (no shell, no other files, no tunnels). |
| Encrypted files | VM `/var/backups/hellodoctor-offsite` (root:hdbackup 0750), PC `E:\AfyaMkononi-Backups` | OpenSSL CMS, AES-256, key wrapped with RSA-4096. Useless without the private key. |

## Setup

**PC (once):** Git for Windows already provides OpenSSL and SSH; nothing to download.

```bash
# Git Bash: the key pair (private key stays here) and the download key
K='C:/Users/<you>/.afyamkononi'; mkdir -p "$K"
openssl genrsa -out "$K/backup-key.pem" 4096
MSYS_NO_PATHCONV=1 openssl req -x509 -new -key "$K/backup-key.pem" -out "$K/backup-cert.pem" \
  -days 36500 -subj "/CN=AfyaMkononi backup encryption"
ssh-keygen -t ed25519 -N "" -f ~/.ssh/afyamkononi_backup_pull -C "afyamkononi-backup-pull"
```

Restrict the private key to your Windows user (`icacls backup-key.pem /inheritance:r /grant:r "%USERNAME%:(R,W)"`).

**VM (once, as root, from this folder after `git pull`):** copy `backup-cert.pem` (the certificate only, never
the key) to the VM, then:

```bash
sudo bash setup-droplet.sh "$(cat afyamkononi_backup_pull.pub)" /path/to/backup-cert.pem
sudo install -m 0750 ../nightly-dump/hellodoctor-nightly-db-dump.sh /usr/local/bin/
```

**PC (once):** `powershell -ExecutionPolicy Bypass -File install-windows-task.ps1`
(options: `-Dest E:\AfyaMkononi-Backups -KeepDays 30 -Time 12:00`).

## Check that it works

- `E:\AfyaMkononi-Backups\LAST-PULL.txt` says `ok` with the newest backup; `pull.log` has every run.
- Each `*.enc` has a `*.enc.verified` next to it once it has been proven to decrypt intact.
- Run it now: `Start-ScheduledTask -TaskName 'AfyaMkononi backup pull'`.

## Restore on a new server

`../restore-rehearsal` does exactly this with invented people in GitHub whenever these files change.

**1. On the PC (Git Bash), open one night's backup.** If only an older database is usable, still take the
`recovery` file of the **newest** night: it lists everyone who was erased since.

```bash
K='C:/Users/<you>/.afyamkononi'; B='E:/AfyaMkononi-Backups'; N=hellodoctor-2026-12-16_0300
open_file() { openssl cms -decrypt -binary -inform DER -in "$B/$1.enc" -inkey "$K/backup-key.pem" -recip "$K/backup-cert.pem"; }
open_file "$N.globals.sql" > globals.sql
open_file "$N.dump" > db.dump
open_file "$N.recovery.tar.xz" | xz -d | tar -xf -     # keys.txt, erasure/ and settings/
```

**2. Prepare the new server** as in `docs/deployment/DIGITALOCEAN_DROPLET_RUNBOOK.md`, with the same version of
the backend or a newer one, but copy the contents of `settings/` into `/etc/hellodoctor` (root only, mode 0600)
instead of making new ones. `keys.txt` holds the keys the old server was really using: the same lines must be in
`backend.env`, or the files cannot be opened. Start **only** Postgres and Redis.

If the old server was **broken into**, its passwords and keys are known to someone else: keep only the lines of
`keys.txt` and `TOTP_ENCRYPTION_KEY_B64`, and make everything else new (Resend, Firebase, Agora and Turnstile on
their own pages). A backup from before 2026-12-28 has no `settings/`; then do the same.

**3. Roles, then the database** (it must still be empty):

```bash
pg() { sudo docker exec -i hellodoctor-vm-postgres-1 sh -c "export PGPASSWORD=\"\$POSTGRES_PASSWORD\"; $1"; }
pg 'psql -q -U "$POSTGRES_USER" -d postgres' < globals.sql     # "already exists" for the owner is expected
pg 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --exit-on-error' < db.dump
```

**4. The uploaded files and the record of erased people.** Copy `E:\AfyaMkononi-Backups\files\clinical` and
`files\article-media` into `/srv/hellodoctor/storage`, and the contents of `erasure/` into
`/srv/hellodoctor/erasure`. The rights matter: without them the next backup fails.

```bash
cd /srv/hellodoctor
sudo chown -R 10001:10001 storage erasure
sudo find storage erasure -type d -exec chmod 0700 {} +
sudo find storage erasure -type f -exec chmod 0644 {} +
```

**5. Start closed, and erase again whoever was erased after the backup.** While `RECOVERY_MODE` is on, nobody can
sign in and nothing is sent. Skipping this step brings erased people back.

```bash
export RECOVERY_OPERATOR_TOKEN="$(openssl rand -hex 24)"; ID=restore-2026-12-16
# in backend.env:  RECOVERY_MODE=true
#                  RECOVERY_INSTANCE_ID=restore-2026-12-16
#                  RECOVERY_OPERATOR_TOKEN_SHA256=<the next line prints it>
printf %s "$RECOVERY_OPERATOR_TOKEN" | sha256sum | cut -d' ' -f1
# start the backend, then:
sudo --preserve-env=RECOVERY_OPERATOR_TOKEN docker exec -e RECOVERY_OPERATOR_TOKEN hellodoctor-vm-backend-1 \
  /app/dr_reconcile --recovery-instance-id "$ID" --recovery-point "$N"
```

It must say `"status":"PASSED"`; the server refuses to open before that.

**6. Open:** set `RECOVERY_MODE=false`, recreate the backend and start the rest. Sign in, open a photo and a
document, then set up the backups again and run one. With new signing keys everybody must sign in anew.

Delete `globals.sql`, `db.dump`, `keys.txt`, `erasure/` and `settings/` everywhere else: they hold the whole
database and every password in clear.
