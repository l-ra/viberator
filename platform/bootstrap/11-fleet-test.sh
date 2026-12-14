#!/usr/bin/env bash
# Fleet GitRepo test (#5 remainder): repo in Forgejo with a test bundle,
# GitRepo in Rancher fleet-default targeting env=pilot, verify deployment.
# Idempotent. Run as root.
set -euo pipefail

FJ_PASS="$(cat /root/forgejo-admin-password)"
FJ="https://git.vib.xmob.cz/api/v1"
auth=(-s -u "platform-admin:${FJ_PASS}")

# Repository platform-admin/fleet-test (private).
if ! curl "${auth[@]}" "${FJ}/repos/platform-admin/fleet-test" | grep -q '"id"'; then
  curl "${auth[@]}" -X POST "${FJ}/user/repos" -H 'Content-Type: application/json' \
    -d '{"name":"fleet-test","private":true,"auto_init":true,"default_branch":"main"}' >/dev/null
fi
# Bundle manifest via contents API (create or update).
CONTENT="$(printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: fleet-test\n  namespace: apps\ndata:\n  deployed-by: fleet\n' | base64 -w0)"
SHA="$(curl "${auth[@]}" "${FJ}/repos/platform-admin/fleet-test/contents/bundle/configmap.yaml" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("sha",""))' 2>/dev/null || true)"
if [ -n "${SHA}" ]; then
  curl "${auth[@]}" -X PUT "${FJ}/repos/platform-admin/fleet-test/contents/bundle/configmap.yaml" \
    -H 'Content-Type: application/json' \
    -d "{\"content\":\"${CONTENT}\",\"sha\":\"${SHA}\",\"message\":\"fleet test bundle\"}" >/dev/null
else
  curl "${auth[@]}" -X POST "${FJ}/repos/platform-admin/fleet-test/contents/bundle/configmap.yaml" \
    -H 'Content-Type: application/json' \
    -d "{\"content\":\"${CONTENT}\",\"message\":\"fleet test bundle\"}" >/dev/null
fi

# Fleet needs credentials for the private repo: basic-auth secret in
# fleet-default inside Rancher's local cluster, via Rancher API.
RANCHER_PASS="$(cat /root/.rancher-bootstrap-password)"
python3 - "${RANCHER_PASS}" "${FJ_PASS}" <<'PY'
import base64, json, ssl, sys, urllib.request
ctx = ssl._create_unverified_context()
base = "https://rancher.vib.xmob.cz"
def req(method, path, body=None, token=None):
    r = urllib.request.Request(base + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Content-Type": "application/json"})
    if token: r.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(r, context=ctx, timeout=60) as resp:
            return resp.status, json.loads(resp.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode() or "{}")
_, login = req("POST", "/v3-public/localProviders/local?action=login",
               {"username": "admin", "password": sys.argv[1]})
token = login["token"]
secret = {
  "apiVersion": "v1", "kind": "Secret",
  "metadata": {"name": "forgejo-fleet", "namespace": "fleet-default"},
  "type": "kubernetes.io/basic-auth",
  "data": {"username": base64.b64encode(b"platform-admin").decode(),
           "password": base64.b64encode(sys.argv[2].encode()).decode()},
}
status, _ = req("POST", "/k8s/clusters/local/api/v1/namespaces/fleet-default/secrets", secret, token)
print("secret", status)
gitrepo = {
  "apiVersion": "fleet.cattle.io/v1alpha1", "kind": "GitRepo",
  "metadata": {"name": "fleet-test", "namespace": "fleet-default"},
  "spec": {
    "repo": "https://git.vib.xmob.cz/platform-admin/fleet-test.git",
    "branch": "main", "paths": ["bundle"],
    "clientSecretName": "forgejo-fleet",
    "targets": [{"clusterSelector": {"matchLabels": {"env": "pilot"}}}],
  },
}
status, body = req("POST", "/k8s/clusters/local/apis/fleet.cattle.io/v1alpha1/namespaces/fleet-default/gitrepos", gitrepo, token)
print("gitrepo", status, json.dumps(body)[:200])
PY

for i in $(seq 1 36); do
  if k3s kubectl -n apps get configmap fleet-test >/dev/null 2>&1; then
    k3s kubectl -n apps get configmap fleet-test -o yaml | grep -A2 '^data:'
    echo "fleet test bundle deployed"
    exit 0
  fi
  sleep 10
done
echo "fleet test bundle not deployed in time" >&2
exit 1
