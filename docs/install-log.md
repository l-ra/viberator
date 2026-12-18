# Install log

Every installation on the pilot host is recorded here with pinned versions
and the script that reproduces it. Scripts live in `platform/bootstrap/`
and are idempotent. Secrets are never recorded here.

## 2026-12-13 Host, k3s, Rancher, cluster import (issue #5)

Host: Hetzner Cloud ccx33 (8 dedicated vCPU, 32 GB RAM, 240 GB NVMe),
location hel1, Ubuntu 24.04.5 LTS, IPv4 2.29.173.224.
Firewall (Hetzner): inbound 22, 80, 443, 8443, icmp.
Server delete/rebuild protection on. Primary IPv4 auto_delete=false so the
address survives pause/resume.

Installed by `platform/bootstrap/01-host.sh` (run as root,
`PUBLIC_IP=2.29.173.224 bash 01-host.sh`):

- Docker from Ubuntu packages (`docker.io`, `docker-compose-v2`), enabled.
- k3s `v1.36.6+k3s1` single node, embedded etcd (`cluster-init: true`),
  config `/etc/rancher/k3s/config.yaml` with tls-san = public IP,
  kubeconfig mode 0640. Traefik, ServiceLB, CoreDNS, metrics-server and
  local-path-provisioner kept from the k3s bundle.
- Rancher `rancher/rancher:v2.16.0` in Docker outside the cluster
  (pilot compromise), compose file `/opt/rancher/compose.yaml` (0600),
  ports 8080->80 and 8443->443, limits 2 CPU / 6 GB RAM, data in the
  `rancher_rancher-data` volume. Bootstrap admin password generated into
  `/root/.rancher-bootstrap-password` (0600) and passed via
  `CATTLE_BOOTSTRAP_PASSWORD`. Self-signed certificate until a domain exists.

Cluster import by `platform/bootstrap/02-import-cluster.py <public-ip>`:

- Logs in to the Rancher API with the bootstrap password, sets
  `server-url` to `https://<public-ip>:8443`, creates the imported cluster
  `viberator-pilot` with label `env=pilot`, downloads the registration
  manifest (self-signed cert, manifest carries the CA checksum) and applies
  it with `k3s kubectl`. Waits until the cluster is `active`.
- Verified 2026-12-14: cluster active, cattle-cluster-agent running,
  Rancher using about 3.2 GB RAM of its 6 GB limit, host 4 GB of 30 GB used.

Known gaps: no domain or real TLS yet (Rancher on IP:8443 self-signed),
Fleet GitRepo test waits for Forgejo (issue #8), backups off-VPS not set up
(issue #11).

## 2026-12-14 Domain and Rancher ingress (issue #5, #6)

DNS: `*.vib.xmob.cz` is a wildcard CNAME to `viberator-pilot.xmob.cz`,
which resolves to the pilot host 2.29.173.224. Platform services get
subdomains under `vib.xmob.cz`; applications will use the same wildcard.

Rancher is exposed at https://rancher.vib.xmob.cz through the cluster
Traefik, installed by `platform/bootstrap/03-rancher-ingress.sh` with
`platform/manifests/rancher-ingress.yaml`:

- cert-manager v1.21.3 (pinned release manifest). It must be installed
  before importing the cluster into Rancher: the rancher-webhook chart in
  the downstream cluster needs cert-manager to issue its serving
  certificate; without it namespace creation breaks cluster-wide.
  Bootstrap order is therefore 01-host, 03 (cert-manager + ingress),
  02-import-cluster.
- ClusterIssuer `letsencrypt-prod` (HTTP-01 via Traefik ingress class),
  Certificate for rancher.vib.xmob.cz in namespace `platform`.
- Traefik IngressRoute (websecure) to a Service/EndpointSlice pointing at
  the host IP port 8443 where Docker publishes Rancher HTTPS;
  ServersTransport `insecureSkipVerify` covers that host-local hop only.
  An Ingress with serverstransport annotation did not apply the transport,
  hence the IngressRoute CRD.
- Rancher settings: `server-url=https://rancher.vib.xmob.cz` and
  `agent-tls-mode=system-store` so the downstream agent verifies the
  public Let's Encrypt certificate. Changing these on an already imported
  cluster does not migrate the agent; the cluster was deleted in Rancher
  and re-imported. Set both before the first import (02 does).
- Hetzner firewall no longer opens 8443; only 22, 80, 443 and icmp.
  Rancher HTTPS is reachable only through Traefik or from the host.

Verified: certificate Ready, `https://rancher.vib.xmob.cz/ping` returns
pong, UI returns 200, imported cluster `viberator-pilot` active,
rancher-webhook running, namespace creation works.

## 2026-12-14 Manual pause/resume runbook

`scripts/hetzner_pilot.py` in this repository is standalone (Python 3
standard library only) so the pilot can be paused and resumed without
Muse: set `HETZNER_API_TOKEN` to a Read & Write token of the pilot
project, then `status`, `pause` (shutdown, snapshot, delete server; IP
and firewall kept) or `resume` (recreate from the snapshot with the same
IP). Ids are cached in `scripts/hetzner-state.json` and rediscovered
from the API by name/labels when missing. While paused, only the
snapshot and the primary IP are billed.

## 2026-12-14 Human admin user

`platform/bootstrap/04-admin-user.sh` creates user `lu` on the pilot
host with Lu's SSH public key and passwordless sudo
(`/etc/sudoers.d/lu`). The same public key is uploaded to the Hetzner
project as `lu` so fresh provisions inject it for root as well. Muse
keeps its own separate key; identities are not shared.

## 2026-12-14 Namespaces, network policies, egress proxy, gVisor (#6)

- Helm v3.22.2 and gVisor runsc release-20261207.3 installed on the host
  by `platform/bootstrap/05-tools-gvisor.sh` (checksums verified, runsc
  registered with k3s containerd via config-v3.toml.d, k3s restarted).
- Namespaces identity, forgejo, chat, gateway, data, egress,
  observability, apps, preview, sandbox, agents, voice
  (`platform/manifests/namespaces.yaml`): Pod Security Standards enforce
  restricted for workload namespaces, baseline for components with
  warn/audit restricted; ResourceQuota and LimitRange on apps, preview,
  sandbox, agents.
- Default-deny NetworkPolicy per namespace
  (`platform/manifests/network-policies.yaml`) with explicit allows:
  DNS, intra-namespace, Traefik ingress, data (5432/8333), identity,
  gateway, forgejo and the egress proxy where each component needs them.
- Egress proxy squid 7.2 (`platform/manifests/egress-proxy.yaml`) in
  namespace egress with a domain allowlist (github, registries, npm,
  pypi, LLM providers, letsencrypt); only it may reach the internet.
- RuntimeClass `gvisor` (handler runsc).
- Verified from a sandbox pod: gVisor kernel 4.19.0-gvisor, direct
  https://github.com blocked by policy (after policy sync), via proxy
  github.com 200, example.com denied by the allowlist.

## 2026-12-14 Data foundation (#11 first half)

Installed by `platform/bootstrap/07-data.sh` into namespace data:
CloudNativePG operator chart 0.30.0 (operator 1.31.0) with PostgreSQL
18.7 cluster `postgres` (1 instance, 30Gi local-path, service
postgres-rw.data:5432); SeaweedFS chart 4.57.0 (master/volume 50Gi/
filer/S3 on seaweedfs-s3.data:8333, auth secret seaweedfs-s3-secret);
OpenBao chart 0.30.8 (v2.7.3, raft storage 5Gi, initialized and
unsealed, keys/root token only in /root/openbao-init.json 0600, kv-v2
at kv/, kubernetes auth role eso); External Secrets chart 2.15.0 with
ClusterSecretStore `openbao` (Ready/Valid). Network policies needed an
explicit kube-API egress allow including the DNATed host endpoint
2.29.173.224:6443, and a system:auth-delegator binding for the ESO
service account as OpenBao token reviewer.
Verified: PostgreSQL 18.7 answers psql, all SeaweedFS pods Running,
OpenBao Sealed=false, manual kubernetes-auth login as external-secrets
succeeds, ClusterSecretStore Valid. Off-VPS backups deferred by Lu.

## 2026-12-14 Keycloak (#7)

Keycloak 26.8.2 (`platform/manifests/keycloak.yaml`,
`platform/bootstrap/08-keycloak.sh`) in namespace identity, PostgreSQL
database/role `keycloak`, https://auth.vib.xmob.cz via Traefik +
Let's Encrypt. Realm `viberator`: registration off, password policy
12+ mixed, groups ai-platform-admin/ai-builder/ai-user, CONFIGURE_TOTP
as default required action (MFA for everyone). Admin password only in
/root/keycloak-admin-password. Verified OIDC discovery for the realm.
OIDC clients are created by each component step (Forgejo, Open WebUI...).

## 2026-12-14 Forgejo, runner, cosign (#8)

Forgejo 17.0.3 rootless (`platform/manifests/forgejo.yaml`,
`09-forgejo.sh`) in namespace forgejo, PostgreSQL backend, 30Gi PVC,
https://git.vib.xmob.cz, registration disabled, Keycloak OIDC auth
source `keycloak` (client in realm viberator), admin user
`platform-admin` (password /root/forgejo-admin-password), packages/OCI
registry and Actions enabled. Pods reach platform hostnames via
hostAliases to the Traefik ClusterIP (public-IP hairpin is refused).
Actions runner v12.13.3 (`10-runner-cosign.sh`) in sandbox under gVisor,
host executor label ubuntu-latest, registered as pilot-sandbox idle.
Cosign v3.1.6 on host, keypair generated: private /root/cosign.key,
public committed as platform/cosign.pub. Verified healthz, version API,
runner idle via admin API.

## 2026-12-14 Fleet GitRepo test (#5 remainder)

`platform/bootstrap/11-fleet-test.sh`: private repo
platform-admin/fleet-test in Forgejo with bundle/configmap.yaml,
basic-auth secret forgejo-fleet in Rancher fleet-default, GitRepo
fleet-test targeting cluster label env=pilot. Verified ConfigMap
fleet-test deployed by Fleet into namespace apps of viberator-pilot.

## 2026-12-14 agentgateway + CLIProxyAPI (#9, spike #3 pending)

agentgateway v1.6.0 standalone (cr.agentgateway.dev/agentgateway:v1.6.0)
in namespace gateway, PostgreSQL database gateway for budgets/logs,
virtual keys chat (2M tokens/day) and builder (5M/day) in
/root/gateway-*-key, strict apiKey mode, allowedModels *, upstream
CLIProxyAPI v8.1.25 (eceasy/cli-proxy-api) at cliproxy.gateway:8317,
auth PVC cliproxy-auth. Only gateway namespace may egress 443 to
internet (LLM providers). Verified: no key -> 401 from chat namespace
(after kube-router policy sync lag ~15-30s for new pods).
Codex OAuth device login NOT done yet: needs Lu to approve device code:
kubectl -n gateway exec -it deploy/cliproxy -- /CLIProxyAPI/CLIProxyAPI --config /config/config.yaml --codex-device-login

## 2026-12-14 Open WebUI (#10)

Open WebUI v0.14.0 at https://chat.vib.xmob.cz, PostgreSQL db openwebui
(pgvector extension available in CNPG image), Keycloak OIDC client
open-webui with groups mapper, group+role management from groups claim
(ai-platform-admin = admin), login form/password auth/API keys/direct
connections disabled, sole LLM endpoint agentgateway with chat virtual
key. Embedding model downloads via egress proxy (.huggingface.co added
to allowlist). Verified https 200 /health, cert Ready.

## 2026-12-14 App template, provisioning, first app (#12, #14)

Template in templates/app (TS/React+Vite/Fastify/PG/S3/OIDC, Helm chart,
Forgejo CI with template-rule checks). 14-provision-app.sh creates DB
role/db, S3 bucket, Keycloak client + app-<name>-user/admin groups,
Forgejo repo, OpenBao kv/apps/<name> + ExternalSecret. Known pilot
shortcut: S3 creds are SeaweedFS admin (per-app identity TODO), image
pull secret uses Forgejo admin (read-only token TODO), image built on
host docker (runner has no docker backend yet), cosign-signed, deployed
by Fleet GitRepo from chart/ with digest in values.
First app access-approval live at https://access-approval.vib.xmob.cz:
POST /api/requests creates pending request (verified id=1), admin list/
decide require app-access-approval-admin group. Provisioning actions on
approve (Keycloak user, gateway key, Forgejo membership) not yet wired:
needs service accounts.

## 2026-12-14 Builder agent (#13) + pilot check (#15 partial)

OpenCode 2.5.1 serve in agents ns under gVisor, managed config pinning
provider to agentgateway with builder virtual key, workspace PVC,
https://builder.vib.xmob.cz (server password in
/root/builder-server-password; OIDC proxy TODO). Agent definition is
the ConfigMap in platform/manifests/builder-agent.yaml.
Pilot check: all pods Running; rancher/auth/git/chat/builder/
access-approval https 200/302; gateway rejects no-key 401; cosign
verify passes for first app image. Not done: Kyverno admission,
Trivy in CI, runner docker backend, per-app S3 identity, read-only
registry pull token, approval provisioning wiring, backups (deferred
by Lu), LLM end-to-end (spike login pending).

## 2026-12-14 Codex device login (spike #3)

Ran --codex-device-login in the cliproxy pod; Lu approved in the
browser. Auth file persisted on cliproxy-auth PVC; cliproxy rollout
restart loads it (1 auth entry, auto-refresh on). Verified:
POST /v1/chat/completions via agentgateway with chat virtual key,
models gpt-6-sol and gpt-5.6-sol, both answered with usage.

## 2026-12-14 Provisioning on approve (#14, phase 6 step 1)

access-approval v0.2.0 (Forgejo repo platform-admin/access-approval,
commit 5a9a1f9, image built on host docker because the CI runner still
has no Docker backend, cosign-signed and verified, deployed by Fleet by
digest sha256:6ad7583e...). Approve now provisions, idempotently:

- Keycloak account (temporary password, UPDATE_PASSWORD + CONFIGURE_TOTP
  required actions) and role groups: ai-user, or ai-builder + ai-user.
  Existing account by e-mail is reused/re-enabled.
- Per-user agentgateway virtual key `user-<username>` with daily token
  budget (ai-user 500k, ai-builder 2M, Block on exceed).
- Forgejo user pre-created and linked to the Keycloak OIDC identity
  (login_name = Keycloak sub, auth source id from 17-provisioning.sh),
  plus ai-platform org team membership (users read / builders write;
  org and teams created by 17-provisioning.sh).
- Reject creates nothing. Revoke (POST /api/requests/:id/revoke) and
  expiry (expires_at from validDays/expiresAt on approve, swept every
  minute and via POST /api/admin/run-expiry) deprovision: gateway key
  deleted, Forgejo team membership removed, Keycloak groups removed and
  account disabled (not deleted, for audit). Every step is written to
  the app audit_log table (admin UI + GET /api/audit).
- No SMTP in the pilot: the temporary password and gateway key are
  returned to the approving admin exactly once and never stored.

Gateway keys: agentgateway standalone does issue keys dynamically via
its config-resource admin API, but only on pod loopback 127.0.0.1:15000
with no authentication, and keys persist only with
config.storage.mode=hybrid (now set in 12-gateway.sh; file keys
chat/builder unchanged, verified they still work and that an
API-created key survives a gateway restart). The admin API is never
exposed: a key-admin sidecar (platform/key-admin/key-admin.js,
node:22.12.0-alpine, ConfigMap + bearer-token Secret from
12-gateway.sh, token in /root/gateway-key-admin-token) runs in the
agentgateway pod and exposes only per-user key CRUD on port 15001
(names must match user-<username>, budget capped at 5M tokens/day).
NetworkPolicy: gateway ingress tightened to port 4000 from client
namespaces (cliproxy 8317 unreachable), 15001 only from the
access-approval pod; apps egress to gateway/identity/forgejo tightened
to 4000/8080/3000; access-approval-provisioning policy documents the
app's API egress. Verified from the chat pod: 15001 and 8317 blocked,
4000 reachable; from the app pod all three provisioning APIs reachable.

Service accounts (platform/bootstrap/17-provisioning.sh, idempotent,
secrets merged into OpenBao kv/apps/access-approval and synced by
External Secrets; values also in /root/access-provisioner-* 0600):

- Keycloak confidential client access-provisioner, service account with
  realm-management roles manage-users/view-users/query-users/
  query-groups only. Verified: clients/roles/IdP admin endpoints 403.
  Two Keycloak 26.8.2 quirks handled in the script: the built-in
  kc-admin-api client scope must be assigned or Admin API calls return
  401 (audience check), and the realm default CONFIGURE_TOTP required
  action lands on the service account and must be cleared. Residual
  risk: manage-users can also create groups and assign any group
  (including ai-platform-admin); the app only assigns the validated
  request role groups. Fine-grained admin permissions are a later step.
- Forgejo service user access-provisioner (site admin; admin:true is
  ignored on user create, promotion needs PATCH) with a scoped token
  write:admin + write:organization + read:organization + read:user.
  Forgejo has no narrower scope for pre-creating OIDC-linked users and
  team membership; verified the token cannot create repositories (403).

Backups before the change: /root/backups/ (gateway config secret, app
secret, app DB dump, 0600). E2E verified with a throwaway admin
(direct grants on the app client enabled only for the test, restored
off; bearer-token API auth added to the app): approve ai-builder
(account/groups/required actions, key works with 2M budget, Forgejo
builders member), reject (nothing created), revoke (disabled, groups
gone, key 401, membership gone), expiry via run-expiry (same
deprovisioning), audit trail complete. All test users/requests/audit
rows deleted afterwards; the pre-existing pending test@example.com
request (id=1) was left untouched. Still open: nobody has a real
account yet (bootstrap admin is manual per plan), no SMTP delivery of
credentials, per-app S3 identity and registry pull token (#12),
runner Docker backend + Trivy (#8).

## 2026-12-14 Per-app S3 identity + read-only registry pull token (#12, phase 6 step 2)

Closes the two known #12 shortcuts. Backups before the change in
/root/backups/ (seaweedfs-s3-secret, forgejo-pull, access-approval-secrets,
apps default SA; 0600).

Per-app S3 identity: SeaweedFS 4.57 dynamic config works alongside the
chart's static -config file — `weed shell` `s3.configure` identities are
stored in the filer and merged by the S3 gateway (verified empirically,
including survival across an S3 gateway rollout restart). 14-provision-app.sh
now creates user `app-<name>` with actions Read/Write/List/Tagging scoped
to its own bucket only (`Read:<bucket>` etc.); key material in
/root/apps/<name>/s3-{access,secret}-key (0600), delivered to the app via
OpenBao kv/apps/<name> + External Secrets as before. Re-applying
s3.configure with a key adds a credential instead of replacing it, so the
script keeps the identity when it already holds exactly the stored key
(scope refresh only) and delete+recreates otherwise. The OpenBao write in
14 now merges with the existing bundle instead of overwriting it (the old
overwrite would have wiped the provisioning keys added by
17-provisioning.sh). access-approval migrated: its secret no longer holds
the SeaweedFS admin key, provisioning keys preserved, pod restarted,
/health 200. Verified with the per-app key: put/get/list/delete in own
bucket 200/204, foreign bucket put/list 403 AccessDenied, bucket creation
403, ListAllMyBuckets shows only the own bucket.

Read-only registry pull token: new 18-registry-pull.sh (idempotent; run
before 14/15 for a new app) creates non-admin Forgejo user `registry-pull`
with a token scoped `read:package` only (password/token in
/root/registry-pull-{password,token}, 0600), grants it read collaborator
on every provisioned app repo (packages are linked to the private repo, so
pull needs repo read; the token scope still blocks git and API reads), and
installs the `forgejo-pull` dockerconfigjson secret in namespaces apps +
preview referenced from their default ServiceAccounts. 14-provision-app.sh
grants the collaborator for new apps; 15-deploy-app.sh refreshes the pull
secret and fails early if the token is missing. The Forgejo admin
credentials are gone from the pull secret. Verified: manifest pull by tag
and digest 200, tags list 200, blob upload and manifest PUT 401, git
info/refs 403, API repo read/create 403, and a throwaway pod with
imagePullPolicy=Always pulled the access-approval image through the new
secret (pod deleted after). Token validation in 18 uses the registry /v2/
endpoint because a read:package token rightly gets 403 from /user.

Test provisioning of a throwaway app `identity-test` end to end (own S3
identity, own bucket only, access-approval bucket 403 with its key,
registry-pull collaborator present, secret synced), then fully cleaned up:
bucket, identity, DB role/db, Keycloak client+groups, Forgejo repo,
OpenBao kv, ExternalSecret/secret, /root/apps/identity-test. Idempotent
re-runs of 14 and 18 verified.

Residual: the Fleet git secret (forgejo-fleet in Rancher local) still uses
Forgejo admin basic auth for cloning app repos — a read:repository service
identity is a separate hardening step. registry-pull's account holds read
collaborator on app repos; only the token scope keeps that to packages, so
the account password must stay unused (0600 on host, never in a secret).

## 2026-12-14 OIDC proxy in front of the builder agent (#13, phase 6 step 3)

oauth2-proxy v7.15.6 (quay.io/oauth2-proxy/oauth2-proxy) in namespace
agents in front of OpenCode, https://builder.vib.xmob.cz ingress now
points at the proxy (4180), not at the builder service.
19-builder-auth-proxy.sh (idempotent, rerun verified) creates the
Keycloak confidential client builder-auth-proxy (standard flow + PKCE
S256, direct grants and service accounts off, groups mapper), stores
the client secret, cookie secret and the base64 basic-auth value in
OpenBao kv/platform/builder-auth-proxy (host copies in
/root/builder-auth-proxy-{oidc,cookie}-secret 0600, server password
stays in /root/builder-server-password), and External Secrets syncs
two secrets: OAUTH2_PROXY_* for the proxy container and
BUILDER_BASIC_AUTH only for the sidecar. Only groups ai-builder and
ai-platform-admin pass (--allowed-group, groups claim); cookie 12 h,
refresh 1 h, /api/ is an api-route (401 instead of a login redirect
for unauthenticated API calls), flush-interval 100 ms for SSE.

The OpenCode server password stays as a second layer and is injected
server-side, so users never type it. oauth2-proxy alone cannot inject
it: its basic-auth username would be the Keycloak subject, and
OpenCode checks the username too (must be "opencode"; verified 401
with any other username). A hardcoded preferred_username claim mapper
was tried first and does not help, because oauth2-proxy takes the
basic-auth username from the session user (sub), not from
preferred_username. So the proxy pod carries an nginx sidecar
(nginxinc/nginx-unprivileged:1.31.7-alpine) on loopback 8080 that
rewrites Authorization to the fixed OpenCode credentials
(envsubst from the secret, NGINX_ENVSUBST_FILTER limited to that one
variable); oauth2-proxy upstream is 127.0.0.1:8080, pass-basic-auth
off, real identity in X-Forwarded-Email/-Preferred-Username. OIDC
discovery is skipped: browser redirect goes to the public Keycloak
URL, token/JWKS/userinfo go to keycloak.identity:8080 in-cluster, so
the proxy needs no internet egress and the issuer claim stays
https://auth.vib.xmob.cz/realms/viberator.

Network: agents default-deny no longer allows blanket
intra-namespace ingress/egress (Traefik -> proxy port 4180 and DNS
only); builder-ingress allows the builder pod only from the proxy
pod on 4096, builder-egress scopes the old namespace egress
allowances to the builder pod (gateway 4000, forgejo 3000/22, egress
proxy 3128, data, identity), builder-auth-proxy policy allows proxy
egress only to identity:8080 and the builder pod. The sidecar port
8080 is reachable only on pod loopback.

Verified end to end with throwaway Keycloak users (full auth-code
flow, deleted afterwards, deletion verified; direct grants never
enabled): unauthenticated / -> 302 to Keycloak, unauthenticated
/api/config -> 401; ai-builder user -> 200, /api/config 200 JSON
without typing the server password, /oauth2/userinfo shows the real
email/groups/preferred username, /api/event SSE streams
server.connected through proxy+sidecar (OpenCode UI streaming
transport; websocket upgrade headers are configured in both proxies);
ai-user-only user -> 403 after Keycloak login. Direct access to
builder.agents:4096, builder-auth-proxy.agents:4180 and :8080 from
throwaway pods in namespaces apps and agents (after kube-router
policy sync) all refused. Builder egress intact (gateway 401
without key, Forgejo health pass), all pods Running, all platform
hostnames 200/302, ExternalSecrets SecretSynced. Backups before the
change: /root/backups/{builder,netpol}-pre-oidc-20261214-110435.yaml
(0600). Rotating the server password = rerun 16, then 19. Residual:
one shared OpenCode instance/workspace for all builders (per-user
instances are a later step), session cookie holds OAuth tokens
(12 h expiry, 1 h refresh re-checks groups).

## 2026-12-14 CI build in sandbox + Trivy + release signing (#8, phase 6 step 4)

Decision record: docs/adr/0001-ci-build-and-release-signing.md.
Repeatable via platform/bootstrap/20-ci-build-sign.sh (idempotent,
rerun verified several times; 14-provision-app.sh now creates app
repos in org ai-platform and calls 20 at the end, 15-deploy-app.sh
points Fleet at ai-platform/<app>.git and patches the GitRepo URL if
it already exists, 18-registry-pull.sh no longer grants direct
collaborators).

Builder: rootless buildah 1.42.2-r1 + crun 1.28-r0 + netavark
1.16.1-r0 inside the existing sandbox runner pod (gVisor, restricted
PSS, non-root uid 1000, drop ALL, no privilege escalation,
automountServiceAccountToken=false). No Docker daemon, no privileged
pod. User namespaces need a relaxed seccomp profile: localhost profile
platform/seccomp/ci-runner.json (Docker default profile + keyctl,
mount/umount2, unshare, sethostname/setdomainname, pivot_root, chroot,
open_tree/move_mount/fsopen/fsmount/fspick/mount_setattr, setns;
clone/clone3 stay masked as in Docker's profile - unmasking them broke
glibc TLS) installed to /var/lib/kubelet/seccomp/ci-runner.json.
Buildah storage: kernel overlay, ignore_chown_errors=true, OCI
isolation, --network host (NetworkPolicy still forces egress through
the squid proxy). Buildah 1.46.1 verified broken in gVisor (overlay
mount over build context); 1.42.2 verified working, pinned.
Runner image platform/runner/Dockerfile: upstream
code.forgejo.org/forgejo/runner:12.13.3 (digest pinned) + buildah,
crun, netavark, skopeo 1.20.1-r0, curl, jq, unzip, nodejs 24.24.0-r0
(JS actions), Trivy 0.77.0 and cosign v3.1.6 (checksum-verified
tarballs). Built on host Docker as bootstrap, pushed to
git.vib.xmob.cz/platform-admin/forgejo-runner:12.13.3-ci.4, deployment
pinned by digest sha256:bcc55b20...; pull via registry-pull read
collaborator + sandbox pull secret. Jobs are ephemeral
(register --ephemeral + one-job --wait in a loop wiping
workspace/build storage and killing leftover processes; the container
itself is reused, tools are root-owned in the image). Egress allowlist
gained data.forgejo.org (actions mirror for checkout/upload-artifact)
and bare ghcr.io (squid .ghcr.io matches subdomains only; Trivy DB).
upload/download-artifact must be @v3 on Forgejo (v4 GHES error);
checkout @v4 works. Trivy needs GITHUB_TOKEN unset or ghcr.io rejects
the Forgejo automatic token for the DB pull.

Template CI (templates/app): build + Trivy scan, policy fail on
fixable CRITICAL/HIGH (--severity CRITICAL,HIGH --ignore-unfixed
--exit-code 1; DB ghcr.io/aquasecurity/trivy-db:2). PR runs build/scan
only and upload nothing. Push to protected main uploads image-tar
artifact (image.tar + commit-sha.txt, 3-day retention). App repos hold
NO Actions secrets: same-repo PRs can read repo secrets (verified with
a dummy secret in a throwaway repo). The Forgejo automatic token
cannot push packages (verified), so publishing lives in release
signing. Template image hardened so the scan passes: node
22.24.0-alpine build stage, npm ci with committed package-lock.json,
dependency bumps within majors, runtime alpine:3.25.0 + copied node
binary/libs only (no npm layers; scan result zero vulnerabilities).
Old template image had 6 CRITICAL / 94 HIGH and failed the gate.

Release signing: private repo platform-admin/release-signing
(platform/release-signing/ in this repo, synced by 20; schedule */5 +
workflow_dispatch; branch protection, direct push platform-admin
only) holds Actions secrets COSIGN_KEY, COSIGN_PASSWORD,
RELEASE_TOKEN. Machine user ci-release (non-admin, token scopes
write:repository + write/read:package; password/token only in
/root/ci-release-{password,token} 0600) is in org team
ai-platform/ci-release (write code/pulls/packages/actions, only the
app repos it releases); registry-pull moved to team
ai-platform/registry-pull (read code/packages). Forgejo package push
requires org team package write - write/admin collaborator on a
user-owned repo gets 401 (verified), so access-approval was
transferred platform-admin -> ai-platform (backup
/root/backups/ci-probe/access-approval-before-org-transfer.json;
branch protection, collaborators and artifacts preserved, Actions run
list did not carry over). sign.sh: latest successful push-to-main
ci.yaml run, artifact commit must equal run commit, skopeo push tagged
<commit-sha>, registry digest resolved after push (docker-archive copy
can convert the manifest, tar digest != registry digest), cosign sign
with signing-config.json without transparency log (cosign 3.1.6
rejects --tlog-upload=false with the default signing config), verify,
digest PR updating chart/values.yaml. Branch protection on app main:
direct push platform-admin only, required check
"ci / build (pull_request)", required_approvals 0 in the pilot (sole
human cannot approve own PRs; digest-PR merge is the gate - raise to 1
when the builder agent has its own Forgejo identity).

Verified end to end 2026-12-14: access-approval PR #1 (template CI/
Dockerfile/deps) CI run 26 success (build+Trivy in sandbox, upload
skipped, repo secrets empty); merge -> main run 27 success with
image-tar artifact; after org transfer README commit -> main run 30
success, artifact 7; release-signing run 35 success: pushed
git.vib.xmob.cz/ai-platform/access-approval@sha256:f9ec90c3...,
cosign verify ok in workflow and independently from the host with
platform/cosign.pub; digest PR #2 by ci-release (chart/values.yaml
only, CI run 36 success) merged; Fleet deployed the new digest,
pod Running 0 restarts, https://access-approval.vib.xmob.cz/health
200, chart-only merge triggered no new CI run. Runner pod spec
checked: runtimeClass gvisor, sandbox namespace restricted PSS,
seccomp Localhost/ci-runner.json, drop ALL, no privilege escalation,
no SA token. Probe artifacts cleaned with backups in
/root/backups/ci-probe/ (ci-probe-app repo archive+runs, ci-probe
namespace objects, probe-scripts ConfigMap, egress netpol before
revert); ci-probe namespace and probe repo deleted, temporary egress
ingress allowance for ci-probe removed, host docker logged out of the
Forgejo registry.

Known gaps: release latency up to 5 min (schedule) unless dispatched;
runner image still host-built bootstrap (dogfood later); seccomp
profile is node-local; buildah pinned 1.42.2 pending retest of newer
versions in gVisor; required_approvals 0 until builder identity
exists; old platform-admin/access-approval package versions remain in
the registry (rollback), new releases go to ai-platform/.

## 2026-12-14 Kyverno admission policies (#15, phase 6 step 5)

Kyverno v1.19.2 (Helm chart 3.9.2, pinned in
platform/bootstrap/21-kyverno.sh, idempotent, rerun verified;
KYVERNO_AUDIT=1 applies the policies in Audit mode for rollouts).
1.19 is the last release line that runs kyverno.io ClusterPolicy;
1.20 removes it for the CEL policies.kyverno.io types, so the
policies must be migrated before upgrading past 1.19. Namespace
kyverno enforces PSS restricted (chart pods are restricted-clean).
Replicas/resources for the single-node pilot (values in
platform/values/kyverno.yaml): admission 2x (req 100m/256Mi, lim
1/1Gi; two so the fail-closed webhook keeps an endpoint during
rollouts), background/reports 1x (50m/128Mi, lim 500m/512Mi),
cleanup 1x (25m/64Mi, lim 250m/256Mi). Observed usage ~65Mi per
controller. Egress NetworkPolicy: DNS, Kubernetes API (10.43.0.1:443
plus host-IP:6443 after kube-proxy DNAT, same pattern as
kube-api-egress.yaml; without it the admission init container cannot
reach the API), Traefik pod port 8443 in kube-system (host-IP:443
hairpin to the Forgejo registry is DNATed there; a port-only 443
rule did not pass), and 443 generally (registry + Sigstore TUF).

Policies (platform/manifests/kyverno-policies.yaml, ClusterPolicy,
failurePolicy Fail, webhook timeout 15s), rolled out audit-first
against the running workloads, then Enforce:

- viberator-app-images (apps/preview): every container/init/ephemeral
  image must match git.vib.xmob.cz/ai-platform/<app>@sha256:<64 hex>
  (JMESPath regex_match; Kyverno 1.19 conditions have no Match
  operator) and carry a cosign signature by platform/cosign.pub
  (verifyImages, required, mutateDigest false, ignoreTlog).
  Registry credentials: the read-only registry-pull secret copied
  into namespace kyverno by 21-kyverno.sh (rerun it after rotating
  that token in 18), read access scoped by a Role to that one secret.
- viberator-workload-isolation: runtimeClassName gvisor required in
  sandbox/agents/preview; automountServiceAccountToken false
  required in apps/preview/sandbox/agents (app template and all
  existing workload pods already set it).
- PSS restricted is NOT duplicated in Kyverno: built-in Pod Security
  Admission already enforces it on apps/preview/sandbox/agents.
  Kyverno adds only what PSA cannot express.
- Platform namespaces (identity, forgejo, gateway, chat, data,
  egress, observability, cert-manager, cattle-*, kube-system,
  kyverno, default, platform, voice) are excluded twice: the
  resource webhook namespaceSelector is In [apps, preview, sandbox,
  agents] (verified live; the other Kyverno webhooks only match
  Kyverno CRs), and the policy matches list only workload
  namespaces. A Kyverno outage therefore cannot block platform pods;
  it does block new pods in the workload namespaces (fail closed,
  by design). Adding a workload namespace means updating both the
  values selector and the policies. Server dry-run pod creation in
  identity/data/default/kube-system confirmed unaffected.

builder-auth-proxy moved under gVisor first (it was the only agents
pod without it; manifest + rollout verified, builder hostname 302),
so the agents rule needs no exception.

Signature format change: Kyverno's ClusterPolicy verifier cannot see
cosign v3 Sigstore-bundle signatures on the Forgejo registry (no OCI
referrers API; bundle sits in a referrers fallback tag; both
type Cosign and type SigstoreBundle reported no signatures for the
deployed access-approval digest). Release signing therefore switched
to the classic sha256-<digest>.sig tag format
(--use-signing-config=false --new-bundle-format=false
--tlog-upload=false; flags deprecated in cosign 3.1.6 but working;
revisit when migrating to ImageValidatingPolicy on Kyverno 1.20,
which reads bundles). sign.sh's already-signed check now looks for
the .sig tag specifically so a bundle-only signature cannot slip
through; synced to the platform-admin/release-signing repo via the
Forgejo API (same content sync 20-ci-build-sign.sh performs; 20 was
not rerun to avoid rebuilding the runner image). The already
deployed access-approval digest was re-signed once in classic format
from the host (cosign sign with /root/cosign.key, ci-release token
login, docker logout afterwards; .sig tag present, cosign verify
ok). signing-config.json is no longer used by sign.sh but stays in
the release-signing repo sync list.

Verified 2026-12-14: audit pass - all legitimate workloads pass
(access-approval pod/deployment 3/3 including signature, builder,
builder-auth-proxy, forgejo-runner 2/2), violations reported for
test pods; PolicyReports also flag scaled-to-zero old ReplicaSets
with pre-policy templates (noise, no running pods). Enforce pass,
12/12 plus a dedicated unsigned-image case: signed digest admitted
in apps and preview (with gVisor), existing unsigned image pushed
to ai-platform/kyverno-probe denied by the signature rule
(no signatures found; probe package deleted afterwards, tags
empty), nonexistent digest denied, wrong-org unsigned runner digest
denied, tag-only reference denied, foreign registry denied in apps
and preview, sandbox/agents/preview pods without gVisor denied,
sandbox pod with gVisor admitted and Running, missing
automountServiceAccountToken denied. All test pods cleaned up.
Afterwards: 37 pods Running + 3 Completed cluster-wide, existing
access-approval pod untouched (0 restarts), hostnames
auth 302 / git 200 / chat 200 / builder 302 / access-approval 200 /
rancher 200. Backups before the change:
/root/backups/{builder-auth-proxy,namespaces}-pre-kyverno-20261214.yaml
(0600).

Known gaps: ephemeral (debug) containers use the
pods/ephemeralcontainers subresource, which the Pod-kind rules do
not intercept (PSS restricted still applies there); verification
results are cached by Kyverno, so a just-signed image can briefly
still be denied (observed cache did not block the re-signed digest
after a policy re-apply); Kyverno images are chart-pinned by tag,
not digest; old ReplicaSet PolicyReport failures remain until those
ReplicaSets are pruned.

## 2026-12-14 Observability base (#17, phase 6 step 7)

Decision record: docs/adr/0012-observability.md. Repeatable via
platform/bootstrap/22-observability.sh (idempotent, rerun verified
several times including a no-change rerun with no pod restarts;
config changes roll only the affected deployment through an
observability/config-hash pod-template annotation). Manifests in
platform/manifests/observability.yaml, configs in
platform/observability/ (Prometheus, alert rules, Alertmanager,
blackbox, Loki, Alloy, Grafana datasources/dashboard provider/
dashboard JSON) turned into ConfigMaps by the script. Pinned images:
Prometheus v3.13.7 (LTS line), Alertmanager v0.35.1, Grafana 13.4.0,
Loki 3.7.11, Alloy v1.22.0, kube-state-metrics v2.20.0,
node-exporter v1.13.1, blackbox-exporter v0.29.1. No Prometheus
Operator / kube-prometheus-stack: one replica each, requests/limits
on everything (total requests ~1.1 CPU / ~2.2 GiB, observed usage
~80m CPU / ~0.5 GiB RAM; node 15 % CPU / 44 % RAM afterwards, was
11 % / 40 %).

Metrics: Prometheus retention 7d and 8 GB on a 10 GiB local-path PVC,
30 s scrape. Jobs: the stack itself, agentgateway stats listener
agentgateway.gateway:15020 (new stats port on the Service; applying
gateway.yaml rolled the agentgateway deployment once, counters reset,
cliproxy untouched), Kubernetes pod discovery for platform pods with
a metrics/http-metrics/metrics-port container port (cert-manager,
CoreDNS, Traefik, Kyverno, CNPG, External Secrets, SeaweedFS,
PostgreSQL exporter; 18 targets), kubelet cAdvisor via the
API-server proxy with the Prometheus SA token (metric_relabel keeps
only container CPU/RAM + machine series), kube-state-metrics
(--resources=deployments,statefulsets,daemonsets,pods,nodes,
namespaces; the v2.20 flag is --resources, not --collectors),
node-exporter, and blackbox probes. Probes: public https for auth,
git, chat, builder, access-approval, grafana, rancher (200/302 =
up, TLS verified, no redirect following); in-cluster keycloak
:9000/health/ready (new management port on the Service), forgejo
/api/healthz, open-webui /health, access-approval /health,
builder-auth-proxy /ping, openbao /v1/sys/health (200/429 up, 503
sealed = down), grafana /api/health; agentgateway /v1/models must
answer 401 (2 min interval so probe 401s do not drown the gateway
request log); TCP cliproxy, PostgreSQL, SeaweedFS S3, egress proxy.
Verified 47/47 active targets up and probe_success=1 for all 19
probes; ~21k head series.

Grafana: https://grafana.vib.xmob.cz (Ingress + Let's Encrypt,
cert issued), SQLite on 2 GiB PVC, datasources/dashboards
provisioned from git (Prometheus, Loki, PostgreSQL gateway usage).
Keycloak confidential client grafana (groups protocol mapper, PKCE
S256, redirect /login/generic_oauth; scopes openid email profile —
a "groups" scope is rejected by Keycloak, the claim comes from the
mapper). Generic OAuth: auth URL public, token/userinfo in-cluster
(same split as the builder proxy), allowed_groups=ai-platform-admin,
strict JMESPath role mapping to Admin, login form disabled, sign-up
disabled; local admin password is break-glass API/basic-auth only.
Secrets in /root/grafana-{admin-password,oidc-secret,db-password}
(0600) -> OpenBao kv/platform/grafana -> ExternalSecret
grafana-secrets. Plugin preinstall/admin disabled (no internet
egress; the background installer otherwise tries grafana.com).
Per-key usage: PostgreSQL role grafana_ro with SELECT only on view
observability_gateway_usage over gateway.request_logs (started_at,
key_name from api-key metadata, model, http_status, token counts);
no access to request payloads, agw_config_resources or budget_usage
(whose budget_id embeds key material — never display it). Dashboard
"Viberator pilot — platform health" (uid viberator-pilot, 23 panels):
public/internal component up-down, scrape targets by job,
deployments available/desired, node CPU/RAM/disk, pod CPU/RAM top 15,
restarts, agentgateway requests by status + config sync, tokens and
requests per gateway key (PostgreSQL, "(no key)" probe rows
filtered), Loki logs panel with namespace variable. Verified through
the Grafana API: all three datasource health checks OK, ds/query
returns probe_success sum 19, Loki frames, and per-key tokens
(chat: 6 requests, 38 tokens at verification time).

Logs: Loki 3.7.11 single-binary, filesystem storage on 10 GiB PVC,
auth_enabled=false (in-cluster only), compactor retention 168h,
ingestion limits 4/8 MB/s. Alloy v1.22.0 (Promtail is EOL) tails pod
logs via loki.source.kubernetes for identity, forgejo, chat,
gateway, data, egress, observability, observability-system,
cert-manager, kyverno, kube-system, cattle-system,
cattle-fleet-system; its SA holds namespaced pods + pods/log Roles in
exactly those namespaces. Labels: namespace, pod, container, app.
Verified label values for all 13 namespaces and queryable gateway
logs. Apps/preview/sandbox/agents/voice logs are not collected
(data-classification decision for Lu). One-off "failed to create
fsnotify watcher" lines appeared in some streams at first Alloy
start; no Alloy errors afterwards and logs flow continuously.

Alerts: ComponentDown (probe_success=0, 5m), ScrapeTargetDown (5m),
NodeDiskAlmostFull (root filesystem > 85 %, 5m; node-exporter reports
mountpoint "/" from the /host rootfs mount, disk was ~23 % by
avail/size), NodeMemoryPressure (> 90 %, 10m), PodCrashLooping
(> 3 restarts/15m), DeploymentReplicasUnavailable (10m).
Alertmanager v0.35.1, gossip disabled, 1 GiB PVC, route to an
explicit null receiver: NO external notification channel in the
pilot. Firing alerts are visible in Prometheus/Alertmanager
(port-forward) and Grafana; choosing e-mail/webhook/chat is a
decision for Lu. Rules verified evaluating (health ok; pending
ComponentDown/DeploymentReplicasUnavailable observed while Grafana
itself rolled, ScrapeTargetDown pending on the pre-move
node-exporter series until it went stale).

Network/PSS: namespace observability (baseline enforce, all pods
restricted-clean: non-root, drop ALL, RuntimeDefault seccomp,
read-only rootfs, SA tokens only for prometheus/kube-state-metrics/
alloy) with default-deny + observability-egress (component
scrape/probe ports, Keycloak, PostgreSQL, Traefik hairpin + host IP
443 for public probes, Kubernetes API via kube-api-egress; no
internet) and matching *-observability-ingress policies in identity,
forgejo, chat, apps, agents (builder-auth-proxy pod only), gateway
(agentgateway/cliproxy pods, 4000/8317/15020; key-admin 15001 stays
access-approval-only), data, egress. node-exporter alone is in the
new namespace observability-system (PSS privileged) because baseline
forbids hostPath volumes; it mounts host / read-only at /host
without hostNetwork/hostPID, network collectors disabled, and its
NetworkPolicy allows ingress only from observability:9100. Only
Grafana has an ingress; verified prometheus/loki/alertmanager/
grafana service IPs are unreachable from the sandbox namespace.

Verified end to end 2026-12-14: Grafana OIDC with throwaway
Keycloak users — ai-platform-admin user logged in through the full
auth-code flow and got Grafana org role Admin (/api/user 200),
ai-user-only user was denied (back to /login, /api/user 401); both
test users deleted from Keycloak (verified empty search) and the
Grafana user deleted (only local admin remains). All 45 pods Running
+ 3 Completed cluster-wide, hostnames auth 302 / git 200 / chat 200 /
builder 302 / access-approval 200 / rancher 200 / grafana 302,
ExternalSecret SecretSynced, certificate Ready. Backups before the
change: /root/backups/{netpol,gateway-svc,keycloak-svc}-
pre-observability-20261214-130442.yaml and
node-exporter-observability-pre-move.yaml (0600).

Known gaps: no alert notification channel (decision for Lu);
7-day metrics/log retention is not an audit trail and observability
data is not backed up (backups postponed, #11); single replicas;
app/agent logs not collected; gateway request_logs in PostgreSQL
grow unbounded (retention undecided, blackbox probes add a 401 row
every 2 min); no tracing; Keycloak/Forgejo/Open WebUI native metrics
not enabled (health probes + pod metrics only); Grafana break-glass
admin basic auth works over https if the password leaks — it lives
only in /root and OpenBao.

## 2026-12-14 Security acceptance tests (#15) + fixes

Acceptance suite run live; full results in docs/pilot-evaluation.md.
All seven groups PASS (egress/isolation, identity, gateway
keys/budgets, publishing/Kyverno/Trivy, data isolation, access
process E2E, availability). Test artifacts (sandbox/apps pods,
throwaway Keycloak/Grafana/chat/Forgejo users, temporary gateway
keys, foreign S3 bucket, request/audit rows) deleted afterwards;
direct-grant enablement on the access-approval OIDC client used by
the test harness was restored to off and verified. Backups before
changes in /root/backups/*-pre-accept-20261214* (0600).

Fixes applied live and in manifests/scripts in the same commit:

- Forgejo: FORGEJO__service__ENABLE_INTERNAL_SIGNIN=false
  (platform/manifests/forgejo.yaml). The local password sign-in form
  was enabled; now the login page offers Keycloak OIDC only.
  platform-admin still works over API/basic auth as break-glass
  (verified 200). ENABLE_PASSWORD_SIGNIN_FORM is a Gitea key and
  does nothing in Forgejo.
- Open WebUI OAUTH_SCOPES: dropped "groups" — Keycloak rejects the
  unknown scope with invalid_scope, so chat login was broken for
  everyone; the groups claim comes from the client protocol mapper
  (same pattern as Grafana).
- Open WebUI DEFAULT_USER_ROLE=user -> pending, in env and in the
  persisted DB config (config key ui.default_user_role; env alone
  does not override it after first start — 13-open-webui.sh now
  updates the DB value too). A no-group Keycloak account previously
  received role user with full chat access.
- Seeded Open WebUI break-glass admin platform-admin@vib.xmob.cz
  via WEBUI_ADMIN_EMAIL/WEBUI_ADMIN_PASSWORD (secret key
  admin-password, host copy /root/open-webui-admin-password 0600,
  13-open-webui.sh creates both). Open WebUI makes the first
  account admin regardless of groups; the seed occupies that slot.
  Password auth/login form stay disabled, signin endpoint 403.
- Open WebUI BYPASS_MODEL_ACCESS_CONTROL=true: user-role accounts
  saw an empty model list because no access grants exist for
  gateway models. The gateway (per-key allowedModels/budgets) is
  the model filter; pending role remains blocked (models 401).

Verified after fixes with throwaway users: no-group chat login ->
role pending, /api/models 401; ai-user -> role user, gateway models
listed; Grafana no-group denied, builder no-group 403, app admin
no-group 403. Note for test harnesses: CONFIGURE_TOTP is a default
required action, so admin-created users carry it even with
requiredActions=[] in the create payload; clear it with a follow-up
user update when a password-only test login is needed.

Alert notifications: Lu decided 2026-12-14 alerts are not sent
anywhere for now (Grafana is enough); Alertmanager receiver stays
explicitly null. No configuration change.

Known gaps unchanged: off-VPS backups/restore postponed (#11),
OpenBao manual unseal, Fleet admin git secret, required_approvals
0, one shared builder, no real user/bootstrap admin yet, retention
undecided. See docs/pilot-evaluation.md.

## 2026-12-14 Off-VPS backups + restore test (#11)

Lu created a Hetzner Object Storage bucket (nbg1) and placed S3
credentials in /root/backup-s3.env (0600). Installed restic 0.20.0
(pinned, SHA256-verified) via platform/bootstrap/23-backups.sh;
job platform/backup/viberator-backup.sh installed to
/usr/local/bin/viberator-backup, systemd timer daily 03:30 UTC
(+30m random delay, persistent). Restic password generated to
/root/restic-password (0600) and stored in OpenBao
kv/platform/restic. Endpoint forced to https, region derived from
the endpoint host (AWS_REGION in the env file had a typo).

Snapshot content: pg_dumpall (all databases), OpenBao raft
snapshot, k3s etcd snapshot + config, Rancher volume tar (container
paused), k8s resources incl. secrets, all /root secret files, PVC
trees for Forgejo (repos+registry), SeaweedFS, CLIProxyAPI auth,
Open WebUI, builder workspace, Grafana. Excluded: Prometheus/Loki
data, PostgreSQL/OpenBao PVCs (dump/snapshot cover them).
Retention 7 daily / 4 weekly with prune. Metrics via node-exporter
textfile collector (viberator_backup_*), alerts BackupFailed and
BackupStale (>36h); receiver stays null per Lu's decision.

First runs: snapshot 2871fedb (OpenBao step failed, snapshot save
to stdout unsupported; fixed to save in pod + cat), then 58a3f2e5
status=0 in 39s, 933 files, 5.592 GiB restore size. restic check
--read-data-subset=5%: no errors. Prometheus query
viberator_backup_success=1, both backup alerts loaded.

Restore test on a temporary Hetzner server (cpx62 hel1; smaller
types unavailable in EU / dedicated-core limit; SSH from the pilot
via a dedicated key in cloud-init): platform/backup/restore-test.sh
restored latest snapshot and verified PostgreSQL dump load
(databases keycloak/forgejo/openwebui/gateway/app_access_approval,
keycloak 101 tables), OpenBao raft snapshot restore + unseal with
the backed-up key (kv/platform 3 entries), Forgejo 4 git
repositories + 62 registry/package files, SeaweedFS tree, etcd
snapshot, Rancher tar, root secret files. Result PASS. Temporary
servers deleted and verified gone (two cpx62, ~0.43 EUR total).
Runbook: docs/backup-restore.md.

Known gaps: restore needs S3 keys + restic password kept outside
the pilot (Lu to store his copy); OpenBao unseal manual; file trees
copied live (DB dump/raft/etcd snapshots are the consistent core);
no full-platform rebuild test yet, component-level restore only.

## 2026-12-14 Documentation site (#18)

docs/admin-guide.md, docs/user-guide.md (Czech), docs/operator-guide.md
written and verified against live URLs (auth/chat/git/builder/grafana/
access-approval/rancher 200/302) and Keycloak realm state (groups
exist, no users yet). Published https://docs.vib.xmob.cz via
platform/bootstrap/24-docs-site.sh + platform/manifests/docs-site.yaml:
namespace docs (restricted PSS, default-deny), git-sync v4.4.0 pulls
l-ra/viberator main every 60 s through the egress proxy, pandoc 3.6.4
renders HTML, nginx-unprivileged 1.31.7 serves, two oauth2-proxy
v7.15.6 instances (ai-user/ai-builder/ai-platform-admin for /,
ai-platform-admin only for /admin/ with separate cookie/prefix),
Keycloak client docs-auth-proxy, secrets in OpenBao
kv/platform/docs-auth-proxy + host files /root/docs-auth-proxy-*,
Let's Encrypt via cert-manager. Push to main is live in ~2 minutes.

Verified end to end with throwaway Keycloak users (deleted after):
unauthenticated / and /admin/ 302 to Keycloak; ai-user
/user-guide.html 200 and /admin/ 403; ai-platform-admin
/admin/admin-guide.html 200. Note oauth2-proxy rejects unverified
e-mail, so bootstrap must set Email verified (admin guide updated).
First deploy needed docs namespace added to egress-proxy ingress and
ACME solver port 8089 allowed in the docs NetworkPolicy.

## 2026-12-18 Resume from pause snapshot + Rancher inotify fix

Server recreated from snapshot 469177912 (ccx33 hel1, IPv4
2.29.173.224, delete+rebuild protection on). OpenBao unsealed
manually per operator guide; ClusterSecretStore Valid.
Rancher (Docker) embedded k3s stalled after reboot with fsnotify
"too many open files" at fs.inotify.max_user_instances=128.
Fix, persisted on the host:

    printf "fs.inotify.max_user_instances=8192\nfs.inotify.max_user_watches=1048576\n" > /etc/sysctl.d/99-rancher.conf
    sysctl -p /etc/sysctl.d/99-rancher.conf
    docker restart rancher
    k3s kubectl -n cattle-system rollout restart deploy/cattle-cluster-agent

Verified: rancher.vib.xmob.cz 200, cattle-cluster-agent Running,
auth/git/chat/builder/access-approval/docs/grafana 200/302.
