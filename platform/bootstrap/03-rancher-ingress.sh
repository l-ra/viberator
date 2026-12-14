#!/usr/bin/env bash
# Expose Rancher through the cluster Traefik at rancher.vib.xmob.cz with a
# Let's Encrypt certificate (cert-manager, HTTP-01). Run as root on the host
# after 01-host.sh and BEFORE 02-import-cluster.py: cert-manager must exist
# before the cluster import or rancher-webhook cannot get its certificate.
# Idempotent.
set -euo pipefail

CERT_MANAGER_VERSION="${CERT_MANAGER_VERSION:-v1.21.3}"
RANCHER_HOST="${RANCHER_HOST:-rancher.vib.xmob.cz}"
MANIFEST="$(dirname "$0")/../manifests/rancher-ingress.yaml"

# cert-manager, pinned release manifest
k3s kubectl apply -f "https://github.com/cert-manager/cert-manager/releases/download/${CERT_MANAGER_VERSION}/cert-manager.yaml"
k3s kubectl -n cert-manager rollout status deploy/cert-manager --timeout=300s
k3s kubectl -n cert-manager rollout status deploy/cert-manager-webhook --timeout=300s
k3s kubectl -n cert-manager rollout status deploy/cert-manager-cainjector --timeout=300s

# Issuer, external service to the Rancher container, ingress with TLS
k3s kubectl apply -f "${MANIFEST}"

# Wait for the certificate, then verify the public endpoint end to end.
for i in $(seq 1 60); do
  ready=$(k3s kubectl -n platform get certificate rancher-vib-xmob-cz-tls \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [ "${ready}" = "True" ] && break
  sleep 10
done
k3s kubectl -n platform get certificate,ingressroute
curl -s "https://${RANCHER_HOST}/ping"; echo
