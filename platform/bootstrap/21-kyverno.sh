#!/usr/bin/env bash
# Kyverno admission policies (#15 hardening, phase 6 step 5).
# Idempotent. Run as root from a repo checkout, after 18 (registry-pull
# token) and 20 (release signing). Re-run after rotating the
# registry-pull token (18) to refresh the copy in the kyverno namespace.
#
# Kyverno v1.19.2 (Helm chart 3.9.2, pinned): the last release line
# that runs kyverno.io ClusterPolicy; 1.20 removes it for the CEL
# policies.kyverno.io types, so upgrading past 1.19 means migrating
# platform/manifests/kyverno-policies.yaml first. Values (webhook
# scoped to the workload namespaces only, replicas, resources) are in
# platform/values/kyverno.yaml; the policies themselves and the
# platform-namespace exclusions are documented in the manifests.
set -euo pipefail
cd "$(dirname "$0")/../.."
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

KYVERNO_CHART=3.9.2

# The public key embedded in the policy must be platform/cosign.pub.
while IFS= read -r line; do
  grep -qF -- "$line" platform/manifests/kyverno-policies.yaml || {
    echo "cosign public key in kyverno-policies.yaml drifted from platform/cosign.pub" >&2
    exit 1; }
done < platform/cosign.pub

[ -f /root/registry-pull-token ] || {
  echo "missing /root/registry-pull-token, run 18-registry-pull.sh first" >&2; exit 1; }

# Namespace (PSS restricted), egress NetworkPolicy, secret-read RBAC.
k3s kubectl apply -f platform/manifests/kyverno-namespace.yaml

# Registry credentials for signature verification: same read-only
# registry-pull credential as the apps/preview pull secret, copied
# into the kyverno namespace. Value never printed.
k3s kubectl -n kyverno create secret docker-registry forgejo-pull \
  --docker-server=git.vib.xmob.cz \
  --docker-username=registry-pull \
  --docker-password="$(cat /root/registry-pull-token)" \
  --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
echo "secret forgejo-pull in namespace kyverno refreshed"

helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
helm repo update kyverno >/dev/null
helm upgrade --install kyverno kyverno/kyverno --version "${KYVERNO_CHART}" \
  -n kyverno -f platform/values/kyverno.yaml --wait --timeout 10m

for deploy in kyverno-admission-controller kyverno-background-controller \
              kyverno-cleanup-controller kyverno-reports-controller; do
  k3s kubectl -n kyverno rollout status "deploy/${deploy}" --timeout=300s
done

# ClusterPolicies. Default Enforce; KYVERNO_AUDIT=1 applies the same
# file with every failureAction flipped to Audit (first rollout and
# future policy changes go through an audit pass before enforcing).
if [ "${KYVERNO_AUDIT:-0}" = "1" ]; then
  sed 's/failureAction: Enforce/failureAction: Audit/; s/validationFailureAction: Enforce/validationFailureAction: Audit/' \
    platform/manifests/kyverno-policies.yaml | k3s kubectl apply -f -
  echo "policies applied in Audit mode (KYVERNO_AUDIT=1)"
else
  k3s kubectl apply -f platform/manifests/kyverno-policies.yaml
fi
k3s kubectl wait --for=condition=Ready clusterpolicy/viberator-app-images \
  clusterpolicy/viberator-workload-isolation --timeout=120s

k3s kubectl -n kyverno get pods
k3s kubectl get clusterpolicy
