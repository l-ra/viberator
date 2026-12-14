#!/usr/bin/env bash
# Provision one platform app (#12): DB role/db, S3 bucket + per-app S3
# identity (own key, own bucket only), Keycloak client + groups, Forgejo
# repo from template (+ registry-pull read collaborator, see
# 18-registry-pull.sh, run that first), OpenBao secret + ExternalSecret.
# Idempotent; re-running merges into the existing OpenBao bundle so extra
# keys added by later scripts (e.g. 17-provisioning.sh) survive.
# Usage: 14-provision-app.sh <name>
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="${1:?app name}"
HOST="${APP}.vib.xmob.cz"
mkdir -p "/root/apps/${APP}"
for f in db-password oidc-secret s3-access-key s3-secret-key; do
  [ -f "/root/apps/${APP}/${f}" ] || { printf %s "$(openssl rand -hex 24)" > "/root/apps/${APP}/${f}"; chmod 600 "/root/apps/${APP}/${f}"; }
done
DB_PASS="$(cat /root/apps/${APP}/db-password)"
OIDC_SECRET="$(cat /root/apps/${APP}/oidc-secret)"
psql_super() { k3s kubectl -n data exec postgres-1 -- psql -U postgres -v ON_ERROR_STOP=1 "$@"; }
ROLE="app_${APP//-/_}"
if [ "$(psql_super -tc "SELECT 1 FROM pg_roles WHERE rolname='${ROLE}'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE ROLE ${ROLE} LOGIN PASSWORD '${DB_PASS}'" >/dev/null
else psql_super -c "ALTER ROLE ${ROLE} PASSWORD '${DB_PASS}'" >/dev/null; fi
if [ "$(psql_super -tc "SELECT 1 FROM pg_database WHERE datname='${ROLE}'" | tr -d ' ')" != "1" ]; then
  psql_super -c "CREATE DATABASE ${ROLE} OWNER ${ROLE}" >/dev/null
fi
echo "db ${ROLE} ok"

# S3 bucket created with admin creds; the app itself only ever receives
# its own per-app identity below, never the admin key.
S3_ADMIN_KEY=$(k3s kubectl -n data get secret seaweedfs-s3-secret -o jsonpath='{.data.admin_access_key_id}' | base64 -d)
S3_ADMIN_SECRET=$(k3s kubectl -n data get secret seaweedfs-s3-secret -o jsonpath='{.data.admin_secret_access_key}' | base64 -d)
APP="$APP" S3_ADMIN_KEY="$S3_ADMIN_KEY" S3_ADMIN_SECRET="$S3_ADMIN_SECRET" python3 - <<'PYEOF'
import os, hashlib, hmac, datetime, urllib.request
app=os.environ["APP"]; key=os.environ["S3_ADMIN_KEY"]; sec=os.environ["S3_ADMIN_SECRET"]
host="seaweedfs-s3.data:8333"
# resolve via kubectl port-forward not available; use service IP from env file
import subprocess
ip=subprocess.check_output(["k3s","kubectl","-n","data","get","svc","seaweedfs-s3","-o","jsonpath={.spec.clusterIP}"]).decode()
now=datetime.datetime.now(datetime.timezone.utc)
amz=now.strftime("%Y%m%dT%H%M%SZ"); date=now.strftime("%Y%m%d")
payload=hashlib.sha256(b"").hexdigest()
headers={"host":f"{ip}:8333","x-amz-content-sha256":payload,"x-amz-date":amz}
canon=f"PUT\n/{app}\n\n" + "".join(f"{k}:{v}\n" for k,v in sorted(headers.items())) + "\nhost;x-amz-content-sha256;x-amz-date\n" + payload
scope=f"{date}/us-east-1/s3/aws4_request"
sts=f"AWS4-HMAC-SHA256\n{amz}\n{scope}\n{hashlib.sha256(canon.encode()).hexdigest()}"
def sign(k,m): return hmac.new(k,m.encode(),hashlib.sha256).digest()
k=sign(sign(sign(sign(("AWS4"+sec).encode(),date),"us-east-1"),"s3"),"aws4_request")
sig=hmac.new(k,sts.encode(),hashlib.sha256).hexdigest()
req=urllib.request.Request(f"http://{ip}:8333/{app}",method="PUT",headers={**headers,
 "Authorization":f"AWS4-HMAC-SHA256 Credential={key}/{scope}, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature={sig}"})
try:
    print("bucket", urllib.request.urlopen(req).status)
except urllib.error.HTTPError as e:
    print("bucket", e.code, e.read()[:200])
PYEOF

# Per-app S3 identity: SeaweedFS dynamic config via weed shell
# s3.configure (stored in the filer, merged by the S3 gateway with the
# static admin/read config from the chart secret; verified on 4.57).
# User app-<name>, actions Read/Write/List/Tagging on its own bucket
# only. Key material in /root/apps/<name>/s3-{access,secret}-key (0600).
# Re-applying with a key ADDS a credential, so: keep the identity when it
# already holds exactly the stored key, otherwise delete + recreate.
S3_ACCESS_KEY="$(cat /root/apps/${APP}/s3-access-key)"
S3_SECRET_KEY="$(cat /root/apps/${APP}/s3-secret-key)"
APP="$APP" S3_ACCESS_KEY="$S3_ACCESS_KEY" S3_SECRET_KEY="$S3_SECRET_KEY" python3 - <<'PYEOF'
import json, os, subprocess

app = os.environ["APP"]
user = f"app-{app}"
access_key = os.environ["S3_ACCESS_KEY"]
secret_key = os.environ["S3_SECRET_KEY"]
actions = "Read,Write,List,Tagging"

def shell(cmd):
    out = subprocess.check_output(
        ["k3s", "kubectl", "-n", "data", "exec", "-i", "deploy/seaweedfs-s3",
         "--", "weed", "shell",
         "-master=seaweedfs-master.data:9333",
         "-filer=seaweedfs-filer-client.data:8888"],
        input=cmd.encode()).decode()
    return json.loads(out[out.index("{"):])

def identities():
    return {i["name"]: i for i in shell("s3.configure")["identities"]}

existing = identities().get(user)
keys = [c["accessKey"] for c in existing.get("credentials", [])] if existing else []
if existing and keys == [access_key]:
    shell(f"s3.configure -user={user} -actions={actions} -buckets={app} -apply")
    print(f"s3 identity {user} ok (existing key, scope refreshed)")
else:
    if existing:
        shell(f"s3.configure -user={user} -delete -apply")
    shell(f"s3.configure -user={user} -access_key={access_key} "
          f"-secret_key={secret_key} -actions={actions} -buckets={app} -apply")
    print(f"s3 identity {user} created (bucket {app} only)")

final = identities()[user]
want = {f"{a}:{app}" for a in actions.split(",")}
assert set(final["actions"]) == want, final["actions"]
assert [c["accessKey"] for c in final["credentials"]] == [access_key]
print(f"s3 identity {user} actions {sorted(final['actions'])}")
PYEOF

# Keycloak client + groups
KC=https://auth.vib.xmob.cz
TOKEN=$(curl -s -X POST "$KC/realms/master/protocol/openid-connect/token" -d grant_type=password \
  -d client_id=admin-cli -d username=admin -d "password=$(cat /root/keycloak-admin-password)" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')
api() { curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' "$@"; }
for g in "app-${APP}-user" "app-${APP}-admin"; do
  api -X POST "$KC/admin/realms/viberator/groups" -d "{\"name\":\"$g\"}" -o /dev/null -w "group $g %{http_code}\n"
done
CID=$(api "$KC/admin/realms/viberator/clients?clientId=${APP}" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')
BODY=$(APP="$APP" HOST="$HOST" OIDC_SECRET="$OIDC_SECRET" python3 - <<'PYEOF'
import json,os
print(json.dumps({"clientId":os.environ["APP"],"enabled":True,"protocol":"openid-connect",
 "publicClient":False,"standardFlowEnabled":True,"directAccessGrantsEnabled":False,
 "secret":os.environ["OIDC_SECRET"],
 "redirectUris":[f"https://{os.environ['HOST']}/auth/callback"],
 "webOrigins":[f"https://{os.environ['HOST']}"],
 "protocolMappers":[{"name":"groups","protocol":"openid-connect",
  "protocolMapper":"oidc-group-membership-mapper",
  "config":{"full.path":"false","id.token.claim":"true","access.token.claim":"true",
            "userinfo.token.claim":"true","claim.name":"groups"}}]}))
PYEOF
)
if [ -z "$CID" ]; then api -X POST "$KC/admin/realms/viberator/clients" -d "$BODY" -o /dev/null -w 'client %{http_code}\n'
else api -X PUT "$KC/admin/realms/viberator/clients/$CID" -d "$BODY" -o /dev/null -w 'client %{http_code}\n'; fi

# Forgejo repo (empty; template pushed by caller/builder)
FG=https://git.vib.xmob.cz/api/v1
AUTH="platform-admin:$(cat /root/forgejo-admin-password)"
curl -s -u "$AUTH" -X POST "$FG/user/repos" -H 'Content-Type: application/json' \
  -d "{\"name\":\"${APP}\",\"private\":true,\"default_branch\":\"main\"}" -o /dev/null -w 'forgejo repo %{http_code}\n'
# Read-only registry pull identity (18-registry-pull.sh): packages are
# linked to this private repo, so pulling needs repo read. The pull
# token itself is scoped read:package only.
code=$(curl -s -u "$AUTH" -X PUT "$FG/repos/platform-admin/${APP}/collaborators/registry-pull" \
  -H 'Content-Type: application/json' -d '{"permission":"read"}' -o /dev/null -w '%{http_code}')
echo "registry-pull collaborator read ${code}"
[ "$code" = "204" ] || echo "WARNING: run 18-registry-pull.sh first, image pull will fail"

# OpenBao secret + ExternalSecret. Merge with the existing bundle so
# keys added by later scripts (17-provisioning.sh) are not wiped.
BAO_TOKEN=$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')
EXISTING="$(k3s kubectl -n data exec openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv get -format=json "kv/apps/${APP}" 2>/dev/null \
  | python3 -c 'import sys,json;print(json.dumps(json.load(sys.stdin)["data"]["data"]))' 2>/dev/null || echo '{}')"
MERGED="$(EXISTING="$EXISTING" ROLE="$ROLE" DB_PASS="$DB_PASS" APP="$APP" \
  S3_ACCESS_KEY="$S3_ACCESS_KEY" S3_SECRET_KEY="$S3_SECRET_KEY" \
  OIDC_SECRET="$OIDC_SECRET" GATEWAY_KEY="$(cat /root/gateway-builder-key)" python3 - <<'PYEOF'
import json, os, shlex
d = json.loads(os.environ["EXISTING"])
app = os.environ["APP"]
d.update({
    "DATABASE_URL": f"postgresql://{os.environ['ROLE']}:{os.environ['DB_PASS']}@postgres-rw.data:5432/{os.environ['ROLE']}",
    "S3_ENDPOINT": "http://seaweedfs-s3.data:8333",
    "S3_BUCKET": app,
    "S3_ACCESS_KEY": os.environ["S3_ACCESS_KEY"],
    "S3_SECRET_KEY": os.environ["S3_SECRET_KEY"],
    "OIDC_ISSUER": "https://auth.vib.xmob.cz/realms/viberator",
    "OIDC_CLIENT_ID": app,
    "OIDC_CLIENT_SECRET": os.environ["OIDC_SECRET"],
    "GATEWAY_KEY": os.environ["GATEWAY_KEY"],
})
print(" ".join(f"{k}={shlex.quote(str(v))}" for k, v in d.items()))
PYEOF
)"
# shellcheck disable=SC2086
k3s kubectl -n data exec -i openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" BAO_ADDR=http://127.0.0.1:8200 \
  bao kv put "kv/apps/${APP}" ${MERGED} >/dev/null
echo "openbao kv/apps/${APP} ok (merged, per-app S3 key)"
cat <<EOF | k3s kubectl apply -f -
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: ${APP}-secrets, namespace: apps}
spec:
  refreshInterval: 1h
  secretStoreRef: {name: openbao, kind: ClusterSecretStore}
  target: {name: ${APP}-secrets, creationPolicy: Owner}
  dataFrom:
    - extract: {key: apps/${APP}}
EOF
k3s kubectl -n apps annotate externalsecret "${APP}-secrets" \
  "force-sync=$(date +%s)" --overwrite >/dev/null
echo "provisioned ${APP} -> https://${HOST}"
