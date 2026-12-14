#!/usr/bin/env bash
# Builder agent (#13). The ingress in builder-agent.yaml points at the
# OIDC proxy, so run 19-builder-auth-proxy.sh after this script (and
# again after rotating the server password).
set -euo pipefail
cd "$(dirname "$0")/../.."
[ -f /root/builder-server-password ] || { printf %s "$(openssl rand -hex 24)" > /root/builder-server-password; chmod 600 /root/builder-server-password; }
k3s kubectl -n agents create secret generic builder-secrets \
  --from-literal=server-password="$(cat /root/builder-server-password)" \
  --from-literal=gateway-key="$(cat /root/gateway-builder-key)" \
  --dry-run=client -o yaml | k3s kubectl apply -f -
k3s kubectl apply -f platform/manifests/builder-agent.yaml
k3s kubectl -n agents rollout status deploy/builder --timeout=300s
k3s kubectl -n agents get pods
curl -s -o /dev/null -w 'builder https %{http_code}\n' https://builder.vib.xmob.cz/
