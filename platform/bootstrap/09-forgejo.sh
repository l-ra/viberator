#!/usr/bin/env bash
# Forgejo (#8): database, secrets, deployment, Keycloak OIDC client + auth
# source, admin user. Idempotent. Run as root from repo checkout.
# Passwords/secrets only in /root/forgejo-* files (0600).
set -euo pipefail
cd "$(dirname "$0")/../.."

for f in forgejo-db-password forgejo-admin-password forgejo-oidc-secret; do
  [ -f "/root/${f}" ] || { printf %s "$(openssl rand -hex 24)" > "/root/${f}"; chmod 600 "/root/${f}"; }
done
DB_PASS="$(cat /root/forgejo-db-password)"
psql_super() { k3s kubectl -n data exec postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
if [ "$(psql_super -tc "SELECT 1 FROM pg_roles WHERE rolname='forgejo'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE ROLE forgejo LOGIN PASSWORD '${DB_PASS}'" >/dev/null
else
  psql_super -c "ALTER ROLE forgejo PASSWORD '${DB_PASS}'" >/dev/null
fi
if [ "$(psql_super -tc "SELECT 1 FROM pg_database WHERE datname='forgejo'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE DATABASE forgejo OWNER forgejo" >/dev/null
fi

k3s kubectl -n forgejo create secret generic forgejo-db \
  --from-literal=password="${DB_PASS}" --dry-run=client -o yaml | k3s kubectl apply -f -
if ! k3s kubectl -n forgejo get secret forgejo-secrets >/dev/null 2>&1; then
  k3s kubectl -n forgejo create secret generic forgejo-secrets \
    --from-literal=secret-key="$(openssl rand -hex 32)" \
    --from-literal=internal-token="$(openssl rand -hex 32)"
fi

k3s kubectl apply -f platform/manifests/forgejo.yaml
k3s kubectl -n forgejo rollout status deploy/forgejo --timeout=600s

# Keycloak OIDC client for Forgejo.
ADMIN_PASS="$(cat /root/keycloak-admin-password)"
OIDC_SECRET="$(cat /root/forgejo-oidc-secret)"
kcadm() { k3s kubectl -n identity exec deploy/keycloak -- /opt/keycloak/bin/kcadm.sh "$@"; }
kcadm config credentials --server http://localhost:8080 --realm master \
  --user admin --password "${ADMIN_PASS}" >/dev/null
if ! kcadm get clients -r viberator -q clientId=forgejo --fields id 2>/dev/null | grep -q '"id"'; then
  kcadm create clients -r viberator -s clientId=forgejo -s enabled=true \
    -s protocol=openid-connect -s publicClient=false -s secret="${OIDC_SECRET}" \
    -s 'redirectUris=["https://git.vib.xmob.cz/user/oauth2/keycloak/callback"]' \
    -s 'webOrigins=["https://git.vib.xmob.cz"]' \
    -s standardFlowEnabled=true -s directAccessGrantsEnabled=false >/dev/null
fi

# Forgejo admin user + OAuth source (CLI inside pod, run as git user 1000).
fj() { k3s kubectl -n forgejo exec deploy/forgejo -- forgejo "$@"; }
fj admin user create --username platform-admin --password "$(cat /root/forgejo-admin-password)" \
  --email platform-admin@vib.xmob.cz --admin 2>/dev/null || true
if ! fj admin auth list 2>/dev/null | grep -qi keycloak; then
  fj admin auth add-oauth --name keycloak --provider openidConnect \
    --key forgejo --secret "${OIDC_SECRET}" \
    --auto-discover-url https://auth.vib.xmob.cz/realms/viberator/.well-known/openid-configuration \
    --scopes "openid profile email groups"
fi
curl -s https://git.vib.xmob.cz/api/healthz; echo
curl -s https://git.vib.xmob.cz/api/v1/version; echo
