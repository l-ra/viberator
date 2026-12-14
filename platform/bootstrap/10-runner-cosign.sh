#!/usr/bin/env bash
# Forgejo runner registration + cosign keypair (#8). Idempotent.
# Cosign private key: /root/cosign.key (0600), password /root/cosign-password.
# Public key is committed to platform/cosign.pub by the operator after first run.
set -euo pipefail
cd "$(dirname "$0")/../.."

COSIGN_VERSION="${COSIGN_VERSION:-v3.1.6}"
if ! cosign version 2>/dev/null | grep -q "${COSIGN_VERSION#v}"; then
  curl -fsSL "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-amd64" \
    -o /usr/local/bin/cosign
  chmod +x /usr/local/bin/cosign
fi
cosign version | head -3
if [ ! -f /root/cosign.key ]; then
  [ -f /root/cosign-password ] || { printf %s "$(openssl rand -hex 24)" > /root/cosign-password; chmod 600 /root/cosign-password; }
  COSIGN_PASSWORD="$(cat /root/cosign-password)" cosign generate-key-pair --output-key-prefix /root/cosign
  chmod 600 /root/cosign.key
fi
cp /root/cosign.pub platform/cosign.pub

# Runner registration token via Forgejo admin API.
ADMIN_PASS="$(cat /root/forgejo-admin-password)"
TOKEN="$(curl -s -u "platform-admin:${ADMIN_PASS}" \
  https://git.vib.xmob.cz/api/v1/admin/actions/runners/registration-token | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')"
k3s kubectl -n sandbox create secret generic forgejo-runner-token \
  --from-literal=token="${TOKEN}" --dry-run=client -o yaml | k3s kubectl apply -f -
# Sandbox egress to Traefik for git.vib.xmob.cz hairpin.
k3s kubectl apply -f platform/manifests/kube-api-egress.yaml >/dev/null
k3s kubectl apply -f platform/manifests/forgejo-runner.yaml
k3s kubectl -n sandbox rollout status deploy/forgejo-runner --timeout=300s
sleep 10
curl -s -u "platform-admin:${ADMIN_PASS}" https://git.vib.xmob.cz/api/v1/admin/actions/runners | head -c 400; echo
