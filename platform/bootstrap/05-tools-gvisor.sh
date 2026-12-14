#!/usr/bin/env bash
# Helm + gVisor (runsc) on the pilot host. Idempotent, pinned versions.
# Run as root. Restarting k3s briefly interrupts the cluster API.
set -euo pipefail

HELM_VERSION="${HELM_VERSION:-v3.22.2}"
GVISOR_RELEASE="${GVISOR_RELEASE:-20261207.3}"

if ! helm version --short 2>/dev/null | grep -q "${HELM_VERSION}"; then
  tmp="$(mktemp -d)"
  curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" -o "${tmp}/helm-${HELM_VERSION}-linux-amd64.tar.gz"
  curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" -o "${tmp}/helm.sha256sum"
  (cd "${tmp}" && sha256sum -c helm.sha256sum)
  tar -xzf "${tmp}/helm-${HELM_VERSION}-linux-amd64.tar.gz" -C "${tmp}"
  install -m 0755 "${tmp}/linux-amd64/helm" /usr/local/bin/helm
  rm -rf "${tmp}"
fi
helm version --short

command -v bzip2 >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq bzip2 >/dev/null; }
if ! runsc --version 2>/dev/null | grep -q "${GVISOR_RELEASE}"; then
  tmp="$(mktemp -d)"
  url="https://storage.googleapis.com/gvisor/releases/release/${GVISOR_RELEASE}/x86_64"
  curl -fsSL "${url}/gvisor.tar.bz2" -o "${tmp}/gvisor.tar.bz2"
  curl -fsSL "${url}/gvisor.tar.bz2.sha512" -o "${tmp}/gvisor.tar.bz2.sha512"
  (cd "${tmp}" && sha512sum -c gvisor.tar.bz2.sha512 && tar -xjf gvisor.tar.bz2)
  install -m 0755 "${tmp}/runsc" "${tmp}/containerd-shim-runsc-v1" /usr/local/bin/
  rm -rf /usr/local/bin/gvisor-bin
  cp -r "${tmp}/gvisor-bin" /usr/local/bin/
  rm -rf "${tmp}"
fi
runsc --version

# Register runsc with k3s containerd via its import directory.
dir=/var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d
mkdir -p "${dir}"
cat > "${dir}/runsc.toml" <<'EOF'
[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runsc]
  runtime_type = "io.containerd.runsc.v1"
EOF
systemctl restart k3s
for i in $(seq 1 60); do
  k3s kubectl get node --no-headers 2>/dev/null | grep -q " Ready " && break
  sleep 5
done
k3s kubectl get nodes
