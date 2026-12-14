#!/usr/bin/env bash
# Read-only registry pull identity (#12 remainder). Idempotent.
# Run as root from a repo checkout; run before 14/15 for a new app so the
# provisioning script can grant this user read access to the app repo.
#
# Creates a dedicated non-admin Forgejo user `registry-pull` with a token
# scoped to read:package only, grants it read collaborator access to every
# existing app repo (/root/apps/*, packages are linked to the private repo,
# so pull needs repo read; the token scope still blocks git/API reads and
# any package write), and installs the dockerconfigjson pull secret
# `forgejo-pull` in namespaces apps + preview, referenced from their
# default ServiceAccounts. Replaces the Forgejo admin credentials that
# used to sit in the pull secret.
# Secret values only in /root/registry-pull-{password,token} (0600).
set -euo pipefail
cd "$(dirname "$0")/../.."

[ -f /root/registry-pull-password ] || {
  printf %s "$(openssl rand -hex 24)" > /root/registry-pull-password
  chmod 600 /root/registry-pull-password
}

FG_PASS="$(cat /root/registry-pull-password)" \
FG_ADMIN_PASS="$(cat /root/forgejo-admin-password)" \
python3 - <<'PYEOF'
import base64, json, os, urllib.request, urllib.error, urllib.parse

def call(method, url, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    h = dict(headers or {})
    if body is not None:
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

FG = "https://git.vib.xmob.cz/api/v1"
basic = base64.b64encode(
    f"platform-admin:{os.environ['FG_ADMIN_PASS']}".encode()).decode()
AH = {"Authorization": f"Basic {basic}"}

code, _ = call("GET", f"{FG}/users/registry-pull", headers=AH)
if code == 404:
    code, _ = call("POST", f"{FG}/admin/users", {
        "username": "registry-pull",
        "email": "registry-pull@vib.xmob.cz",
        "password": os.environ["FG_PASS"],
        "must_change_password": False,
        "visibility": "private",
    }, AH)
print("forgejo user registry-pull", code)
# Belt and braces: the pull identity must never be a site admin.
code, user = call("PATCH", f"{FG}/admin/users/registry-pull",
                  {"admin": False}, AH)
print("registry-pull is_admin", user.get("is_admin"), code)
assert not user.get("is_admin")

token_file = "/root/registry-pull-token"
token = ""
if os.path.exists(token_file):
    token = open(token_file).read().strip()
    # Validate against the registry endpoint: a read:package token
    # rightly gets 403 from the API (/user needs read:user).
    basic_tok = base64.b64encode(f"registry-pull:{token}".encode()).decode()
    code, _ = call("GET", "https://git.vib.xmob.cz/v2/",
                   headers={"Authorization": f"Basic {basic_tok}"})
    if code != 200:
        token = ""
if not token:
    ubasic = base64.b64encode(
        f"registry-pull:{os.environ['FG_PASS']}".encode()).decode()
    UH = {"Authorization": f"Basic {ubasic}"}
    call("DELETE", f"{FG}/users/registry-pull/tokens/registry-pull",
         headers=UH)
    code, created = call("POST", f"{FG}/users/registry-pull/tokens", {
        "name": "registry-pull",
        "scopes": ["read:package"],
    }, UH)
    assert code in (200, 201), (code, created)
    token = created["sha1"]
    with open(token_file, "w") as f:
        f.write(token)
    os.chmod(token_file, 0o600)
    print("forgejo token created (read:package only)")
else:
    print("forgejo token exists and valid")

# Packages are linked to the private app repo; pull requires read access
# to that repo. Grant read collaborator on every provisioned app repo.
apps = sorted(os.listdir("/root/apps")) if os.path.isdir("/root/apps") else []
for app in apps:
    code, _ = call(
        "PUT",
        f"{FG}/repos/platform-admin/{app}/collaborators/registry-pull",
        {"permission": "read"}, AH)
    print(f"collaborator read on platform-admin/{app}", code)
PYEOF

# Pull secret in the namespaces that run app images + default SA reference.
TOKEN="$(cat /root/registry-pull-token)"
for ns in apps preview; do
  k3s kubectl -n "${ns}" create secret docker-registry forgejo-pull \
    --docker-server=git.vib.xmob.cz \
    --docker-username=registry-pull \
    --docker-password="${TOKEN}" \
    --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
  k3s kubectl -n "${ns}" patch serviceaccount default --type=merge \
    -p '{"imagePullSecrets":[{"name":"forgejo-pull"}]}' >/dev/null
  echo "pull secret forgejo-pull in ${ns} (registry-pull, read:package)"
done

# Verify the token can read a manifest of each provisioned app image.
for app in /root/apps/*/; do
  app="$(basename "${app}")"
  code="$(curl -s -o /dev/null -w '%{http_code}' \
    -u "registry-pull:${TOKEN}" \
    -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://git.vib.xmob.cz/v2/platform-admin/${app}/manifests/latest" || true)"
  echo "manifest pull check ${app}:latest -> ${code} (404 = no latest tag, auth ok)"
done
