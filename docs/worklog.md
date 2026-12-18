# Worklog

Chronological log of implementation work. Every working session appends
an entry: what was done, commits, verification, open questions.

## 2026-12-14 Automatic commit/push enabled

- Deploy key `muse-viberator-deploy` added by Lu to the repository with
  write access; Muse clones and pushes directly via git/SSH, no per-push
  approval. The key is scoped to this repository only.
- Working copy: `~/workspace/ai-internal-platform/gitrepo` on Muse's VM.
- Conventions: commit after each verified step, push immediately, update
  docs/install-log.md and this worklog in the same commit, update the
  relevant GitHub issue.

## 2026-12-14 #6 isolation foundation

Namespaces/PSS/quotas, default-deny network policies, squid egress proxy
with domain allowlist, Helm v3.22.2, gVisor runsc release-20261207.3 +
RuntimeClass. Verified live from a sandbox pod (direct egress blocked,
proxy allowlist works, gVisor kernel). Commits fc75b51..9806355.

## 2026-12-14 Decisions from Lu

- Codex OAuth spike (#3) will use Lu's ChatGPT Plus account; Lu will
  help with the interactive login when the spike runs. Details stay out
  of the repository.
- Off-VPS backups (#11 second half) postponed for now.
- App stack confirmed: TypeScript, React + Vite, Fastify, PostgreSQL,
  S3 (SeaweedFS), OIDC via Keycloak.

## 2026-12-14 #11 data foundation

CNPG/PostgreSQL 18.7, SeaweedFS S3, OpenBao (raft, unsealed, kv-v2,
k8s auth), External Secrets + ClusterSecretStore Valid. Lu decisions
noted: spike uses his ChatGPT Plus with his help at login, backups
deferred, app stack confirmed TS/React+Vite/Fastify/PostgreSQL/S3/OIDC.

## 2026-12-14 #7 Keycloak

auth.vib.xmob.cz, realm viberator, groups, mandatory TOTP. Verified
OIDC discovery.

## 2026-12-14 #8 Forgejo

git.vib.xmob.cz, Keycloak OIDC, registry+Actions on, runner pilot-sandbox
idle in sandbox/gVisor, cosign keypair (public in repo).

## 2026-12-14 Fleet test

GitRepo from Forgejo deployed test ConfigMap to apps namespace. #5 done.

## 2026-12-14 Gateway up, spike waiting on Lu

agentgateway + CLIProxyAPI running, virtual keys issued. Spike #3 needs
Lu: approve Codex device-login code with his ChatGPT Plus account.

## 2026-12-14 Chat up

Open WebUI live at chat.vib.xmob.cz (OIDC only). Models appear after
spike login. Next: #12 app template + provisioning.

## 2026-12-14 First app live

access-approval deployed via Fleet, health ok, test request pending.
Pilot success criterion (platform runs + first app created) met except
LLM path pending spike login. Next: #13 builder agent, #15 tests.

## 2026-12-14 Builder up, pilot check

All components running. Remaining blocker for LLM path: Codex device
login approval by Lu. Then verify chat/builder model calls, budgets.

## 2026-12-14 Codex OAuth spike done (#3)

Device login approved by Lu; credentials stored on the cliproxy-auth
PVC. After a cliproxy restart the auth entry loaded (1 client) and
chat completions through agentgateway with the chat virtual key
returned successfully (gpt-6-sol, gpt-5.6-sol; usage reported).
Note: model names come from the upstream account catalog, not the
agentgateway catalog expansion; unknown names return model_not_found.

## 2026-12-14 Plan/status sync

docs/plan.md rewritten to actual state (phases 1-4 done, gaps as
phase 6, proof as phase 7); it had not been updated during
implementation, so the dashboard showed stale status. AGENTS.md now
requires updating plan.md in the same commit as worklog/install log.
GitHub issues still all open; to be updated in a batch with Lu.

## 2026-12-14 Issues without per-write approval

Lu provided a scoped issues-only token (stored in Muse's Secure
Vault, not in this repo). Issue status updates now happen in the
same step as plan.md, no batching for approval. AGENTS.md updated.

## 2026-12-14 #14 provisioning on approve (phase 6 step 1)

Wired provisioning into access-approval v0.2.0: approve creates Keycloak
account + role groups, per-user gateway virtual key with daily budget,
Forgejo OIDC-linked user + ai-platform team membership; reject creates
nothing; revoke/expiry deprovisions all of it; every step audited in the
app (audit_log + admin UI). agentgateway keys are dynamic after all:
config.storage.mode=hybrid + config-resource admin API, but that API is
unauthenticated loopback only, so a bearer-token key-admin sidecar in
the gateway pod exposes just per-user key CRUD (NetworkPolicy: only the
access-approval pod). Service accounts via new 17-provisioning.sh
(Keycloak access-provisioner with manage-users/view-users/query-* +
kc-admin-api scope, Forgejo scoped token + ai-platform org/teams),
secrets through OpenBao/External Secrets. Image built on host (runner
still has no Docker backend), cosign-signed, Fleet-deployed by digest.
E2E with throwaway admin: approve/reject/revoke/expiry/audit all pass,
test data cleaned up. Details in docs/install-log.md.

## 2026-12-14 Per-app S3 identity + registry pull token (#12, phase 6 step 2)

Apps no longer hold SeaweedFS admin creds: 14-provision-app.sh creates a
per-app SeaweedFS identity (weed shell s3.configure, dynamic config in the
filer, Read/Write/List/Tagging on the own bucket only) and merges the
OpenBao bundle instead of overwriting it. access-approval migrated and
restarted healthy; foreign-bucket access with the per-app key is 403.
Image pull no longer uses Forgejo admin: dedicated non-admin user
registry-pull with a read:package-only token (18-registry-pull.sh), read
collaborator on app repos (packages are linked to the private repo), pull
secret in apps+preview; push/git/API with the token fail, kubelet pull
with imagePullPolicy=Always verified. Throwaway app identity-test
provisioned and fully cleaned up. Details in docs/install-log.md.

## 2026-12-14 OIDC proxy in front of builder (#13, phase 6 step 3)

Builder UI is no longer protected only by the shared server password:
oauth2-proxy v7.15.6 + nginx auth-injector sidecar in namespace
agents, Keycloak login, only ai-builder/ai-platform-admin, server
password injected server-side from OpenBao/External Secrets (users
never type it; sidecar needed because OpenCode checks the basic-auth
username and oauth2-proxy would send the Keycloak subject). Builder
pod reachable only from the proxy pod; agents namespace lost its
blanket intra-namespace allowances. E2E with throwaway users:
unauth 302 to Keycloak, ai-builder 200 + /api/config 200 + SSE
streaming, ai-user 403, direct service access from apps/agents
refused, test users deleted. #13 criteria complete. Details in
docs/install-log.md.

## 2026-12-14 CI build in sandbox + Trivy + release signing (#8, phase 6 step 4)

App images no longer build on the host: the sandbox runner (gVisor,
restricted PSS, localhost seccomp profile) runs rootless buildah
1.42.2; template CI builds and Trivy-scans (fails on fixable
CRITICAL/HIGH) on PRs and, after merge to protected main, uploads the
image tar. App repos hold no secrets (same-repo PRs can read them -
verified); the cosign key and ci-release machine token live only in
the separate release-signing repo, which pushes, signs and opens a
digest PR. App repos moved to org ai-platform (Forgejo package push
needs org team package write). E2E: access-approval built/scanned in
CI, signed, digest PR merged, Fleet deployed
ai-platform/access-approval@sha256:f9ec90c3..., health 200, cosign
verify passes. ADR 0001; details in docs/install-log.md.

## 2026-12-14 Kyverno admission policies (#15, phase 6 step 5)

Kyverno v1.19.2 (chart 3.9.2, 21-kyverno.sh) enforcing ClusterPolicies
on the workload namespaces only (webhook selector + policy matches;
platform namespaces excluded): apps/preview images only from
git.vib.xmob.cz/ai-platform by digest with a valid platform cosign
signature, gVisor required in sandbox/agents/preview, no
service-account token automount. PSS restricted stays with built-in
Pod Security Admission, not duplicated. builder-auth-proxy moved
under gVisor so agents needs no exception. Key finding: Kyverno's
ClusterPolicy verifier cannot see cosign v3 bundle signatures on
Forgejo (no referrers API), so release signing switched to the
classic .sig tag format (sign.sh updated + synced, deployed
access-approval digest re-signed once from the host). Audit-first
rollout, then Enforce; 13 admission test cases pass (signed admitted,
unsigned/foreign/tag-only/no-gVisor denied), all platform pods and
hostnames healthy, test artifacts cleaned. Details in
docs/install-log.md.

## 2026-12-14 ADR records (#4, phase 6 step 6)

Wrote docs/adr/0002-0011 plus index README, in the ADR 0001 format
(context, decision, consequences), grounded in plan/worklog/install
log: Keycloak OIDC identity, agentgateway standalone (+ Bifrost
fallback), Codex OAuth via CLIProxyAPI, k3s + Rancher in Docker +
Fleet, Forgejo git/issues/CI/registry, Open WebUI + OpenCode builder,
single app stack template, workload isolation (default-deny, egress
allowlist, gVisor, Kyverno), data/secrets (CNPG, SeaweedFS, OpenBao),
agent runtime layer phasing. No secrets or account details; the spike
account is described only in general terms. Repo bootstrap was
already complete, so #4 closed with this step. Remaining phase 6:
observability, off-VPS backups (postponed).

## 2026-12-14 Observability base (#17, phase 6 step 7)

Light hand-rolled stack instead of kube-prometheus-stack
(22-observability.sh, configs in platform/observability/, ADR 0012):
Prometheus v3.13.7 LTS with 7-day/8 GB retention scraping itself,
Alertmanager, kube-state-metrics, node-exporter, blackbox-exporter,
Grafana, Loki, Alloy, agentgateway :15020 stats, platform pod metrics
ports via Kubernetes discovery, and kubelet cAdvisor (CPU/RAM series
only) through the API-server proxy; blackbox probes cover all public
hostnames and in-cluster component health (agentgateway must answer
401 without a key). Grafana 13.4.0 at https://grafana.vib.xmob.cz,
Keycloak OIDC only, ai-platform-admin group enforced (strict role
mapping + allowed groups, login form off, local admin break-glass);
provisioned dashboard shows component up/down, node/pod CPU/RAM,
restarts, gateway requests by status and tokens/requests per key
from a read-only PostgreSQL view over request_logs (grafana_ro cannot
read payloads or budget_usage). Loki 3.7.11 single-binary + Alloy
v1.22.0 collect platform-namespace logs through the Kubernetes API
(namespaced pods/log Roles, no hostPath), 7-day compactor retention;
app/agent logs excluded pending data classification. Alert rules:
component down > 5 min, scrape target down, node disk > 85 %, memory
> 90 %, crash loops, unavailable replicas; Alertmanager receiver is
explicitly null — no external notification channel in the pilot,
decision for Lu. node-exporter sits alone in observability-system
(PSS privileged) because baseline forbids its read-only hostPath;
everything else restricted-clean in observability. Verified: 47/47
scrape targets up, 19/19 probes green, Grafana OIDC E2E with
throwaway ai-platform-admin (Admin role, dashboard/datasources query
real data) and ai-user (denied), test users deleted from Keycloak and
Grafana, Loki labels/logs queryable for 13 platform namespaces,
alert rules evaluating (pending observed during Grafana rollout),
internal observability services unreachable from sandbox, all 45 pods
Running, all hostnames 200/302. Stack cost ~80m CPU / ~0.5 GiB RAM;
node 15 % CPU / 44 % RAM. Details in docs/install-log.md.

## 2026-12-14 Security acceptance tests + pilot evaluation (#15, phase 7)

Ran the full acceptance suite live (docs/pilot-evaluation.md):
egress/isolation (sandbox direct internet blocked, proxy allowlist
only, metadata/Kubernetes API unreachable, no SA tokens, apps pod
cannot reach cliproxy/gateway-admin/Keycloak-mgmt/OpenBao/
observability/builder), identity (registration off, TOTP required,
no direct grants, no-group user denied in Grafana/builder/chat/app
admin), gateway (401 without/with bad key, 10-token budget key
blocked with 429 budget_exceeded after exhaustion, unknown model
400 model_not_found, revoked key 401, usage in Grafana view),
publishing (app repo no Actions secrets, signing secrets only in
release-signing, Trivy gate config + successful CI runs, Kyverno
denies unsigned/tag-only and admits signed digest, cosign verify
passes), data isolation (per-app DB role permission denied on
foreign DB, per-app S3 key 403 on foreign bucket and bucket
creation, registry pull token push 401), access process E2E
(request -> approve -> account/groups/key/Forgejo -> revoke -> all
gone, 14-entry audit), availability (7 hostnames 200/302, 48 pods
Running, 19/19 probes, 0 firing alerts, Grafana datasources
healthy). All test pods/users/keys deleted; production keys
untouched. Backup/restore test excluded: backups postponed by Lu,
open in #11, do not block #15. Pilot success criterion (platform
runs + first app) met; #15 closed.

Four latent findings fixed during the run (all because no real user
had logged in yet): Forgejo local password sign-in form was enabled
(now ENABLE_INTERNAL_SIGNIN=false, OIDC only, platform-admin
API/basic-auth break-glass); Open WebUI requested the groups scope
Keycloak rejects, so chat login was broken for everyone (scope
removed, claim comes from the mapper); chat DEFAULT_USER_ROLE=user
gave no-group accounts full access and the first login would have
become admin (now pending in env + persisted DB config, seeded
break-glass admin platform-admin@vib.xmob.cz via WEBUI_ADMIN_*,
password /root/open-webui-admin-password, password auth stays off);
user-role chat accounts saw no models (BYPASS_MODEL_ACCESS_CONTROL=
true, gateway is the model filter). Manifests/scripts updated in
the same commit; details in docs/install-log.md.

Alert notifications decided by Lu 2026-12-14: alerts are not sent
anywhere for now, Grafana visibility is enough for the pilot;
Alertmanager receiver stays explicitly null. This closes the open
notification-channel decision from #17.

## 2026-12-14 Backups + restore test done (#11)

Lu placed Hetzner Object Storage credentials in
/root/backup-s3.env. Daily encrypted restic backup to the nbg1
bucket is live (timer, 7d/4w retention, metrics + alerts), first
successful snapshot 58a3f2e5 (5.592 GiB), restic check clean.
Restore test on a temporary Hetzner server passed all checks
(PostgreSQL load, OpenBao unseal, Forgejo repos/registry, secret
files); temp servers deleted. Runbook docs/backup-restore.md.
Open: Lu keeps his own copy of restic password + S3 keys.

## 2026-12-14 Documentation guides + docs site (#18)

Admin, user (Czech) and operator guides written from the live
platform and bootstrap scripts; realm viberator verified to have
groups but no users yet, so first-admin bootstrap is documented
step by step. Docs published at https://docs.vib.xmob.cz behind
Keycloak (ai-user+; /admin/ ai-platform-admin only), git-sync from
this repo + pandoc render, auto-updates from main. AGENTS.md:
behaviour changes update the affected guide in the same commit.

## 2026-12-18 Pilot resumed from pause snapshot

At Lu's request the server was recreated from snapshot 469177912
(ccx33 hel1, same IPv4 2.29.173.224, firewall unchanged,
delete+rebuild protection re-enabled; ~0.228 EUR/h while it exists).
k3s/Docker came up, OpenBao was sealed as expected and unsealed
manually with the host-stored key (value never printed),
ClusterSecretStore back to Valid. Rancher initially returned 502:
its embedded k3s stalled with "too many open files" (fsnotify) at the
default fs.inotify.max_user_instances=128; raised to 8192 and
max_user_watches to 1048576, persisted in /etc/sysctl.d/99-rancher.conf,
Rancher container restarted, cattle-cluster-agent rollout-restarted.
Verified from the host: auth 302, git 200, chat 200, builder 302,
access-approval 200, docs 302, rancher 200, grafana 302; pods
Running/Completed. scripts/hetzner-state.json updated to the new
server id with snapshot_id 469177912.

## 2026-12-19 Pilot paused again

At Lu's request the server was paused again: graceful shutdown,
new pause snapshot 471011425 (30.6 GB, available, labels
project=viberator/role=pause), server delete+rebuild protection
disabled, server deleted, verified 0 servers in the project.
Delete protection enabled and verified on the new snapshot and on
primary IPv4 2.29.173.224 (auto_delete off, unassigned). The older
snapshot 469177912 (25.9 GB, delete-protected) is kept pending Lu's
decision. Hourly billing stopped; only snapshots, IPv4 and Object
Storage backups remain billed. scripts/hetzner-state.json updated
(server_id null, snapshot_id 471011425, state paused).
