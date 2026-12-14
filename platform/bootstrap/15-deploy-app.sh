#!/usr/bin/env bash
# Deploy an app via Fleet GitRepo from its Forgejo repo chart/ (#12).
# Usage: 15-deploy-app.sh <name>
# Image pull uses the read-only registry-pull token (18-registry-pull.sh),
# never Forgejo admin credentials.
set -euo pipefail
APP="${1:?app name}"
[ -f /root/registry-pull-token ] || { echo "run 18-registry-pull.sh first (pull token missing)"; exit 1; }
for ns in apps preview; do
  k3s kubectl -n "${ns}" create secret docker-registry forgejo-pull \
    --docker-server=git.vib.xmob.cz \
    --docker-username=registry-pull \
    --docker-password="$(cat /root/registry-pull-token)" \
    --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
  k3s kubectl -n "${ns}" patch serviceaccount default --type=merge \
    -p '{"imagePullSecrets":[{"name":"forgejo-pull"}]}' >/dev/null
done
echo "pull secret forgejo-pull ok (registry-pull, read:package)"
RANCHER=https://rancher.vib.xmob.cz
TOKEN=$(curl -s -X POST "$RANCHER/v3-public/localProviders/local?action=login" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"admin\",\"password\":\"$(cat /root/.rancher-bootstrap-password)\"}" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
api() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }
# basic-auth secret for Fleet to read Forgejo (idempotent-ish)
AUTH=$(printf 'platform-admin:%s' "$(cat /root/forgejo-admin-password)" | base64 -w0)
api -X POST "$RANCHER/k8s/clusters/local/api/v1/namespaces/fleet-default/secrets" -d "{
 \"apiVersion\":\"v1\",\"kind\":\"Secret\",
 \"metadata\":{\"name\":\"forgejo-fleet\",\"namespace\":\"fleet-default\"},
 \"type\":\"kubernetes.io/basic-auth\",
 \"data\":{\"username\":\"$(printf platform-admin | base64 -w0)\",\"password\":\"$(cat /root/forgejo-admin-password | base64 -w0)\"}}" \
 -o /dev/null -w 'secret %{http_code}\n'
BODY=$(APP="$APP" python3 - <<'PYEOF'
import json,os
app=os.environ["APP"]
print(json.dumps({"apiVersion":"fleet.cattle.io/v1alpha1","kind":"GitRepo",
 "metadata":{"name":app,"namespace":"fleet-default"},
 "spec":{"repo":f"https://git.vib.xmob.cz/ai-platform/{app}.git","branch":"main",
  "paths":["chart"],"clientSecretName":"forgejo-fleet",
  "targets":[{"clusterSelector":{"matchLabels":{"env":"pilot"}}}]}}))
PYEOF
)
code=$(api -X POST "$RANCHER/k8s/clusters/local/apis/fleet.cattle.io/v1alpha1/namespaces/fleet-default/gitrepos" \
  -d "$BODY" -o /dev/null -w '%{http_code}')
echo "gitrepo ${code}"
if [ "$code" = "409" ]; then
  # Already exists (e.g. repo moved to org): patch the repo URL.
  curl -s -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/merge-patch+json' -X PATCH \
    "$RANCHER/k8s/clusters/local/apis/fleet.cattle.io/v1alpha1/namespaces/fleet-default/gitrepos/${APP}" \
    -d "{\"spec\":{\"repo\":\"https://git.vib.xmob.cz/ai-platform/${APP}.git\"}}" \
    -o /dev/null -w 'gitrepo patch %{http_code}\n'
fi
for i in $(seq 1 36); do
  if k3s kubectl -n apps get deploy "$APP" >/dev/null 2>&1; then break; fi
  sleep 10
done
k3s kubectl -n apps rollout status "deploy/${APP}" --timeout=300s
curl -s -o /dev/null -w "${APP} https %{http_code}\n" "https://${APP}.vib.xmob.cz/health"
