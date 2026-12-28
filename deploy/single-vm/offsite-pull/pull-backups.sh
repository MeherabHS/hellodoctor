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
# - keeps one copy of every uploaded file in files/ (still encrypted; the key is
#   in the *.recovery.tar.xz.enc bundle), fetching only new ones and checking
#   each against the VM's checksum. A file deleted on the VM moves to
#   files-removed/<date>/ and goes after AFYA_BACKUP_KEEP_DAYS;
# - deletes local backups older than AFYA_BACKUP_KEEP_DAYS;
# - appends to pull.log and writes LAST-PULL.txt in the backup folder.
set -euo pipefail

DEST="${AFYA_BACKUP_DEST:-/e/AfyaMkononi-Backups}"
REMOTE="${AFYA_BACKUP_REMOTE:-hdbackup@143.198.223.10}"
SSH_KEY="${AFYA_BACKUP_SSH_KEY:-$HOME/.ssh/afyamkononi_backup_pull}"
DECRYPT_KEY="${AFYA_BACKUP_DECRYPT_KEY:-$HOME/.afyamkononi/backup-key.pem}"
CERT="${AFYA_BACKUP_CERT:-$HOME/.afyamkononi/backup-cert.pem}"
KEEP_DAYS="${AFYA_BACKUP_KEEP_DAYS:-30}"
NAME_RE='^hellodoctor-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}\.(dump\.enc|globals\.sql\.enc|recovery\.tar\.xz\.enc|dump\.sha256)$'

mkdir -p "$DEST"
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$DEST/pull.log"; }
status() { printf '%s\n%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" > "$DEST/LAST-PULL.txt"; }
fail() { log "FAILED: $*"; status "FAILED: $*"; exit 1; }

# -n: ssh must not read stdin, or it swallows the file list being looped over.
remote() {
  ssh -F none -n -i "$SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=30 \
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
    stem="${plain_name%.dump}"; stem="${stem%.globals.sql}"; stem="${stem%.recovery.tar.xz}"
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

# Uploaded files: one copy each, only the new ones are fetched.
export LC_ALL=C
W="$DEST/.files-work"
rm -rf "$W"; mkdir -p "$W/in" "$DEST/files"
trap 'rm -rf "$W"' EXIT
remote files > "$W/manifest" || fail "could not read the list of uploaded files"
total=$(sed -n '$s/^# \([0-9]*\) files$/\1/p' "$W/manifest")
[ -n "$total" ] && [ "$(grep -vc '^#' "$W/manifest" || true)" = "$total" ] || fail "the list of uploaded files is incomplete"
if grep -v '^#' "$W/manifest" | grep -qvE '^[0-9a-f]{64} [0-9]+ [0-9]+ [A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*$'; then
  fail "the list of uploaded files has an unexpected line"
fi
{ grep -v '^#' "$W/manifest" || true; } | awk '{print $2, $4}' | sort > "$W/want"
( cd "$DEST/files" && find . -type f -printf '%s %P\n' ) | sort > "$W/have"
comm -23 "$W/want" "$W/have" | cut -d' ' -f2 | sort > "$W/new"
new_files=$(wc -l < "$W/new" | tr -d ' ')
if [ "$new_files" -gt 0 ]; then
  since=$(awk 'NR==FNR {n[$1]; next} $4 in n && (m == "" || $3 < m) {m = $3} END {print m}' "$W/new" "$W/manifest")
  remote "files-after $since" | tar -C "$W/in" -xf - || fail "download of the uploaded files failed"
  awk 'NR==FNR {n[$1]; next} $4 in n {print $1 "  " $4}' "$W/new" "$W/manifest" > "$W/sums"
  ( cd "$W/in" && sha256sum --quiet -c "$W/sums" >/dev/null 2>&1 ) || fail "an uploaded file is missing or arrived damaged"
  ( cd "$W/in" && xargs -r -d '\n' cp --parents -t "$DEST/files" -- < "$W/new" ) || fail "could not save the uploaded files"
fi
# Deleted on the VM: set aside, then gone for good after KEEP_DAYS.
cut -d' ' -f2 "$W/want" | sort > "$W/want-names"
cut -d' ' -f2 "$W/have" | sort | comm -23 - "$W/want-names" > "$W/gone"
gone_files=$(wc -l < "$W/gone" | tr -d ' ')
if [ "$gone_files" -gt 0 ]; then
  aside="$DEST/files-removed/$(date +%Y-%m-%d)"
  mkdir -p "$aside"
  ( cd "$DEST/files" && xargs -r -d '\n' cp --parents -t "$aside" -- < "$W/gone" && xargs -r -d '\n' rm -f -- < "$W/gone" ) \
    || fail "could not set deleted files aside"
  find "$DEST/files" -mindepth 1 -type d -empty -delete
fi

# Keep KEEP_DAYS of history (by the date in the file name).
cutoff=$(date -d "-$KEEP_DAYS days" +%Y-%m-%d)
for d in "$DEST"/files-removed/????-??-??; do
  [ -d "$d" ] || continue
  if [[ "$(basename "$d")" < "$cutoff" ]]; then rm -rf -- "$d"; fi
done
pruned=0
for f in "$DEST"/hellodoctor-*; do
  [ -f "$f" ] || continue
  day=$(basename "$f" | sed -E 's/^hellodoctor-([0-9]{4}-[0-9]{2}-[0-9]{2})_.*/\1/')
  if [[ "$day" < "$cutoff" ]]; then rm -f -- "$f"; pruned=$((pruned + 1)); fi
done

count=$(ls -1 "$DEST"/hellodoctor-*.dump.enc 2>/dev/null | wc -l | tr -d ' ')
newest=$(ls -1 "$DEST"/hellodoctor-*.dump.enc 2>/dev/null | sort | tail -1 | xargs -r basename)
log "ok: fetched $fetched file(s), verified $verified, pruned $pruned; $count backup(s) kept, newest ${newest:-none}; $total uploaded file(s), $new_files new, $gone_files removed"
status "ok: $count backup(s) kept, newest ${newest:-none}; $total uploaded file(s)"
