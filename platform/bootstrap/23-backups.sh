#!/usr/bin/env bash
# Off-VPS backups (issue #11): restic to Hetzner Object Storage,
# daily systemd timer, 7 daily / 4 weekly retention, metrics via
# node-exporter textfile collector, alerts in alert-rules.yaml.
# Idempotent. Run as root from a repo checkout.
#
# Prerequisites (manual, by Lu): /root/backup-s3.env (0600) with
# AWS_API_URL, AWS_BUCKET, AWS_REGION, AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY for a Hetzner Object Storage bucket.
# The endpoint is forced to https and the region is derived from the
# endpoint host, so a typo in AWS_REGION does not matter.
#
# Secrets (never in git): /root/restic-password (0600, generated
# here, also stored in OpenBao kv/platform/restic). Restore needs
# BOTH the S3 keys and the restic password; see
# docs/backup-restore.md.
set -euo pipefail
cd "$(dirname "$0")/../.."
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

RESTIC_VERSION=0.20.0
[ -f /root/backup-s3.env ] || { echo "missing /root/backup-s3.env"; exit 1; }

# --- restic binary, pinned + checksum-verified -----------------------
if ! restic version 2>/dev/null | grep -q "restic ${RESTIC_VERSION} "; then
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/restic.bz2" \
    "https://github.com/restic/restic/releases/download/v${RESTIC_VERSION}/restic_${RESTIC_VERSION}_linux_amd64.bz2"
  curl -fsSL -o "$tmp/SHA256SUMS" \
    "https://github.com/restic/restic/releases/download/v${RESTIC_VERSION}/SHA256SUMS"
  (cd "$tmp" && grep "restic_${RESTIC_VERSION}_linux_amd64.bz2" SHA256SUMS \
     | sed 's| .*|  restic.bz2|' | sha256sum -c -)
  bunzip2 -c "$tmp/restic.bz2" > /usr/local/bin/restic
  chmod 755 /usr/local/bin/restic
  rm -rf "$tmp"
fi
restic version

# --- restic password: host file + OpenBao ----------------------------
if [ ! -s /root/restic-password ]; then
  printf %s "$(openssl rand -base64 36)" > /root/restic-password
  chmod 600 /root/restic-password
fi
# Store in OpenBao kv/platform/restic (value piped, never printed).
ROOT_TOKEN=$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')
printf '{"data":{"password":"%s"}}' "$(cat /root/restic-password)" \
  | k3s kubectl -n data exec -i openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 \
      BAO_TOKEN="$ROOT_TOKEN" bao kv put kv/platform/restic - >/dev/null
echo "restic password in /root/restic-password and OpenBao kv/platform/restic"

# --- backup job + systemd timer --------------------------------------
install -m 755 platform/backup/viberator-backup.sh /usr/local/bin/viberator-backup
mkdir -p /var/backups/viberator /var/cache/restic /var/lib/node_exporter/textfile
chmod 700 /var/backups/viberator
cat > /etc/systemd/system/viberator-backup.service <<'EOF'
[Unit]
Description=Viberator pilot off-VPS backup (restic to Hetzner Object Storage)
After=network-online.target docker.service k3s.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/viberator-backup
EOF
cat > /etc/systemd/system/viberator-backup.timer <<'EOF'
[Unit]
Description=Daily viberator pilot backup

[Timer]
OnCalendar=*-*-* 03:30:00
RandomizedDelaySec=30m
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now viberator-backup.timer
systemctl list-timers viberator-backup.timer --no-pager | head -3

# --- init restic repository if needed --------------------------------
set -a; . /root/backup-s3.env; set +a
HOST=$(printf '%s' "$AWS_API_URL" | sed -E 's#^[a-z]+://##; s#/.*##')
export AWS_DEFAULT_REGION="${HOST%%.*}"
export RESTIC_REPOSITORY="s3:https://${HOST}/${AWS_BUCKET}/viberator"
export RESTIC_PASSWORD_FILE=/root/restic-password
export RESTIC_CACHE_DIR=/var/cache/restic
if restic snapshots >/dev/null 2>&1; then
  echo "restic repository exists: $RESTIC_REPOSITORY"
else
  restic init
  echo "restic repository initialized: $RESTIC_REPOSITORY"
fi
echo "backups installed; first run: systemctl start viberator-backup"
