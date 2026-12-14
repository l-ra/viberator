#!/usr/bin/env bash
# Open WebUI (#10): DB, Keycloak OIDC client (+groups mapper), secret, deploy.
set -euo pipefail
cd "$(dirname "$0")/../.."

for f in open-webui-db-password open-webui-secret open-webui-oidc-secret open-webui-admin-password; do
  [ -f "/root/${f}" ] || { printf %s "$(openssl rand -hex 24)" > "/root/${f}"; chmod 600 "/root/${f}"; }
done
DB_PASS="$(cat /root/open-webui-db-password)"
psql_super() { k3s kubectl -n data exec postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
if [ "$(psql_super -tc "SELECT 1 FROM pg_roles WHERE rolname='openwebui'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE ROLE openwebui LOGIN PASSWORD '${DB_PASS}'" >/dev/null
else
  psql_super -c "ALTER ROLE openwebui PASSWORD '${DB_PASS}'" >/dev/null
fi
if [ "$(psql_super -tc "SELECT 1 FROM pg_database WHERE datname='openwebui'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE DATABASE openwebui OWNER openwebui" >/dev/null
fi
psql_super -d openwebui -c "CREATE EXTENSION IF NOT EXISTS vector" >/dev/null && echo "pgvector ok"

# Keycloak client via Admin API
KC=https://auth.vib.xmob.cz
TOKEN=$(curl -s -X POST "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli -d username=admin \
  -d "password=$(cat /root/keycloak-admin-password)" | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')
api() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }
CID=$(api "$KC/admin/realms/viberator/clients?clientId=open-webui" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')
BODY=$(python3 - <<PYEOF
import json
print(json.dumps({
 "clientId":"open-webui","enabled":True,"protocol":"openid-connect",
 "publicClient":False,"standardFlowEnabled":True,"directAccessGrantsEnabled":False,
 "secret":open("/root/open-webui-oidc-secret").read(),
 "redirectUris":["https://chat.vib.xmob.cz/oauth/oidc/callback"],
 "webOrigins":["https://chat.vib.xmob.cz"],
 "protocolMappers":[{"name":"groups","protocol":"openid-connect",
   "protocolMapper":"oidc-group-membership-mapper",
   "config":{"full.path":"false","id.token.claim":"true","access.token.claim":"true",
             "userinfo.token.claim":"true","claim.name":"groups"}}]}))
PYEOF
)
if [ -z "$CID" ]; then
  api -X POST "$KC/admin/realms/viberator/clients" -d "$BODY" -o /dev/null -w 'client create %{http_code}\n'
else
  api -X PUT "$KC/admin/realms/viberator/clients/$CID" -d "$BODY" -o /dev/null -w 'client update %{http_code}\n'
fi

k3s kubectl -n chat create secret generic open-webui-secrets \
  --from-literal=database-url="postgresql://openwebui:${DB_PASS}@postgres-rw.data:5432/openwebui" \
  --from-literal=webui-secret="$(cat /root/open-webui-secret)" \
  --from-literal=oidc-secret="$(cat /root/open-webui-oidc-secret)" \
  --from-literal=gateway-key="$(cat /root/gateway-chat-key)" \
  --from-literal=admin-password="$(cat /root/open-webui-admin-password)" \
  --dry-run=client -o yaml | k3s kubectl apply -f -

k3s kubectl apply -f platform/manifests/open-webui.yaml
k3s kubectl -n chat rollout status deploy/open-webui --timeout=600s
k3s kubectl -n chat get pods,certificate
# Open WebUI persists DEFAULT_USER_ROLE into its DB config on first start;
# env changes afterwards do not override it (#15 acceptance finding).
psql_super -d openwebui -c "UPDATE config SET value='\"pending\"' WHERE key='ui.default_user_role'" >/dev/null || true
curl -s -o /dev/null -w 'chat https %{http_code}\n' https://chat.vib.xmob.cz/health
