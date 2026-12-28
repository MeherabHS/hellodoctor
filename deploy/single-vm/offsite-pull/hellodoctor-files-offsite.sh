#!/usr/bin/env bash
# Off-site copy of the uploaded files (prescriptions, photos, documents), called
# by the nightly dump (deploy/single-vm/nightly-dump) with the night's stamp.
#
# - files/            one hard link per uploaded file: no extra disk space, and
#                     the download-only user can read them there. The backend
#                     writes a file once and never changes it, and clinical files
#                     are already AES-256 encrypted, so compressing them again
#                     would only make them bigger. A file deleted from storage
#                     leaves this folder the next night;
# - files.manifest    "sha256 size time path" per file, then "# <count> files";
# - hellodoctor-<stamp>.recovery.tar.xz.enc
#                     the record of deleted files, the keys that open both, and
#                     this server's own settings (/etc/hellodoctor), encrypted
#                     for the operator's certificate. This VM cannot read it back.
#
# Prints the checksum line of the recovery bundle; everything else goes to stderr.
set -euo pipefail

stamp="${1:?usage: $0 <stamp>}"
SRC="${FILES_DIR:-/srv/hellodoctor/storage}"
ERASURE_DIR="${ERASURE_DIR:-/srv/hellodoctor/erasure}"
SETTINGS_DIR="${SETTINGS_DIR:-/etc/hellodoctor}"
BACKEND="${BACKEND_CONTAINER:-hellodoctor-vm-backend-1}"
DIR="${BACKUP_OFFSITE_DIR:-/var/backups/hellodoctor-offsite}"
GROUP="${BACKUP_OFFSITE_GROUP:-hdbackup}"
CERT="${BACKUP_OFFSITE_CERT:?set BACKUP_OFFSITE_CERT}"
KEYS="STORAGE_ENCRYPTION_KEY_B64 EXTERNAL_ERASURE_JOURNAL_HMAC_KEY_B64 EXTERNAL_ERASURE_JOURNAL_ANCHOR_KEY_B64 EXTERNAL_ERASURE_JOURNAL_KEY_VERSION"
export LC_ALL=C
umask 077

die() { echo "uploaded files: $*" >&2; exit 1; }
publish() { chgrp "$GROUP" "$1" && chmod 640 "$1" && mv -f "$1" "$2"; }

[ -d "$SRC" ] || die "$SRC is missing"
[ -d "$ERASURE_DIR" ] || die "$ERASURE_DIR is missing"
links="$DIR/files" manifest="$DIR/files.manifest"
mkdir -p "$links"
# In memory, not on disk: the keys pass through here.
work="$(mktemp -d -p "${WORK_PARENT:-/run}")"
trap 'rm -rf "$work"' EXIT

# "#" marks a file the backend is still writing.
stored() { ( cd "$1" && find . -type f ! -name '*#*' -printf '%P\n' ) | sort; }
stored "$SRC" > "$work/now"
if grep -qvE '^[A-Za-z0-9._/-]+$' "$work/now"; then die "a stored file has an unexpected name"; fi

stored "$links" > "$work/linked"
comm -13 "$work/now" "$work/linked" > "$work/gone"
( cd "$links" && xargs -r -d '\n' rm -f -- < "$work/gone" )
find "$links" -mindepth 1 -type d -empty -delete
# A file deleted while this runs is no error; one that is there but has no link is.
comm -23 "$work/now" "$work/linked" > "$work/new"
( cd "$SRC" && xargs -r -d '\n' cp -l --parents -t "$links" -- < "$work/new" ) 2> "$work/cp.err" || true
stored "$links" > "$work/linked"
comm -23 "$work/now" "$work/linked" | while IFS= read -r f; do
  [ ! -e "$SRC/$f" ] || die "could not link $f: $(head -n1 "$work/cp.err")"
done
find "$links" -type d -exec chgrp "$GROUP" {} + -exec chmod 750 {} +
[ -z "$(find "$links" -type f ! -perm -o=r -print -quit)" ] || die "a stored file cannot be read by the download user"

# Only files not listed yet are read and hashed.
touch "$work/old"
[ ! -f "$manifest" ] || grep -v '^#' "$manifest" | sort -k4 > "$work/old" || true
join -1 1 -2 4 -o 2.1,2.2,2.3,2.4 "$work/linked" "$work/old" > "$work/manifest"
cut -d' ' -f4 "$work/manifest" | comm -23 "$work/linked" - > "$work/to-hash"
( cd "$links" && while IFS= read -r f; do
    sum="$(nice -n 10 sha256sum < "$f")"
    printf '%s %s %s\n' "${sum%% *}" "$(stat -c '%s %Y' -- "$f")" "$f"
  done ) < "$work/to-hash" >> "$work/manifest"
count="$(wc -l < "$work/manifest" | tr -d ' ')"
{ sort -k4 "$work/manifest"; echo "# $count files"; } > "$manifest.partial"
publish "$manifest.partial" "$manifest"

# The recovery bundle. The keys come from the running backend, so they are the
# ones in use; they are never printed or passed on a command line.
bundle="hellodoctor-$stamp.recovery.tar.xz"
mkdir "$work/bundle"
cp -a "$ERASURE_DIR" "$work/bundle/erasure"
docker inspect "$BACKEND" --format '{{range .Config.Env}}{{println .}}{{end}}' > "$work/env" || die "could not read the backend's settings"
for k in $KEYS; do
  grep -m1 "^$k=." "$work/env" >> "$work/bundle/keys.txt" || die "$k is not set in the backend"
done
# The name the files are recorded under, if it is not the usual one.
grep -m1 '^STORAGE_BUCKET=.' "$work/env" >> "$work/bundle/keys.txt" || true
# Passwords, signing keys and addresses: a new server starts with the same ones.
cp -a "$SETTINGS_DIR" "$work/bundle/settings"
[ ! -f /etc/default/hellodoctor-db-dump ] || cp -a /etc/default/hellodoctor-db-dump "$work/bundle/settings/"
for f in backend.env compose.env; do
  [ -s "$work/bundle/settings/$f" ] || die "$SETTINGS_DIR/$f is missing"
done
tar -C "$work/bundle" -cf - keys.txt erasure settings | xz -6 > "$work/$bundle"
openssl cms -encrypt -binary -stream -aes256 -outform DER -in "$work/$bundle" -out "$DIR/$bundle.enc.partial" "$CERT" \
  || { rm -f "$DIR/$bundle.enc.partial"; die "could not encrypt the recovery bundle"; }
publish "$DIR/$bundle.enc.partial" "$DIR/$bundle.enc"
( cd "$work" && sha256sum "$bundle" )
echo "uploaded files: $count kept ($(du -sh "$links" | cut -f1), shared with storage), $(wc -l < "$work/new" | tr -d ' ') new, $(wc -l < "$work/gone" | tr -d ' ') removed" >&2
