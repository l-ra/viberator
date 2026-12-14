#!/usr/bin/env bash
# CI image build + Trivy + cosign release signing (#8, phase 6 step 4).
# Idempotent. Run as root from a repo checkout on the pilot host.
# Usage: 20-ci-build-sign.sh [app-name]
#
# What it sets up:
# - seccomp profile platform/seccomp/ci-runner.json on the node
#   (/var/lib/kubelet/seccomp/), required for rootless buildah inside the
#   gVisor sandbox under restricted Pod Security.
# - runner image platform/runner/Dockerfile (forgejo-runner + buildah
#   1.42.2 + trivy 0.77.0 + cosign v3.1.6 + node for JS actions), built
#   on the host docker as bootstrap and pushed to the Forgejo registry;
#   the sandbox deployment pins it by digest. App images are built in CI,
#   never on the host.
# - egress allowlist (data.forgejo.org for actions/checkout etc.).
# - machine user ci-release (token write:repository + write/read:package)
#   in org team ai-platform/ci-release (write code/pulls/packages, only
#   the app repos it releases; Forgejo package push requires org team
#   package write - a collaborator on a user-owned repo cannot push)
#   and the private
#   platform-admin/release-signing repo holding the cosign key as Actions
#   secrets. App repos hold no secrets: same-repo PRs can read repo
#   secrets, so the signing key must not live there.
# - per app (org ai-platform): ci-release + registry-pull team access,
#   protected main (direct push
#   only platform-admin, required status check "ci / build
#   (pull_request)"), entry in release-signing apps.txt.
# Secret values only in /root/ci-release-{password,token} (0600) and in
# Forgejo Actions secrets of release-signing.
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="${1:-}"

RUNNER_TAG="12.13.3-ci.4"
RUNNER_DIGEST="sha256:bcc55b20dcb3608fa3f275271578c879ac6b308127e14ab44ea2f414cf76e0d7"
RUNNER_IMAGE="git.vib.xmob.cz/platform-admin/forgejo-runner"

# --- seccomp profile on the node ---
mkdir -p /var/lib/kubelet/seccomp
install -m 0644 platform/seccomp/ci-runner.json \
  /var/lib/kubelet/seccomp/ci-runner.json
echo "seccomp profile installed"

# --- egress allowlist ---
before="$(k3s kubectl -n egress get cm squid-config \
  -o jsonpath='{.data.squid\.conf}' 2>/dev/null || true)"
k3s kubectl apply -f platform/manifests/egress-proxy.yaml >/dev/null
if ! printf '%s' "$before" | grep -q 'data.forgejo.org'; then
  k3s kubectl -n egress rollout restart deploy/egress-proxy >/dev/null
  k3s kubectl -n egress rollout status deploy/egress-proxy --timeout=180s
  echo "egress proxy restarted with data.forgejo.org allowlisted"
fi

for f in ci-release-password; do
  [ -f "/root/${f}" ] || { printf %s "$(openssl rand -hex 24)" > "/root/${f}"; chmod 600 "/root/${f}"; }
done
[ -f /root/cosign.key ] && [ -f /root/cosign-password ] || {
  echo "cosign key missing, run 10-runner-cosign.sh first"; exit 1; }
[ -f /root/registry-pull-token ] || {
  echo "registry-pull token missing, run 18-registry-pull.sh first"; exit 1; }
if [ -n "$APP" ] && ! grep -qx "ai-platform/${APP}" \
     platform/release-signing/apps.txt; then
  echo "ai-platform/${APP}" >> platform/release-signing/apps.txt
  echo "added ai-platform/${APP} to release-signing/apps.txt (commit it)"
fi

FG_ADMIN_PASS="$(cat /root/forgejo-admin-password)" \
CI_RELEASE_PASS="$(cat /root/ci-release-password)" \
APP="$APP" RUNNER_TAG="$RUNNER_TAG" python3 - <<'PYEOF'
import base64, json, os, urllib.request, urllib.error

FG = "https://git.vib.xmob.cz/api/v1"
admin = base64.b64encode(
    f"platform-admin:{os.environ['FG_ADMIN_PASS']}".encode()).decode()
AH = {"Authorization": f"Basic {admin}", "Content-Type": "application/json"}

def call(method, path, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(FG + path, data=data,
                                 headers=headers or AH, method=method)
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return r.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, raw.decode(errors="replace")[:300]

def ensure_repo(name, description):
    code, _ = call("GET", f"/repos/platform-admin/{name}")
    if code == 404:
        code, _ = call("POST", "/user/repos", {
            "name": name, "private": True, "default_branch": "main",
            "description": description})
    print(f"repo platform-admin/{name}", code)

def protect(owner_repo, contexts):
    body = {
        "enable_push": True,
        "push_whitelist_usernames": ["platform-admin"],
        "enable_status_check": bool(contexts),
        "status_check_contexts": contexts,
        # 0 in the pilot: the only human approver is platform-admin, who
        # cannot approve their own PRs. The digest PR (author ci-release)
        # merged by the admin is the approval gate. Raise to 1 when the
        # builder agent gets its own Forgejo identity.
        "required_approvals": 0,
        "dismiss_stale_approvals": True,
        "block_on_rejected_reviews": True,
    }
    code, _ = call("PATCH", f"/repos/{owner_repo}/branch_protections/main", body)
    if code == 404:
        body["branch_name"] = "main"
        code, _ = call("POST", f"/repos/{owner_repo}/branch_protections", body)
    print(f"branch protection {owner_repo}/main", code)

# --- ci-release machine user + scoped token ---
code, _ = call("GET", "/users/ci-release")
if code == 404:
    code, _ = call("POST", "/admin/users", {
        "username": "ci-release", "email": "ci-release@vib.xmob.cz",
        "password": os.environ["CI_RELEASE_PASS"],
        "must_change_password": False, "visibility": "private"})
print("forgejo user ci-release", code)
code, user = call("PATCH", "/admin/users/ci-release", {"admin": False})
assert not user.get("is_admin")
token_file = "/root/ci-release-token"
token = open(token_file).read().strip() if os.path.exists(token_file) else ""
if token:
    basic = base64.b64encode(f"ci-release:{token}".encode()).decode()
    code, _ = call("GET", "/user",
                   headers={"Authorization": f"Basic {basic}"})
    if code != 200:
        token = ""
if not token:
    ubasic = base64.b64encode(
        f"ci-release:{os.environ['CI_RELEASE_PASS']}".encode()).decode()
    UH = {"Authorization": f"Basic {ubasic}",
          "Content-Type": "application/json"}
    call("DELETE", "/users/ci-release/tokens/ci-release", headers=UH)
    code, created = call("POST", "/users/ci-release/tokens", {
        "name": "ci-release",
        "scopes": ["write:repository", "write:package",
                   "read:package", "read:user"],
    }, UH)
    assert code in (200, 201), (code, created)
    token = created["sha1"]
    with open(token_file, "w") as f:
        f.write(token)
    os.chmod(token_file, 0o600)
    print("ci-release token created (write:repository, write/read:package)")
else:
    print("ci-release token exists and valid")

# --- runner image repo (package linkage) + pull collaborator ---
ensure_repo("forgejo-runner",
            "CI runner image package (platform/runner/Dockerfile)")
code, _ = call("PUT",
    "/repos/platform-admin/forgejo-runner/collaborators/registry-pull",
    {"permission": "read"})
print("registry-pull read on forgejo-runner", code)

# --- release-signing repo: contents, secrets, protection ---
ensure_repo("release-signing",
            "Cosign release signing for platform apps (#8). Admins only.")
files = {
    "sign.sh": "platform/release-signing/sign.sh",
    "apps.txt": "platform/release-signing/apps.txt",
    "cosign.pub": "platform/release-signing/cosign.pub",
    "signing-config.json": "platform/release-signing/signing-config.json",
    ".forgejo/workflows/sign.yaml":
        "platform/release-signing/.forgejo/workflows/sign.yaml",
}
for dest, src in files.items():
    content = open(src, "rb").read()
    b64 = base64.b64encode(content).decode()
    code, existing = call(
        "GET", f"/repos/platform-admin/release-signing/contents/{dest}?ref=main")
    if code == 200 and isinstance(existing, dict) and "content" in existing:
        current = base64.b64decode(existing["content"])
        if current == content:
            print(f"release-signing {dest} up to date")
            continue
        code, _ = call(
            "PUT", f"/repos/platform-admin/release-signing/contents/{dest}",
            {"message": f"sync {dest} from platform repo", "content": b64,
             "sha": existing["sha"], "branch": "main"})
    else:
        code, _ = call(
            "POST", f"/repos/platform-admin/release-signing/contents/{dest}",
            {"message": f"add {dest} from platform repo", "content": b64,
             "branch": "main"})
    print(f"release-signing {dest}", code)
secrets = {
    "COSIGN_KEY": open("/root/cosign.key").read(),
    "COSIGN_PASSWORD": open("/root/cosign-password").read().strip(),
    "RELEASE_TOKEN": token,
}
for name, value in secrets.items():
    code, _ = call(
        "PUT", f"/repos/platform-admin/release-signing/actions/secrets/{name}",
        {"data": value})
    print(f"release-signing secret {name}", code)
protect("platform-admin/release-signing", [])

# --- per-app: org teams + protected main ---
# App repos live in org ai-platform. ci-release pushes packages and
# opens digest PRs via team ci-release; registry-pull pulls images via
# team registry-pull. Teams cover only the repos added here.
def ensure_team(name, permission, units, member):
    code, teams = call("GET", "/orgs/ai-platform/teams")
    team = next((t for t in teams if t["name"] == name), None)
    if team is None:
        code, team = call("POST", "/orgs/ai-platform/teams", {
            "name": name, "permission": permission, "units": units,
            "includes_all_repositories": False})
        print(f"team ai-platform/{name}", code)
    code, _ = call("PATCH", f"/teams/{team['id']}", {
        "name": name, "permission": permission, "units": units,
        "includes_all_repositories": False})
    print(f"team ai-platform/{name} units", code)
    code, _ = call("PUT", f"/teams/{team['id']}/members/{member}")
    print(f"team {name} member {member}", code)
    return team["id"]

ci_team = ensure_team("ci-release", "write",
                      ["repo.code", "repo.pulls", "repo.packages", "repo.actions"],
                      "ci-release")
pull_team = ensure_team("registry-pull", "read",
                        ["repo.code", "repo.packages"], "registry-pull")
apps = [os.environ["APP"]] if os.environ.get("APP") else sorted(
    os.listdir("/root/apps")) if os.path.isdir("/root/apps") else []
for app in apps:
    for team_id, label in ((ci_team, "ci-release"),
                           (pull_team, "registry-pull")):
        code, _ = call("PUT", f"/teams/{team_id}/repos/ai-platform/{app}")
        print(f"team {label} access ai-platform/{app}", code)
    # Direct collaborators are superseded by teams (least privilege).
    for user in ("ci-release", "registry-pull"):
        code, _ = call(
            "DELETE", f"/repos/ai-platform/{app}/collaborators/{user}")
        if code == 204:
            print(f"removed direct collaborator {user} on {app}")
    protect(f"ai-platform/{app}", ["ci / build (pull_request)"])

# --- drop stale non-ephemeral runner registrations ---
code, runners = call("GET", "/admin/actions/runners")
for r in runners or []:
    if r["name"] == "pilot-sandbox" and (
            not r.get("ephemeral") or r["status"] == "offline"):
        code, _ = call("DELETE", f"/admin/actions/runners/{r['id']}")
        print(f"deleted stale runner registration {r['id']}", code)
PYEOF

# --- runner image: build+push only if registry digest differs ---
current_digest="$(curl -s -u "registry-pull:$(cat /root/registry-pull-token)" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
  -o /dev/null -w '%header{docker-content-digest}' \
  "https://git.vib.xmob.cz/v2/platform-admin/forgejo-runner/manifests/${RUNNER_TAG}" || true)"
if [ "$current_digest" = "$RUNNER_DIGEST" ]; then
  echo "runner image ${RUNNER_TAG} already at ${RUNNER_DIGEST}"
else
  echo "building runner image ${RUNNER_TAG} (registry has '${current_digest}')"
  docker build -t "${RUNNER_IMAGE}:${RUNNER_TAG}" \
    -f platform/runner/Dockerfile platform/runner
  printf %s "$(cat /root/forgejo-admin-password)" | \
    docker login git.vib.xmob.cz -u platform-admin --password-stdin >/dev/null
  docker push "${RUNNER_IMAGE}:${RUNNER_TAG}"
  echo "WARNING: pushed digest may differ from RUNNER_DIGEST in this script"
  echo "and platform/manifests/forgejo-runner.yaml; update both and commit."
  docker inspect --format '{{index .RepoDigests 0}}' \
    "${RUNNER_IMAGE}:${RUNNER_TAG}"
fi

# --- sandbox pull secret + runner deployment ---
k3s kubectl -n sandbox create secret docker-registry forgejo-pull \
  --docker-server=git.vib.xmob.cz \
  --docker-username=registry-pull \
  --docker-password="$(cat /root/registry-pull-token)" \
  --dry-run=client -o yaml | k3s kubectl apply -f - >/dev/null
k3s kubectl apply -f platform/manifests/forgejo-runner.yaml >/dev/null
k3s kubectl -n sandbox rollout status deploy/forgejo-runner --timeout=300s
sleep 5
curl -s -u "platform-admin:$(cat /root/forgejo-admin-password)" \
  https://git.vib.xmob.cz/api/v1/admin/actions/runners \
  | python3 -c 'import sys,json; [print(r["id"],r["name"],r["status"],"ephemeral" if r.get("ephemeral") else "") for r in json.load(sys.stdin)]'
echo "CI build/sign setup done"
