#!/usr/bin/env bash
# Documentation site https://docs.vib.xmob.cz (#18).
# git-sync pulls docs/ from l-ra/viberator main every 60 s, pandoc
# renders HTML, nginx serves it; two oauth2-proxy instances enforce
# Keycloak groups (ai-user+ for the user guide, ai-platform-admin for
# /admin/). A push to main is live within ~2 minutes, no manual step.
# Secrets: /root/docs-auth-proxy-{oidc,cookie}-secret (0600), copied
# into OpenBao kv/platform/docs-auth-proxy, synced by External Secrets.
# Idempotent. Run as root from a repo checkout.
set -euo pipefail
cd "$(dirname "$0")/../.."

[ -f /root/docs-auth-proxy-oidc-secret ] || {
  printf %s "$(openssl rand -hex 24)" > /root/docs-auth-proxy-oidc-secret
  chmod 600 /root/docs-auth-proxy-oidc-secret; }
[ -f /root/docs-auth-proxy-cookie-secret ] || {
  printf %s "$(openssl rand -base64 32 | tr -d '\n' | tr '+/' '-_')" \
    > /root/docs-auth-proxy-cookie-secret
  chmod 600 /root/docs-auth-proxy-cookie-secret; }

# Keycloak client via Admin API (same pattern as 19-builder-auth-proxy.sh).
KC=https://auth.vib.xmob.cz
TOKEN="$(curl -s -X POST "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli -d username=admin \
  -d "password=$(cat /root/keycloak-admin-password)" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')"
api() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }
CID="$(api "$KC/admin/realms/viberator/clients?clientId=docs-auth-proxy" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')"
BODY="$(python3 - <<'PYEOF'
import json
print(json.dumps({
 "clientId": "docs-auth-proxy", "enabled": True,
 "protocol": "openid-connect", "publicClient": False,
 "standardFlowEnabled": True, "directAccessGrantsEnabled": False,
 "serviceAccountsEnabled": False,
 "secret": open("/root/docs-auth-proxy-oidc-secret").read(),
 "redirectUris": ["https://docs.vib.xmob.cz/oauth2/callback",
                  "https://docs.vib.xmob.cz/oauth2-admin/callback"],
 "webOrigins": ["https://docs.vib.xmob.cz"],
 "attributes": {"pkce.code.challenge.method": "S256"},
 "protocolMappers": [
  {"name": "groups", "protocol": "openid-connect",
   "protocolMapper": "oidc-group-membership-mapper",
   "config": {"full.path": "false", "id.token.claim": "true",
              "access.token.claim": "true", "userinfo.token.claim": "true",
              "claim.name": "groups"}},
 ]}))
PYEOF
)"
if [ -z "$CID" ]; then
  api -X POST "$KC/admin/realms/viberator/clients" -d "$BODY" \
    -o /dev/null -w 'keycloak client docs-auth-proxy create %{http_code}\n'
else
  api -X PUT "$KC/admin/realms/viberator/clients/$CID" -d "$BODY" \
    -o /dev/null -w 'keycloak client docs-auth-proxy update %{http_code}\n'
fi

# Secrets into OpenBao (merge), synced by External Secrets into docs ns.
BAO_TOKEN="$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')"
EXISTING="$(k3s kubectl -n data exec openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv get -format=json kv/platform/docs-auth-proxy 2>/dev/null \
  | python3 -c 'import sys,json;print(json.dumps(json.load(sys.stdin)["data"]["data"]))' 2>/dev/null || echo '{}')"
MERGED="$(EXISTING="$EXISTING" python3 - <<'PYEOF'
import json, os, shlex
d = json.loads(os.environ["EXISTING"])
d.update({
    "OAUTH2_PROXY_CLIENT_SECRET": open("/root/docs-auth-proxy-oidc-secret").read(),
    "OAUTH2_PROXY_COOKIE_SECRET": open("/root/docs-auth-proxy-cookie-secret").read(),
})
print(" ".join(f"{k}={shlex.quote(str(v))}" for k, v in d.items()))
PYEOF
)"
# shellcheck disable=SC2086
k3s kubectl -n data exec -i openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv put kv/platform/docs-auth-proxy ${MERGED} >/dev/null
echo "openbao kv/platform/docs-auth-proxy ok (merged)"

# Identity ingress must allow the docs proxies to reach Keycloak.
k3s kubectl apply -f platform/manifests/component-ingress.yaml
# Egress proxy ingress must allow the docs namespace (git-sync).
k3s kubectl apply -f platform/manifests/network-policies.yaml
k3s kubectl apply -f platform/manifests/docs-site.yaml
k3s kubectl -n docs annotate externalsecret docs-auth-proxy-secrets \
  "force-sync=$(date +%s)" --overwrite >/dev/null || true
for i in $(seq 1 30); do
  k3s kubectl -n docs get secret docs-auth-proxy-secrets >/dev/null 2>&1 && break
  sleep 2
done
k3s kubectl -n docs rollout status deploy/docs-site --timeout=300s
k3s kubectl -n docs rollout status deploy/docs-auth-proxy --timeout=300s
k3s kubectl -n docs rollout status deploy/docs-admin-proxy --timeout=300s
k3s kubectl -n docs wait --for=condition=Ready certificate/docs-vib-xmob-cz --timeout=300s
k3s kubectl -n docs get pods,ingress,certificate
# Unauthenticated requests must redirect to Keycloak, not serve docs.
curl -s -o /dev/null -w 'docs unauth https %{http_code} -> %{redirect_url}\n' \
  https://docs.vib.xmob.cz/
curl -s -o /dev/null -w 'docs admin unauth https %{http_code} -> %{redirect_url}\n' \
  https://docs.vib.xmob.cz/admin/
echo "docs site ready: https://docs.vib.xmob.cz"
