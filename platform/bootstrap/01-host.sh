#!/usr/bin/env bash
# Pilot host bootstrap: Docker + k3s + Rancher (Docker container) on one VPS.
# Idempotent: safe to re-run. Run as root on Ubuntu 24.04.
# Versions are pinned; bump deliberately and record in docs/install-log.md.
set -euo pipefail

K3S_VERSION="${K3S_VERSION:-v1.36.6+k3s1}"
RANCHER_VERSION="${RANCHER_VERSION:-v2.16.0}"
RANCHER_HTTPS_PORT="${RANCHER_HTTPS_PORT:-8443}"
PUBLIC_IP="${PUBLIC_IP:?set PUBLIC_IP to the host public IPv4}"

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl ca-certificates docker.io docker-compose-v2 >/dev/null
systemctl enable --now docker

# --- k3s single node, embedded etcd, Traefik and local-path kept ---
mkdir -p /etc/rancher/k3s
cat > /etc/rancher/k3s/config.yaml <<EOF
cluster-init: true
tls-san:
  - ${PUBLIC_IP}
write-kubeconfig-mode: "0640"
EOF
if ! k3s --version 2>/dev/null | grep -q "${K3S_VERSION}"; then
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="${K3S_VERSION}" sh -s - server
fi
for i in $(seq 1 60); do
  k3s kubectl get node --no-headers 2>/dev/null | grep -q " Ready " && break
  sleep 5
done
k3s kubectl get nodes

# --- Rancher in Docker, outside the cluster (pilot compromise, see ADR) ---
mkdir -p /opt/rancher
if [ ! -f /root/.rancher-bootstrap-password ]; then
  openssl rand -hex 24 > /root/.rancher-bootstrap-password
  chmod 600 /root/.rancher-bootstrap-password
fi
cat > /opt/rancher/compose.yaml <<EOF
services:
  rancher:
    image: rancher/rancher:${RANCHER_VERSION}
    container_name: rancher
    restart: unless-stopped
    privileged: true
    # TLS terminates at the cluster Traefik (03-rancher-ingress.sh) with a
    # Let's Encrypt cert; Traefik talks to Rancher HTTPS with verification
    # skipped on the host-local hop. Agents use the system CA store
    # (agent-tls-mode, set in 02-import-cluster.py).
    cpus: 2.0
    mem_limit: 6g
    ports:
      # HTTPS for Traefik via the host IP; not opened in the Hetzner
      # firewall. HTTP stays on loopback.
      - "127.0.0.1:8080:80"
      - "${PUBLIC_IP}:${RANCHER_HTTPS_PORT}:443"
    environment:
      CATTLE_BOOTSTRAP_PASSWORD: "$(cat /root/.rancher-bootstrap-password)"
    volumes:
      - rancher-data:/var/lib/rancher
volumes:
  rancher-data:
EOF
chmod 600 /opt/rancher/compose.yaml
docker compose -f /opt/rancher/compose.yaml up -d
for i in $(seq 1 60); do
  curl -sk "https://${PUBLIC_IP}:${RANCHER_HTTPS_PORT}/ping" | grep -q pong && break
  sleep 5
done
curl -sk "https://${PUBLIC_IP}:${RANCHER_HTTPS_PORT}/ping"; echo
docker ps --filter name=rancher --format '{{.Names}} {{.Image}} {{.Status}}'
echo "bootstrap password: /root/.rancher-bootstrap-password (root only)"
