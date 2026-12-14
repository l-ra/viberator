#!/usr/bin/env bash
# Namespaces, quotas, network policies, egress proxy, gVisor RuntimeClass (#6).
# Idempotent. Run as root on the host from a repository checkout.
set -euo pipefail
cd "$(dirname "$0")/../.."
k3s kubectl apply -f platform/manifests/namespaces.yaml
k3s kubectl apply -f platform/manifests/network-policies.yaml
k3s kubectl apply -f platform/manifests/egress-proxy.yaml
k3s kubectl -n egress rollout status deploy/egress-proxy --timeout=300s
k3s kubectl get ns -l app.kubernetes.io/part-of=viberator
k3s kubectl get runtimeclass gvisor
