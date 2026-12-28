#!/usr/bin/env bash
# One-time VM setup for the encrypted off-site backup copy
# (deploy/single-vm/offsite-pull/README.md). Run as root from this directory:
#
#   sudo bash setup-droplet.sh '<operator ssh-ed25519 public key>' <backup-cert.pem>
#
# - user `hdbackup`: no password, no sudo; its only SSH key is forced to run
#   hellodoctor-backup-pull with `restrict` (list/download encrypted backups);
# - /var/backups/hellodoctor-offsite: root:hdbackup 0750, where the nightly
#   dump writes the encrypted copies;
# - /etc/hellodoctor/backup-offsite-cert.pem: the operator's PUBLIC
#   certificate (the private key never comes to this VM);
# - BACKUP_OFFSITE_CERT in /etc/default/hellodoctor-db-dump, so the nightly
#   dump encrypts each verified backup for it.
# Safe to run again (e.g. to replace the key or the certificate).
set -euo pipefail
cd "$(dirname "$0")"

[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }
[ "$#" -eq 2 ] || { echo "usage: $0 '<ssh public key>' <backup-cert.pem>" >&2; exit 2; }
pubkey=$1 cert_src=$2

[[ "$pubkey" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+(\ .*)?$ ]] || { echo "Not an ssh-ed25519 public key." >&2; exit 1; }
openssl x509 -in "$cert_src" -noout 2>/dev/null || { echo "$cert_src is not a PEM certificate." >&2; exit 1; }
if grep -q "PRIVATE KEY" "$cert_src"; then
  echo "$cert_src contains a PRIVATE KEY. Only the public certificate belongs on the VM." >&2; exit 1
fi

if ! id hdbackup >/dev/null 2>&1; then
  useradd --system --create-home --home-dir /var/lib/hdbackup --shell /bin/bash hdbackup
fi
passwd -l hdbackup >/dev/null

install -d -m 0750 -o root -g hdbackup /var/backups/hellodoctor-offsite
install -m 0755 -o root -g root hellodoctor-backup-pull /usr/local/bin/hellodoctor-backup-pull
install -m 0750 -o root -g root hellodoctor-files-offsite.sh /usr/local/bin/hellodoctor-files-offsite.sh
install -m 0644 -o root -g root "$cert_src" /etc/hellodoctor/backup-offsite-cert.pem

install -d -m 0700 -o hdbackup -g hdbackup /var/lib/hdbackup/.ssh
printf 'restrict,command="/usr/local/bin/hellodoctor-backup-pull" %s\n' "$pubkey" > /var/lib/hdbackup/.ssh/authorized_keys
chown hdbackup:hdbackup /var/lib/hdbackup/.ssh/authorized_keys
chmod 0600 /var/lib/hdbackup/.ssh/authorized_keys

defaults=/etc/default/hellodoctor-db-dump
touch "$defaults"
chmod 0644 "$defaults"
sed -i '/^BACKUP_OFFSITE_CERT=/d' "$defaults"
echo 'BACKUP_OFFSITE_CERT=/etc/hellodoctor/backup-offsite-cert.pem' >> "$defaults"

echo "Off-site backup copy set up:"
echo "  user hdbackup (locked; forced command only)"
echo "  /var/backups/hellodoctor-offsite (root:hdbackup 0750)"
echo "  certificate $(openssl x509 -in /etc/hellodoctor/backup-offsite-cert.pem -noout -fingerprint -sha256)"
echo "The next nightly dump also writes the encrypted copy."
