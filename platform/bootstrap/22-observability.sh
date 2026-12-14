#!/usr/bin/env bash
# Observability base (phase 6 step 7, issue #17): Prometheus,
# Alertmanager, kube-state-metrics, node-exporter, blackbox-exporter,
# Grafana (Keycloak OIDC, ai-platform-admin only), Loki + Alloy.
# Idempotent. Run as root from a repo checkout, after 07 (data/OpenBao),
# 08 (Keycloak) and 12 (gateway).
#
# Pinned versions live in platform/manifests/observability.yaml
# (Prometheus v3.13.7 LTS, Alertmanager v0.35.1, Grafana 13.4.0,
# Loki 3.7.11, Alloy v1.22.0, kube-state-metrics v2.20.0,
# node-exporter v1.13.1, blackbox-exporter v0.29.1). Configs live in
# platform/observability/ and become ConfigMaps here; a config change
# rolls the affected deployment via a hash annotation.
#
# Secrets (never in git): /root/grafana-{admin-password,oidc-secret,
# db-password} (0600), copied into OpenBao kv/platform/grafana and
# synced by External Secrets. The Grafana admin password is break-glass
# only; humans log in through Keycloak.
set -euo pipefail
cd "$(dirname "$0")/../.."
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

for f in grafana-admin-password grafana-oidc-secret grafana-db-password; do
  [ -f "/root/${f}" ] || { printf %s "$(openssl rand -hex 24)" > "/root/${f}"; chmod 600 "/root/${f}"; }
done

# Keycloak client grafana via Admin API (same pattern as 19).
KC=https://auth.vib.xmob.cz
TOKEN="$(curl -s "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli -d username=admin \
  -d "password=$(cat /root/keycloak-admin-password)" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')"
api() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }
CID="$(api "$KC/admin/realms/viberator/clients?clientId=grafana" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')"
BODY="$(python3 - <<'PYEOF'
import json
print(json.dumps({
 "clientId": "grafana", "enabled": True,
 "protocol": "openid-connect", "publicClient": False,
 "standardFlowEnabled": True, "directAccessGrantsEnabled": False,
 "serviceAccountsEnabled": False,
 "secret": open("/root/grafana-oidc-secret").read(),
 "redirectUris": ["https://grafana.vib.xmob.cz/login/generic_oauth"],
 "webOrigins": ["https://grafana.vib.xmob.cz"],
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
    -o /dev/null -w 'keycloak client grafana create %{http_code}\n'
else
  api -X PUT "$KC/admin/realms/viberator/clients/$CID" -d "$BODY" \
    -o /dev/null -w 'keycloak client grafana update %{http_code}\n'
fi

# Read-only PostgreSQL access for the gateway usage view: role
# grafana_ro can SELECT only the observability_gateway_usage view
# (started_at, key name from api-key metadata, model, status, token
# counts) -- no request payloads, no budget table (its budget_id
# embeds key material), no config resources.
DB_PASS="$(cat /root/grafana-db-password)"
psql_super() { k3s kubectl -n data exec postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
# Heredoc SQL needs stdin forwarded into the pod.
psql_super_i() { k3s kubectl -n data exec -i postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
if [ "$(psql_super -tc "SELECT 1 FROM pg_roles WHERE rolname='grafana_ro'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE ROLE grafana_ro LOGIN PASSWORD '${DB_PASS}'" >/dev/null
else
  psql_super -c "ALTER ROLE grafana_ro PASSWORD '${DB_PASS}'" >/dev/null
fi
psql_super_i -d gateway <<'SQL' >/dev/null
CREATE OR REPLACE VIEW public.observability_gateway_usage AS
SELECT started_at,
       COALESCE(NULLIF(agentgateway_user, ''), '(no key)') AS key_name,
       gen_ai_request_model AS model,
       http_status,
       COALESCE(input_tokens, 0) AS input_tokens,
       COALESCE(output_tokens, 0) AS output_tokens,
       COALESCE(total_tokens, 0) AS total_tokens
FROM public.request_logs;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM grafana_ro;
GRANT CONNECT ON DATABASE gateway TO grafana_ro;
GRANT USAGE ON SCHEMA public TO grafana_ro;
GRANT SELECT ON public.observability_gateway_usage TO grafana_ro;
SQL
echo "postgres grafana_ro + observability_gateway_usage view ok"

# Secrets into OpenBao (merge, like 19), synced by External Secrets.
BAO_TOKEN="$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')"
EXISTING="$(k3s kubectl -n data exec openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv get -format=json kv/platform/grafana 2>/dev/null \
  | python3 -c 'import sys,json;print(json.dumps(json.load(sys.stdin)["data"]["data"]))' 2>/dev/null || echo '{}')"
MERGED="$(EXISTING="$EXISTING" python3 - <<'PYEOF'
import json, os, shlex
d = json.loads(os.environ["EXISTING"])
d.update({
    "GF_SECURITY_ADMIN_PASSWORD": open("/root/grafana-admin-password").read(),
    "GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET": open("/root/grafana-oidc-secret").read(),
    "GRAFANA_DB_PASSWORD": open("/root/grafana-db-password").read(),
})
print(" ".join(f"{k}={shlex.quote(str(v))}" for k, v in d.items()))
PYEOF
)"
# shellcheck disable=SC2086
k3s kubectl -n data exec -i openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv put kv/platform/grafana ${MERGED} >/dev/null
echo "openbao kv/platform/grafana ok (merged)"

# Namespaces/policies and the two service-port additions (agentgateway
# stats, keycloak management) from their source manifests.
k3s kubectl apply -f platform/manifests/namespaces.yaml >/dev/null
k3s kubectl apply -f platform/manifests/network-policies.yaml >/dev/null
k3s kubectl apply -f platform/manifests/kube-api-egress.yaml >/dev/null
k3s kubectl apply -f platform/manifests/component-ingress.yaml >/dev/null
k3s kubectl apply -f platform/manifests/gateway.yaml >/dev/null
k3s kubectl apply -f platform/manifests/keycloak.yaml >/dev/null
echo "namespaces, network policies, gateway/keycloak services applied"

# ConfigMaps from platform/observability/.
cm() { # name file...
  local name="$1"; shift
  local args=()
  for f in "$@"; do args+=("--from-file=$(basename "$f")=$f"); done
  k3s kubectl -n observability create configmap "$name" "${args[@]}" \
    --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
  echo "configmap $name ok"
}
# Prometheus mounts config and rules from two ConfigMaps; the config
# file name inside must stay prometheus.yaml.
k3s kubectl -n observability create configmap prometheus-config \
  --from-file=prometheus.yaml=platform/observability/prometheus.yaml \
  --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
echo "configmap prometheus-config ok"
cm prometheus-rules platform/observability/alert-rules.yaml
cm alertmanager-config platform/observability/alertmanager.yaml
cm blackbox-config platform/observability/blackbox.yaml
cm loki-config platform/observability/loki.yaml
k3s kubectl -n observability create configmap alloy-config \
  --from-file=config.alloy=platform/observability/alloy.alloy \
  --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
echo "configmap alloy-config ok"
cm grafana-datasources platform/observability/grafana-datasources.yaml
cm grafana-dashboard-provider platform/observability/grafana-dashboards.yaml
cm grafana-dashboard platform/observability/dashboard-pilot.json

k3s kubectl apply -f platform/manifests/observability.yaml >/dev/null
echo "observability manifests applied"

# Roll a deployment only when its config files changed.
roll_on_change() { # deployment file...
  local deploy="$1"; shift
  local hash
  hash="$(cat "$@" | sha256sum | cut -c1-16)"
  k3s kubectl -n observability patch "deploy/${deploy}" --type=merge \
    -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"observability/config-hash\":\"${hash}\"}}}}}" >/dev/null
}
roll_on_change prometheus platform/observability/prometheus.yaml platform/observability/alert-rules.yaml
roll_on_change alertmanager platform/observability/alertmanager.yaml
roll_on_change blackbox-exporter platform/observability/blackbox.yaml
roll_on_change loki platform/observability/loki.yaml
roll_on_change alloy platform/observability/alloy.alloy
roll_on_change grafana platform/observability/grafana-datasources.yaml \
  platform/observability/grafana-dashboards.yaml platform/observability/dashboard-pilot.json

k3s kubectl -n observability annotate externalsecret grafana-secrets \
  "force-sync=$(date +%s)" --overwrite >/dev/null
for i in $(seq 1 30); do
  k3s kubectl -n observability get secret grafana-secrets >/dev/null 2>&1 && break
  sleep 2
done

for deploy in prometheus alertmanager kube-state-metrics blackbox-exporter loki alloy grafana; do
  k3s kubectl -n observability rollout status "deploy/${deploy}" --timeout=600s
done
k3s kubectl -n observability-system rollout status daemonset/node-exporter --timeout=600s
k3s kubectl -n observability get pods
# Unauthenticated Grafana must offer the Keycloak login, not a form.
curl -s -o /dev/null -w 'grafana unauth https %{http_code}\n' https://grafana.vib.xmob.cz/login
echo "observability ready: https://grafana.vib.xmob.cz (Keycloak, ai-platform-admin only)"
