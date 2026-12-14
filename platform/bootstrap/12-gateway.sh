#!/usr/bin/env bash
# agentgateway + CLIProxyAPI (#9). Virtual keys in /root/gateway-*-key.
# Codex OAuth login is interactive (spike #3): after this script, run
#   kubectl -n gateway exec -it deploy/cliproxy -- /CLIProxyAPI/CLIProxyAPI --config /config/config.yaml --codex-device-login
# and approve the device code with the ChatGPT account.
set -euo pipefail
cd "$(dirname "$0")/../.."

for f in gateway-chat-key gateway-builder-key gateway-cliproxy-key gateway-db-password; do
  [ -f "/root/${f}" ] || { printf 'sk-%s' "$(openssl rand -hex 24)" > "/root/${f}"; chmod 600 "/root/${f}"; }
done
DB_PASS="$(cat /root/gateway-db-password | sed 's/^sk-//')"
psql_super() { k3s kubectl -n data exec postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
if [ "$(psql_super -tc "SELECT 1 FROM pg_roles WHERE rolname='gateway'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE ROLE gateway LOGIN PASSWORD '${DB_PASS}'" >/dev/null
else
  psql_super -c "ALTER ROLE gateway PASSWORD '${DB_PASS}'" >/dev/null
fi
if [ "$(psql_super -tc "SELECT 1 FROM pg_database WHERE datname='gateway'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE DATABASE gateway OWNER gateway" >/dev/null
fi

cat > /tmp/cliproxy-config.yaml <<EOF
host: ""
port: 8317
auth-dir: "/data/.cli-proxy-api"
api-keys:
  - "$(cat /root/gateway-cliproxy-key)"
debug: false
logging-to-file: false
remote-management:
  allow-remote: false
EOF
k3s kubectl -n gateway create secret generic cliproxy-config \
  --from-file=config.yaml=/tmp/cliproxy-config.yaml --dry-run=client -o yaml | k3s kubectl apply -f -
rm /tmp/cliproxy-config.yaml

cat > /tmp/agentgateway-config.yaml <<EOF
config:
  database:
    url: postgres://gateway:${DB_PASS}@postgres-rw.data:5432/gateway
llm:
  port: 4000
  policies:
    apiKey:
      mode: strict
      keys:
        - key: "$(cat /root/gateway-chat-key)"
          metadata: {name: chat}
          allowedModels: ["*"]
          budgets:
            - name: daily-tokens
              limit: {unit: Tokens, amount: 2000000}
              window: {rolling: 24h}
              onBudgetExceeded: Block
        - key: "$(cat /root/gateway-builder-key)"
          metadata: {name: builder}
          allowedModels: ["*"]
          budgets:
            - name: daily-tokens
              limit: {unit: Tokens, amount: 5000000}
              window: {rolling: 24h}
              onBudgetExceeded: Block
  models:
    - name: "*"
      provider: openAI
      params:
        apiKey: "$(cat /root/gateway-cliproxy-key)"
        baseUrl: "http://cliproxy.gateway:8317/v1"
EOF
k3s kubectl -n gateway create secret generic agentgateway-config \
  --from-file=config.yaml=/tmp/agentgateway-config.yaml --dry-run=client -o yaml | k3s kubectl apply -f -
rm /tmp/agentgateway-config.yaml

k3s kubectl apply -f platform/manifests/gateway.yaml
k3s kubectl -n gateway rollout status deploy/cliproxy --timeout=300s
k3s kubectl -n gateway rollout status deploy/agentgateway --timeout=300s
k3s kubectl -n gateway get pods
echo "gateway up; Codex device login still required (spike #3)"
