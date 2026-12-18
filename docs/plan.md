# Pilot plan by dependency

Order is driven by what each step needs from earlier steps, not by issue
number. Issue numbers refer to l-ra/viberator. This file is the source
of truth for current status (the dashboard reads it); GitHub issues are
updated in batches. Last updated 2026-12-19.

## Current status

- Server paused again 2026-12-19 at Lu's request ("zase ten server
  pauzni"): graceful shutdown, new pause snapshot 471011425
  (30.6 GB, available), server deleted, 0 servers in the project,
  hourly billing stopped. Delete protection is on for the new
  snapshot and for primary IPv4 2.29.173.224 (kept, auto_delete off).
  The older snapshot 469177912 (25.9 GB, also delete-protected) is
  kept for now; Lu decides whether to delete it. While paused only
  the snapshots, the IPv4 and Object Storage backups are billed.
  Resume recreates ccx33 hel1 from snapshot 471011425 on the same IP;
  OpenBao unseal stays manual after restart.

## Done

- #5 VPS, k3s, Rancher in Docker, cluster import, domain + TLS, Fleet
  GitRepo test from a private Forgejo repo (verified ConfigMap deployed
  into namespace apps).
- #3 Codex OAuth spike passed: device login approved by Lu (his ChatGPT
  Plus account, details stay out of the repo), CLIProxyAPI holds and
  refreshes the credential, chat completions through agentgateway with
  a virtual key verified (usage reported). Model names come from the
  upstream account catalog; unknown names return model_not_found.
- #6 Namespaces, default-deny network policies, squid egress proxy with
  domain allowlist, Pod Security Standards, gVisor RuntimeClass.
  Verified live from a sandbox pod. Note: kube-router policy sync for
  new pods lags ~15-30 s.
- #11 Data foundation + off-VPS backups: CloudNativePG/PostgreSQL
  18.7, SeaweedFS S3, OpenBao (raft, kv-v2) + External Secrets,
  ClusterSecretStore Valid. Since 2026-12-14: daily encrypted restic
  backup (0.20.0, 23-backups.sh) to Hetzner Object Storage (nbg1),
  7 daily / 4 weekly retention, metrics + BackupFailed/BackupStale
  alerts, restore test passed on a temporary Hetzner server
  (docs/backup-restore.md). OpenBao unseal after restart stays manual.
- #7 Keycloak 26.8.2 at https://auth.vib.xmob.cz, realm viberator,
  groups ai-platform-admin/ai-builder/ai-user, TOTP required for
  everyone, registration off.
- #8 Forgejo 17.0.3 at https://git.vib.xmob.cz, Keycloak OIDC, OCI
  registry, Actions runner in sandbox under gVisor (host executor,
  rootless buildah 1.42.2 + Trivy 0.77.0, ephemeral jobs, localhost
  seccomp profile), cosign keypair (public key in repo). Since
  2026-12-14 (phase 6 step 4): app images build and scan in CI, app
  repos in org ai-platform hold no secrets, release-signing repo alone
  holds the cosign key + ci-release token, pushes/signs after merge
  and opens a digest PR (ADR 0001).
- #9 agentgateway v1.6.0 standalone + CLIProxyAPI v8.1.25, virtual keys
  chat (2M tokens/day) and builder (5M/day), strict mode, 401 without
  key verified. Only the gateway namespace may egress to LLM providers.
  Since #14: config.storage.mode=hybrid and a bearer-token key-admin
  sidecar for per-user keys (admin API stays on pod loopback).
- #10 Open WebUI v0.14.0 at https://chat.vib.xmob.cz, Keycloak OIDC
  only (login form, password auth, user API keys and direct connections
  disabled), groups/roles from the groups claim, sole LLM endpoint is
  agentgateway, PostgreSQL/pgvector backend.
- #12 App template and provisioning: templates/app (TypeScript,
  React + Vite, Fastify, PostgreSQL, S3, OIDC; stack confirmed by Lu),
  Helm chart, CI with template-rule checks; provisioning script creates
  DB role/db, S3 bucket, Keycloak client + app-<name>-user/admin
  groups, Forgejo repo, OpenBao secret + ExternalSecret; deploy via
  Fleet GitRepo by image digest. Since 2026-12-14 (phase 6 step 2):
  per-app S3 identity (own key, own bucket only, via weed shell
  s3.configure) instead of SeaweedFS admin creds, and image pull via
  dedicated non-admin registry-pull user with a read:package-only token
  (18-registry-pull.sh) instead of Forgejo admin in the pull secret.
- #13 Builder agent: OpenCode serve in namespace agents under gVisor,
  managed config pinning the provider to agentgateway with the builder
  virtual key, https://builder.vib.xmob.cz behind an OIDC proxy
  (oauth2-proxy v7.15.6 + nginx auth-injector sidecar, 2026-12-14):
  Keycloak login, only ai-builder/ai-platform-admin, OpenCode server
  password injected server-side from OpenBao, builder pod reachable
  only from the proxy pod.
- #14 First app access-approval live at
  https://access-approval.vib.xmob.cz, deployed by Fleet, image
  cosign-signed and verified, admin endpoints require the
  app-access-approval-admin group. Provisioning on approve wired
  2026-12-14 (v0.2.0): Keycloak account + role groups, per-user gateway
  virtual key with daily budget via key-admin sidecar, Forgejo
  OIDC-linked user + ai-platform team membership; reject creates
  nothing; revoke/expiry deprovisions; full audit in the app.
  Least-privilege service accounts via 17-provisioning.sh, secrets via
  OpenBao/External Secrets. E2E verified (approve/reject/revoke/
  expiry/audit), test data cleaned. Pilot success criterion (platform
  runs + first app created) is met.
- #15 Security acceptance tests and pilot evaluation
  (docs/pilot-evaluation.md, 2026-12-14): egress/isolation, identity,
  gateway budgets, publishing, data isolation, access process E2E and
  availability all PASS. Four latent findings fixed and re-tested:
  Forgejo local password sign-in form disabled (OIDC only), Open WebUI
  groups scope removed (chat login was broken with invalid_scope),
  chat default role pending + seeded break-glass admin (no-group
  account previously got full access, first login would have become
  admin), BYPASS_MODEL_ACCESS_CONTROL so user-role accounts see
  gateway models. Backup/restore test excluded: backups postponed,
  open in #11, do not block #15. Pilot success criterion (platform
  runs + first app) met.
- #15/#6 Kyverno admission (phase 6 step 5, 2026-12-14): Kyverno
  v1.19.2 (chart 3.9.2, 21-kyverno.sh) enforcing ClusterPolicies on
  apps/preview/sandbox/agents only (platform namespaces outside the
  webhook selector and the policy matches): app images only from
  git.vib.xmob.cz/ai-platform by digest with a valid platform cosign
  signature, gVisor required in sandbox/agents/preview, no
  service-account token automount; PSS restricted stays with built-in
  Pod Security Admission. Release signing switched to classic cosign
  .sig tags (Kyverno ClusterPolicy verifier cannot see v3 bundles on
  Forgejo). Audit-first rollout, then Enforce, 13 admission cases
  verified. Migrate policies to CEL types before Kyverno 1.20.

- #4 ADR records (phase 6 step 6, 2026-12-14): docs/adr/ 0001-0011
  with index README — identity, gateway, Codex OAuth, k3s/Rancher/
  Fleet, Forgejo, chat/builder, app stack, isolation, data/secrets,
  agent layer phasing. Repo bootstrap was already done; #4 closed.
- #17 Observability base (phase 6 step 7, 2026-12-14): Prometheus
  v3.13.7 LTS (7-day retention) + Alertmanager + kube-state-metrics +
  node-exporter + blackbox probes (47/47 targets up, 19/19 component
  probes green), Grafana 13.4.0 at https://grafana.vib.xmob.cz behind
  Keycloak OIDC (ai-platform-admin only, verified with throwaway
  users) with a provisioned platform-health dashboard (component
  up/down, node/pod CPU/RAM, restarts, gateway requests and tokens
  per key via a read-only PostgreSQL view), Loki 3.7.11 + Alloy
  platform-namespace logs with 7-day retention, alert rules
  (component down > 5 min, node disk > 85 %, memory, crash loops,
  unavailable replicas) into Alertmanager with no external
  notification channel yet (decision for Lu). ADR 0012. Observed
  stack cost ~80m CPU / ~0.5 GiB RAM.

- #18 Documentation (2026-12-14): admin/user (Czech)/operator guides
  in docs/, published at https://docs.vib.xmob.cz behind Keycloak
  (ai-user+; /admin/ ai-platform-admin only), git-sync + pandoc,
  auto-updates from main; AGENTS.md requires guide updates in the
  same commit as behaviour changes.

## Phase 6 — hardening and pilot gaps

Remaining known gaps from the install log, roughly in dependency order:

1. (done 2026-12-14) #11 remainder: off-VPS backups and restore test,
   see Done section. Remaining before real users: bootstrap admin,
   data classification/retention, Fleet read-only git identity.

## Phase 7 — proof

6. #15 Security acceptance tests and pilot evaluation, completed:
   egress and isolation tests, budget behaviour, approval flow end to
   end, backup restore test (once backups land).
7. #16 Post-pilot: Pi/Codex adapters, voice channel, Rancher migration
    to a management cluster.

## Decisions

- Spike account: resolved 2026-12-14, Lu's ChatGPT Plus with his help
  at login; spike passed, CLIProxyAPI + agentgateway confirmed.
- App stack: confirmed 2026-12-14 (TypeScript, React + Vite, Fastify,
  PostgreSQL, S3/SeaweedFS, OIDC via Keycloak).
- Off-VPS backups: decided by Lu 2026-12-14 — Hetzner Object Storage
  (bucket in nbg1, keys in /root/backup-s3.env), restic encrypted,
  daily, 7 daily / 4 weekly. Restic password in
  /root/restic-password + OpenBao kv/platform/restic; Lu should keep
  his own copy (restore needs S3 keys + restic password).
- Alert notifications: decided by Lu 2026-12-14 — alerts are not sent
  anywhere for now, Grafana visibility is enough for the pilot;
  Alertmanager receiver stays explicitly null.
- Still open: Keycloak realm details beyond the pilot realm, password
  policy tuning, group-to-role mapping in components, data
  classification and prompt-log retention, when to add workload
  clusters, monthly LLM budget cap, who operates/upgrades the platform.

## Critical path

Original critical path #6 -> #11 (data) -> #7 -> #8 -> Fleet test ->
#12 -> #13 -> #14 -> #15 is complete, with #3 -> #9 fed in from the
side. Pilot evaluation done (docs/pilot-evaluation.md), backups +
restore test done (#11). Remaining before real users: bootstrap
admin and retention decisions; post-pilot: #16.
