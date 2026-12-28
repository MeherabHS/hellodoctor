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
  encrypted for the operator's certificate. The VM's other settings are not in any backup.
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

## Restore

```bash
# Git Bash, on the PC: decrypt one night's backup
K='C:/Users/<you>/.afyamkononi'; B='E:/AfyaMkononi-Backups'; N=hellodoctor-2026-12-16_0300
openssl cms -decrypt -binary -inform DER -in "$B/$N.dump.enc" -inkey "$K/backup-key.pem" -recip "$K/backup-cert.pem" -out "$N.dump"
openssl cms -decrypt -binary -inform DER -in "$B/$N.globals.sql.enc" -inkey "$K/backup-key.pem" -recip "$K/backup-cert.pem" -out "$N.globals.sql"
```

The uploaded files: copy `files\clinical` and `files\article-media` back to `/srv/hellodoctor/storage` (owner
`10001:10001`). The keys and the record of deleted files:

```bash
openssl cms -decrypt -binary -inform DER -in "$B/$N.recovery.tar.xz.enc" -inkey "$K/backup-key.pem" -recip "$K/backup-cert.pem" | xz -d | tar -xf -
```

`keys.txt` holds the four settings the new backend needs, and `erasure/` goes to `/srv/hellodoctor/erasure`. Put that
back **before** the backend starts, so that erased patients stay erased. Delete `keys.txt` afterwards.

Then restore `$N.globals.sql` (roles) and `$N.dump` (`pg_restore`) as in
[`../nightly-dump/README.md`](../nightly-dump/README.md). Delete the decrypted files afterwards: they contain the
whole database in clear.
