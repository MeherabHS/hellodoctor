#!/usr/bin/env bash
# Downloads the encrypted nightly backups from the VM to this PC
# (deploy/single-vm/offsite-pull/README.md). Run by the Windows scheduled task
# "AfyaMkononi backup pull" through Git Bash; safe to run by hand any time.
#
# - fetches every encrypted backup the VM offers that is not here yet, through
#   the download-only SSH key (the VM lets it list and download, nothing else);
# - proves each new backup opens: decrypts it to a temporary file, compares
#   the SHA-256 with the VM's checksum, then deletes the decrypted copy, so
#   only encrypted files stay on disk;
# - deletes local backups older than AFYA_BACKUP_KEEP_DAYS;
# - appends to pull.log and writes LAST-PULL.txt in the backup folder.
set -euo pipefail

DEST="${AFYA_BACKUP_DEST:-/e/AfyaMkononi-Backups}"
REMOTE="${AFYA_BACKUP_REMOTE:-hdbackup@143.198.223.10}"
SSH_KEY="${AFYA_BACKUP_SSH_KEY:-$HOME/.ssh/afyamkononi_backup_pull}"
DECRYPT_KEY="${AFYA_BACKUP_DECRYPT_KEY:-$HOME/.afyamkononi/backup-key.pem}"
CERT="${AFYA_BACKUP_CERT:-$HOME/.afyamkononi/backup-cert.pem}"
KEEP_DAYS="${AFYA_BACKUP_KEEP_DAYS:-30}"
NAME_RE='^hellodoctor-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}\.(dump\.enc|globals\.sql\.enc|dump\.sha256)$'

mkdir -p "$DEST"
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$DEST/pull.log"; }
status() { printf '%s\n%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" > "$DEST/LAST-PULL.txt"; }
fail() { log "FAILED: $*"; status "FAILED: $*"; exit 1; }

# -n: ssh must not read stdin, or it swallows the file list being looped over.
remote() {
  ssh -n -i "$SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=30 \
      -o StrictHostKeyChecking=yes -o ServerAliveInterval=15 "$REMOTE" "$@"
}

[ -r "$SSH_KEY" ] || fail "SSH key $SSH_KEY not found"
listing=$(remote list) || fail "could not reach the VM or list backups"

fetched=0 verified=0
while read -r name size; do
  [ -n "${name:-}" ] || continue
  [[ "$name" =~ $NAME_RE ]] || fail "unexpected name from the VM: $name"
  if [ -f "$DEST/$name" ] && [ "$(stat -c %s "$DEST/$name")" = "$size" ]; then
    continue
  fi
  remote "get $name" > "$DEST/.$name.partial" || { rm -f "$DEST/.$name.partial"; fail "download of $name failed"; }
  [ "$(stat -c %s "$DEST/.$name.partial")" = "$size" ] \
    || { rm -f "$DEST/.$name.partial"; fail "download of $name is incomplete"; }
  mv -f "$DEST/.$name.partial" "$DEST/$name"
  fetched=$((fetched + 1))
done <<< "$listing"

# Prove every backup that has not been proven yet decrypts to the exact bytes
# the VM dumped. A marker file records the proof.
if [ -r "$DECRYPT_KEY" ] && [ -r "$CERT" ]; then
  for enc in "$DEST"/hellodoctor-*.enc; do
    [ -f "$enc" ] || continue
    [ -f "$enc.verified" ] && continue
    plain_name="$(basename "${enc%.enc}")"
    stem="${plain_name%.dump}"; stem="${stem%.globals.sql}"
    sums="$DEST/$stem.dump.sha256"
    [ -f "$sums" ] || continue
    expected=$(awk -v n="$plain_name" '$2 == n || $2 == "*" n {print $1}' "$sums")
    [ -n "$expected" ] || fail "no checksum for $plain_name"
    tmp="$DEST/.verify-$plain_name"
    openssl cms -decrypt -binary -inform DER -in "$enc" -inkey "$DECRYPT_KEY" -recip "$CERT" -out "$tmp" 2>/dev/null \
      || { rm -f "$tmp"; fail "could not decrypt $(basename "$enc")"; }
    actual=$(sha256sum "$tmp" | cut -d' ' -f1)
    rm -f "$tmp"
    [ "$actual" = "$expected" ] || fail "$(basename "$enc") decrypts to different bytes than the VM dumped"
    date '+%Y-%m-%d %H:%M:%S' > "$enc.verified"
    verified=$((verified + 1))
  done
else
  log "decryption key not found: downloaded backups were not test-decrypted"
fi

# Keep KEEP_DAYS of history (by the date in the file name).
cutoff=$(date -d "-$KEEP_DAYS days" +%Y-%m-%d)
pruned=0
for f in "$DEST"/hellodoctor-*; do
  [ -f "$f" ] || continue
  day=$(basename "$f" | sed -E 's/^hellodoctor-([0-9]{4}-[0-9]{2}-[0-9]{2})_.*/\1/')
  if [[ "$day" < "$cutoff" ]]; then rm -f -- "$f"; pruned=$((pruned + 1)); fi
done

count=$(ls -1 "$DEST"/hellodoctor-*.dump.enc 2>/dev/null | wc -l | tr -d ' ')
newest=$(ls -1 "$DEST"/hellodoctor-*.dump.enc 2>/dev/null | sort | tail -1 | xargs -r basename)
log "ok: fetched $fetched file(s), verified $verified, pruned $pruned; $count backup(s) kept, newest ${newest:-none}"
status "ok: $count backup(s) kept, newest ${newest:-none}"
