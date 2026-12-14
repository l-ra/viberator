#!/usr/bin/env bash
# Keycloak (#7): database + role, admin secret, deployment, realm viberator
# with groups and mandatory TOTP. Idempotent. Run as root from repo checkout.
# Admin password: /root/keycloak-admin-password (0600), never in git.
set -euo pipefail
cd "$(dirname "$0")/../.."

[ -f /root/keycloak-admin-password ] || { printf %s "$(openssl rand -hex 24)" > /root/keycloak-admin-password; chmod 600 /root/keycloak-admin-password; }
[ -f /root/keycloak-db-password ] || { printf %s "$(openssl rand -hex 24)" > /root/keycloak-db-password; chmod 600 /root/keycloak-db-password; }
DB_PASS="$(cat /root/keycloak-db-password)"

# Database and role (superuser via CNPG pod).
psql_super() { k3s kubectl -n data exec postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
if [ "$(psql_super -tc "SELECT 1 FROM pg_roles WHERE rolname='keycloak'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE ROLE keycloak LOGIN PASSWORD '${DB_PASS}'" >/dev/null
else
  psql_super -c "ALTER ROLE keycloak PASSWORD '${DB_PASS}'" >/dev/null
fi
if [ "$(psql_super -tc "SELECT 1 FROM pg_database WHERE datname='keycloak'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE DATABASE keycloak OWNER keycloak" >/dev/null
fi

k3s kubectl -n identity create secret generic keycloak-db \
  --from-literal=password="${DB_PASS}" --dry-run=client -o yaml | k3s kubectl apply -f -
k3s kubectl -n identity create secret generic keycloak-admin \
  --from-file=password=/root/keycloak-admin-password --dry-run=client -o yaml | k3s kubectl apply -f -

k3s kubectl apply -f platform/manifests/keycloak.yaml
k3s kubectl -n identity rollout status deploy/keycloak --timeout=600s

# Realm setup via kcadm inside the pod.
ADMIN_PASS="$(cat /root/keycloak-admin-password)"
kcadm() { k3s kubectl -n identity exec deploy/keycloak -- /opt/keycloak/bin/kcadm.sh "$@"; }
kcadm config credentials --server http://localhost:8080 --realm master \
  --user admin --password "${ADMIN_PASS}" >/dev/null
if ! kcadm get realms/viberator >/dev/null 2>&1; then
  kcadm create realms -s realm=viberator -s enabled=true \
    -s registrationAllowed=false -s resetPasswordAllowed=true \
    -s 'passwordPolicy=length(12) and digits(1) and upperCase(1) and lowerCase(1)' >/dev/null
fi
for g in ai-platform-admin ai-builder ai-user; do
  kcadm get groups -r viberator --fields name 2>/dev/null | grep -q "\"${g}\"" || \
    kcadm create groups -r viberator -s name="${g}" >/dev/null
done
# Mandatory TOTP: CONFIGURE_TOTP as default required action.
kcadm update authentication/required-actions/CONFIGURE_TOTP -r viberator \
  -s enabled=true -s defaultAction=true >/dev/null
curl -s https://auth.vib.xmob.cz/realms/viberator/.well-known/openid-configuration | head -c 200; echo
echo "keycloak realm viberator ready"
