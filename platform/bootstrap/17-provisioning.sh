#!/usr/bin/env bash
# Provisioning service accounts for access-approval (#14). Idempotent.
# Run as root from repo checkout, after 12-gateway.sh (key-admin token)
# and 14-provision-app.sh access-approval (OpenBao kv/apps/access-approval).
#
# Creates least-privilege credentials and merges them into the app secret
# bundle in OpenBao (External Secrets syncs it into namespace apps):
#   - Keycloak confidential client access-provisioner, service account with
#     realm-management roles manage-users/view-users/query-users/
#     query-groups only (no realm/client management).
#   - Forgejo service user access-provisioner with a scoped token
#     (write:admin + write:organization + read:organization + read:user).
#     Forgejo has no narrower scope for creating users / team membership;
#     write:admin on an admin account is the minimum that can pre-create
#     OIDC-linked users. The token lives only in OpenBao + /root file.
#   - Forgejo org ai-platform with teams builders (write) / users (read).
#   - Gateway key-admin bearer token (created by 12-gateway.sh).
# Secret values only in /root/access-provisioner-* (0600) and OpenBao.
set -euo pipefail
cd "$(dirname "$0")/../.."

for f in access-provisioner-kc-secret access-provisioner-forgejo-password; do
  [ -f "/root/${f}" ] || { printf %s "$(openssl rand -hex 24)" > "/root/${f}"; chmod 600 "/root/${f}"; }
done
[ -f /root/gateway-key-admin-token ] || { echo "run 12-gateway.sh first (key-admin token missing)"; exit 1; }

KC_SECRET="$(cat /root/access-provisioner-kc-secret)" \
FG_PASS="$(cat /root/access-provisioner-forgejo-password)" \
KC_ADMIN_PASS="$(cat /root/keycloak-admin-password)" \
FG_ADMIN_PASS="$(cat /root/forgejo-admin-password)" \
python3 - <<'PYEOF'
import base64, json, os, urllib.request, urllib.error

def call(method, url, body=None, headers=None, form=None):
    data = None
    h = dict(headers or {})
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
        h["content-type"] = "application/x-www-form-urlencoded"
    elif body is not None:
        data = json.dumps(body).encode()
        h["content-type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=h, method=method)
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return r.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw) if raw else None
        except Exception:
            return e.code, raw.decode(errors="replace")[:300]

import urllib.parse

# --- Keycloak client access-provisioner ---
KC = "https://auth.vib.xmob.cz"
_, tok = call("POST", f"{KC}/realms/master/protocol/openid-connect/token", form={
    "grant_type": "password", "client_id": "admin-cli", "username": "admin",
    "password": os.environ["KC_ADMIN_PASS"]})
H = {"Authorization": f"Bearer {tok['access_token']}"}
_, clients = call("GET", f"{KC}/admin/realms/viberator/clients?clientId=access-provisioner", headers=H)
body = {
    "clientId": "access-provisioner", "enabled": True,
    "protocol": "openid-connect", "publicClient": False,
    "secret": os.environ["KC_SECRET"],
    "standardFlowEnabled": False, "directAccessGrantsEnabled": False,
    "serviceAccountsEnabled": True,
    "description": "access-approval provisioning (#14): user/group management only",
}
if clients:
    cid = clients[0]["id"]
    code, _ = call("PUT", f"{KC}/admin/realms/viberator/clients/{cid}", body, H)
else:
    code, _ = call("POST", f"{KC}/admin/realms/viberator/clients", body, H)
    _, clients = call("GET", f"{KC}/admin/realms/viberator/clients?clientId=access-provisioner", headers=H)
    cid = clients[0]["id"]
print("keycloak client access-provisioner", code)

_, sa = call("GET", f"{KC}/admin/realms/viberator/clients/{cid}/service-account-user", headers=H)
_, rm = call("GET", f"{KC}/admin/realms/viberator/clients?clientId=realm-management", headers=H)
rm_id = rm[0]["id"]
want = ["manage-users", "view-users", "query-users", "query-groups"]
_, roles = call("GET", f"{KC}/admin/realms/viberator/clients/{rm_id}/roles", headers=H)
reps = [r for r in roles if r["name"] in want]
code, _ = call("POST",
    f"{KC}/admin/realms/viberator/users/{sa['id']}/role-mappings/clients/{rm_id}",
    reps, H)
print("realm-management roles", sorted(r["name"] for r in reps), code)

# Keycloak 26.8.2 Admin API audience check: tokens must carry the built-in
# kc-admin-api client scope, which is only pre-assigned to admin-cli and
# security-admin-console. Without it every admin call returns 401.
_, scopes = call("GET", f"{KC}/admin/realms/viberator/client-scopes", headers=H)
admin_scope = [s for s in scopes if s["name"] == "kc-admin-api"]
assert admin_scope, "kc-admin-api client scope missing"
code, _ = call("PUT",
    f"{KC}/admin/realms/viberator/clients/{cid}/default-client-scopes/{admin_scope[0]['id']}",
    headers=H)
print("kc-admin-api default scope", code)

# The realm default required action CONFIGURE_TOTP lands on the service
# account user too and makes admin API calls return 401; clear it.
_, sa_rep = call("GET", f"{KC}/admin/realms/viberator/users/{sa['id']}", headers=H)
if sa_rep.get("requiredActions"):
    sa_rep["requiredActions"] = []
    code, _ = call("PUT", f"{KC}/admin/realms/viberator/users/{sa['id']}", sa_rep, H)
    print("service account requiredActions cleared", code)

# Verify the service account can actually read users (least privilege check).
_, stok = call("POST", f"{KC}/realms/viberator/protocol/openid-connect/token", form={
    "grant_type": "client_credentials", "client_id": "access-provisioner",
    "client_secret": os.environ["KC_SECRET"]})
code, _ = call("GET", f"{KC}/admin/realms/viberator/users?max=1",
               headers={"Authorization": f"Bearer {stok['access_token']}"})
print("service account list users", code)
assert code == 200

# --- Forgejo service user + scoped token + org/teams ---
FG = "https://git.vib.xmob.cz/api/v1"
basic = base64.b64encode(
    f"platform-admin:{os.environ['FG_ADMIN_PASS']}".encode()).decode()
AH = {"Authorization": f"Basic {basic}"}
code, _ = call("GET", f"{FG}/users/access-provisioner", headers=AH)
if code == 404:
    code, _ = call("POST", f"{FG}/admin/users", {
        "username": "access-provisioner",
        "email": "access-provisioner@vib.xmob.cz",
        "password": os.environ["FG_PASS"],
        "admin": True, "must_change_password": False,
        "visibility": "private",
    }, AH)
print("forgejo user access-provisioner", code)
# admin:true is ignored on create; promote via PATCH (idempotent).
code, promoted = call("PATCH", f"{FG}/admin/users/access-provisioner",
                      {"admin": True}, AH)
print("forgejo access-provisioner is_admin", promoted.get("is_admin"), code)
assert promoted.get("is_admin")

token_file = "/root/access-provisioner-forgejo-token"
token = None
if os.path.exists(token_file):
    token = open(token_file).read().strip()
    code, me = call("GET", f"{FG}/user",
                    headers={"Authorization": f"token {token}"})
    if code != 200 or me.get("login") != "access-provisioner":
        token = None
if not token:
    ubasic = base64.b64encode(
        f"access-provisioner:{os.environ['FG_PASS']}".encode()).decode()
    UH = {"Authorization": f"Basic {ubasic}"}
    call("DELETE", f"{FG}/users/access-provisioner/tokens/access-approval-provisioning",
         headers=UH)
    code, created = call("POST", f"{FG}/users/access-provisioner/tokens", {
        "name": "access-approval-provisioning",
        "scopes": ["write:admin", "write:organization",
                   "read:organization", "read:user"],
    }, UH)
    assert code in (200, 201), (code, created)
    token = created["sha1"]
    with open(token_file, "w") as f:
        f.write(token)
    os.chmod(token_file, 0o600)
    print("forgejo token created (scoped)")
else:
    print("forgejo token exists and valid")

code, _ = call("GET", f"{FG}/orgs/ai-platform", headers=AH)
if code == 404:
    code, _ = call("POST", f"{FG}/orgs", {
        "username": "ai-platform", "visibility": "private",
        "description": "AI platform users (provisioned by access-approval)",
    }, AH)
print("forgejo org ai-platform", code)
_, teams = call("GET", f"{FG}/orgs/ai-platform/teams", headers=AH)
have = {t["name"] for t in teams}
for name, perm, units in [
    ("builders", "write",
     ["repo.code", "repo.issues", "repo.pulls", "repo.releases",
      "repo.wiki", "repo.projects", "repo.packages", "repo.actions"]),
    ("users", "read", ["repo.code", "repo.issues", "repo.pulls"]),
]:
    if name not in have:
        code, _ = call("POST", f"{FG}/orgs/ai-platform/teams", {
            "name": name, "permission": perm, "units": units,
            "includes_all_repositories": True,
        }, AH)
        print(f"forgejo team {name}", code)
PYEOF

# Forgejo OAuth source id (for pre-creating OIDC-linked users).
SOURCE_ID="$(k3s kubectl -n forgejo exec deploy/forgejo -- forgejo admin auth list 2>/dev/null \
  | awk -F'\t' '$2 ~ /keycloak/ {print $1}')"
[ -n "${SOURCE_ID}" ] || { echo "keycloak auth source not found in Forgejo"; exit 1; }
echo "forgejo keycloak auth source id ${SOURCE_ID}"

# Merge provisioning credentials into the app bundle in OpenBao.
BAO_TOKEN="$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')"
EXISTING="$(k3s kubectl -n data exec openbao-0 -- env BAO_TOKEN="${BAO_TOKEN}" \
  bao kv get -format=json kv/apps/access-approval \
  | python3 -c 'import sys,json;print(json.dumps(json.load(sys.stdin)["data"]["data"]))')"
MERGED="$(EXISTING="${EXISTING}" \
  KC_SECRET="$(cat /root/access-provisioner-kc-secret)" \
  FG_TOKEN="$(cat /root/access-provisioner-forgejo-token)" \
  GW_TOKEN="$(cat /root/gateway-key-admin-token)" \
  SOURCE_ID="${SOURCE_ID}" python3 - <<'PYEOF'
import json, os, shlex
d = json.loads(os.environ["EXISTING"])
d.update({
    "KC_PROVISIONER_CLIENT_ID": "access-provisioner",
    "KC_PROVISIONER_CLIENT_SECRET": os.environ["KC_SECRET"],
    "FORGEJO_PROVISIONER_TOKEN": os.environ["FG_TOKEN"],
    "FORGEJO_OAUTH_SOURCE_ID": os.environ["SOURCE_ID"],
    "GATEWAY_ADMIN_TOKEN": os.environ["GW_TOKEN"],
})
print(" ".join(f"{k}={shlex.quote(str(v))}" for k, v in d.items()))
PYEOF
)"
# shellcheck disable=SC2086
k3s kubectl -n data exec openbao-0 -- env BAO_TOKEN="${BAO_TOKEN}" \
  bao kv put kv/apps/access-approval ${MERGED} >/dev/null
echo "openbao kv/apps/access-approval merged (provisioning keys added)"

k3s kubectl apply -f platform/manifests/network-policies.yaml
k3s kubectl apply -f platform/manifests/access-approval-netpol.yaml
k3s kubectl -n apps annotate externalsecret access-approval-secrets \
  "force-sync=$(date +%s)" --overwrite >/dev/null
echo "network policies applied, ExternalSecret sync forced"
