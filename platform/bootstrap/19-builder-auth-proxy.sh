#!/usr/bin/env bash
# OIDC proxy in front of the builder agent (#13 remainder).
# oauth2-proxy v7.15.6 (platform/manifests/builder-auth-proxy.yaml)
# authenticates against Keycloak realm viberator; only groups
# ai-builder and ai-platform-admin pass. The OpenCode server password
# stays as a second layer: an nginx sidecar in the proxy pod injects it
# as HTTP Basic Auth (fixed username "opencode", which OpenCode checks)
# server-side, users never type it. oauth2-proxy alone cannot do this:
# it would send the Keycloak subject as the basic-auth username.
# Secrets: /root/builder-auth-proxy-{oidc,cookie}-secret (0600) and the
# existing /root/builder-server-password (16-builder-agent.sh), copied
# into OpenBao kv/platform/builder-auth-proxy and synced by External
# Secrets. Rotating the server password = rerun 16, then this script.
# Idempotent. Run as root from a repo checkout, after 16.
set -euo pipefail
cd "$(dirname "$0")/../.."

[ -f /root/builder-server-password ] || {
  echo "missing /root/builder-server-password, run 16-builder-agent.sh first" >&2; exit 1; }
[ -f /root/builder-auth-proxy-oidc-secret ] || {
  printf %s "$(openssl rand -hex 24)" > /root/builder-auth-proxy-oidc-secret
  chmod 600 /root/builder-auth-proxy-oidc-secret; }
[ -f /root/builder-auth-proxy-cookie-secret ] || {
  # 32 random bytes, base64url: oauth2-proxy cookie secret.
  printf %s "$(openssl rand -base64 32 | tr -d '\n' | tr '+/' '-_')" \
    > /root/builder-auth-proxy-cookie-secret
  chmod 600 /root/builder-auth-proxy-cookie-secret; }

# Keycloak client via Admin API (same pattern as 13-open-webui.sh).
KC=https://auth.vib.xmob.cz
TOKEN="$(curl -s -X POST "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli -d username=admin \
  -d "password=$(cat /root/keycloak-admin-password)" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')"
api() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }
CID="$(api "$KC/admin/realms/viberator/clients?clientId=builder-auth-proxy" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')"
BODY="$(python3 - <<'PYEOF'
import json
print(json.dumps({
 "clientId": "builder-auth-proxy", "enabled": True,
 "protocol": "openid-connect", "publicClient": False,
 "standardFlowEnabled": True, "directAccessGrantsEnabled": False,
 "serviceAccountsEnabled": False,
 "secret": open("/root/builder-auth-proxy-oidc-secret").read(),
 "redirectUris": ["https://builder.vib.xmob.cz/oauth2/callback"],
 "webOrigins": ["https://builder.vib.xmob.cz"],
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
    -o /dev/null -w 'keycloak client builder-auth-proxy create %{http_code}\n'
else
  api -X PUT "$KC/admin/realms/viberator/clients/$CID" -d "$BODY" \
    -o /dev/null -w 'keycloak client builder-auth-proxy update %{http_code}\n'
fi

# Secrets into OpenBao (merge, like 14-provision-app.sh), synced by
# External Secrets into namespace agents as OAUTH2_PROXY_* env vars.
BAO_TOKEN="$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')"
EXISTING="$(k3s kubectl -n data exec openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv get -format=json kv/platform/builder-auth-proxy 2>/dev/null \
  | python3 -c 'import sys,json;print(json.dumps(json.load(sys.stdin)["data"]["data"]))' 2>/dev/null || echo '{}')"
MERGED="$(EXISTING="$EXISTING" python3 - <<'PYEOF'
import json, os, shlex
d = json.loads(os.environ["EXISTING"])
d.pop("OAUTH2_PROXY_BASIC_AUTH_PASSWORD", None)
import base64
basic = base64.b64encode(
    ("opencode:" + open("/root/builder-server-password").read()).encode()).decode()
d.update({
    "OAUTH2_PROXY_CLIENT_SECRET": open("/root/builder-auth-proxy-oidc-secret").read(),
    "OAUTH2_PROXY_COOKIE_SECRET": open("/root/builder-auth-proxy-cookie-secret").read(),
    "BUILDER_BASIC_AUTH": basic,
})
print(" ".join(f"{k}={shlex.quote(str(v))}" for k, v in d.items()))
PYEOF
)"
# shellcheck disable=SC2086
k3s kubectl -n data exec -i openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv put kv/platform/builder-auth-proxy ${MERGED} >/dev/null
echo "openbao kv/platform/builder-auth-proxy ok (merged)"

# Apply order matters: proxy + its policies first (old namespace policy
# still allows everything intra-namespace), then the tightened
# default-deny, then switch the ingress to the proxy.
k3s kubectl apply -f platform/manifests/builder-auth-proxy.yaml
for es in builder-auth-proxy-secrets builder-auth-injector-secret; do
  k3s kubectl -n agents annotate externalsecret "$es" \
    "force-sync=$(date +%s)" --overwrite >/dev/null
done
for i in $(seq 1 30); do
  k3s kubectl -n agents get secret builder-auth-proxy-secrets >/dev/null 2>&1 && \
  k3s kubectl -n agents get secret builder-auth-injector-secret >/dev/null 2>&1 && break
  sleep 2
done
k3s kubectl -n agents rollout status deploy/builder-auth-proxy --timeout=300s
k3s kubectl apply -f platform/manifests/network-policies.yaml
k3s kubectl apply -f platform/manifests/builder-agent.yaml
k3s kubectl -n agents get pods,ingress,netpol
# Unauthenticated request must redirect to Keycloak, not reach OpenCode.
curl -s -o /dev/null -w 'builder unauth https %{http_code} -> %{redirect_url}\n' \
  https://builder.vib.xmob.cz/
echo "builder OIDC proxy ready"
