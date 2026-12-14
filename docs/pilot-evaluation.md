# Pilot evaluation — security acceptance tests (#15)

Date: 2026-12-14. Scope: phase 7 proof. Backup/restore test excluded —
off-VPS backups were postponed by Lu and remain open in #11; they do not
block #15.

## Success criterion

Pilot success = platform runs + first app created. **Met.**

- All platform hostnames answer (auth/git/chat/builder/access-approval/
  grafana/rancher, https 200/302), 48 pods Running/Completed, 19/19
  blackbox probes green, no firing alerts.
- First app access-approval is live, deployed by Fleet from a
  cosign-signed image digest, and provisions/revokes real access
  (Keycloak account + groups, per-user gateway key, Forgejo membership)
  with a full audit trail.

## Acceptance tests

All tests were run live on 2026-12-14 against the pilot cluster, using
throwaway pods/users/keys that were deleted afterwards. Four findings
were fixed during the run (see below) and re-tested.

### 1. Egress and isolation — PASS

| Check | Result |
| --- | --- |
| Sandbox pod direct https://github.com | blocked (timeout) |
| Sandbox via egress proxy, allowlisted github.com | 200 |
| Sandbox via proxy, non-allowlisted example.com | denied |
| Metadata endpoint 169.254.169.254 from sandbox and apps pods | blocked |
| Kubernetes API 10.43.0.1:443 from sandbox and apps pods | blocked |
| SA token in sandbox/apps pods | absent (automount off) |
| Sandbox kernel | gVisor (4.19.0-gvisor) |
| Apps pod → cliproxy:8317, gateway admin :15000, Keycloak mgmt :9000, OpenBao :8200, Prometheus/Grafana, builder :4096 | all blocked |
| Apps pod → gateway :4000 without key | reachable, 401 (by design) |
| Apps pod → key-admin :15001 | reachable (by design, access-approval only, bearer token required) |
| Sandbox → cliproxy, Prometheus | blocked |

### 2. Identity — PASS (after fixes)

| Check | Result |
| --- | --- |
| Keycloak registration | off (`registrationAllowed=false`) |
| MFA | CONFIGURE_TOTP enabled + default required action |
| Direct grants on platform OIDC clients | none (built-in admin-cli excluded) |
| Open WebUI password login | signin endpoint 403, login form off |
| Forgejo local password form | **was present — fixed** (`ENABLE_INTERNAL_SIGNIN=false`), now OIDC only; platform-admin API/basic-auth break-glass still 200 |
| Grafana login form | disabled (`disableLoginForm:true`), OIDC only |
| Builder unauthenticated | 302 to Keycloak, API 401 |
| No-group user → Grafana | denied (back to /login, /api/user 401) |
| No-group user → builder | 403 after Keycloak login |
| No-group user → chat | role `pending`, /api/models 401 (**was broken — fixed**, see findings) |
| No-group user → app admin API | 403 "group app-access-approval-admin required"; no token 401 |
| ai-user → chat (positive control) | role `user`, gateway models listed |

### 3. Gateway, keys, budgets — PASS

| Check | Result |
| --- | --- |
| No key / bad key | 401 |
| Temporary key, 10 tokens/day budget, valid request | 200, usage 16 tokens |
| Next request after budget exhausted | 429 `budget_exceeded` (Block) |
| Unknown model | 400 `model_not_found` |
| Key deleted (revoke) | subsequent requests 401 |
| Usage visibility | per-key rows in the Grafana PostgreSQL view `observability_gateway_usage` (test key: 3 requests, 16 tokens) |

Production chat/builder keys were not touched; the budget test used a
throwaway `user-accept-test` key, deleted afterwards.

### 4. Publishing — PASS

| Check | Result |
| --- | --- |
| App repo Actions secrets | empty (PR jobs get no secrets, no signing key) |
| Signing secrets location | only in platform-admin/release-signing (COSIGN_KEY, COSIGN_PASSWORD, RELEASE_TOKEN) |
| Branch protection | required check `ci / build (pull_request)`, required_approvals 0 (known gap) |
| CI runs | latest PR run #36 and main run #30 success (build + Trivy in sandbox) |
| Trivy gate config | `--severity CRITICAL,HIGH --ignore-unfixed --exit-code 1` in template workflow |
| Runner pod | gVisor, no SA token |
| Kyverno: unsigned foreign image in apps | denied at admission |
| Kyverno: tag-only platform image | denied (signature/digest policy) |
| Kyverno: signed digest image | admitted, pod Ready |
| cosign verify of deployed digest | passes with platform/cosign.pub |

### 5. Data isolation — PASS

| Check | Result |
| --- | --- |
| Per-app DB role → own database | works |
| Per-app DB role → keycloak database tables | permission denied |
| Per-app S3 key → own bucket | 200 |
| Per-app S3 key → foreign bucket list/put | 403 AccessDenied |
| Per-app S3 key → create bucket | 403 |
| Registry pull token → manifest pull | 200 |
| Registry pull token → blob upload / manifest PUT | 401 |

### 6. Access process end to end — PASS

Full cycle re-run with throwaway accounts: request created → approved by
a throwaway app admin → Keycloak account enabled with ai-user group and
UPDATE_PASSWORD + CONFIGURE_TOTP required actions, per-user gateway key
created (500k tokens/day budget), Forgejo user created → revoked →
account disabled, groups removed, gateway key deleted, Forgejo team
membership removed. Audit trail complete (14 entries: request.created
through request.revoked). All test data deleted afterwards; the
pre-existing pending test@example.com request was left untouched.
Temporary direct-grant enablement on the app OIDC client (test harness
only) was restored to off and verified.

### 7. Availability — PASS

All 7 hostnames 200/302, 48 pods Running/Completed (0 otherwise),
19/19 probes green, 0 firing alerts, Grafana dashboard
`viberator-pilot` present, all three datasources (Prometheus, Loki,
gateway-usage PostgreSQL) healthy.

## Findings fixed during acceptance

1. **Forgejo local password sign-in form was enabled.** Anyone with a
   local Forgejo password could bypass Keycloak/MFA. Fixed with
   `FORGEJO__service__ENABLE_INTERNAL_SIGNIN=false` (manifest + live);
   OIDC only, platform-admin remains API/basic-auth break-glass.
2. **Chat login was broken for everyone.** Open WebUI requested the
   `groups` scope, which Keycloak rejects (`invalid_scope`). Removed
   from OAUTH_SCOPES; the groups claim comes from the client mapper.
3. **Chat authorization was unsafe.** `DEFAULT_USER_ROLE=user` meant a
   Keycloak account without any platform group got full chat access,
   and the first account to log in would have become admin regardless
   of groups. Fixed: default role `pending` (env + persisted DB config
   `ui.default_user_role`), seeded break-glass admin
   platform-admin@vib.xmob.cz via WEBUI_ADMIN_* (password in
   /root/open-webui-admin-password, password auth stays disabled).
4. **Chat users saw no models.** Model access grants hid all gateway
   models from user-role accounts. Fixed with
   `BYPASS_MODEL_ACCESS_CONTROL=true` — the gateway (per-key
   allowedModels/budgets) is the model filter; pending role stays
   blocked.

All four were latent because no real user had logged in yet. Lesson:
component-level health checks are not a substitute for a real
end-to-end login per role.

## Known gaps and risks

- **Backups postponed (#11).** No off-VPS backup, no restore test.
  Single VPS, single replicas, local-path storage: host loss = pilot
  loss. Must land before real users/data.
- **OpenBao manual unseal** after restart; unseal keys/root token only
  on the host (/root/openbao-init.json).
- **Fleet git secret** still uses Forgejo admin basic auth for cloning
  app repos; a read:repository service identity is a hardening step.
- **required_approvals 0** on app repos until the builder agent has its
  own Forgejo identity; digest-PR merge is the current gate.
- **One shared builder** OpenCode instance/workspace for all builders;
  per-user instances are a later step.
- **No real user yet.** Bootstrap admin is manual; nobody has completed
  the full onboarding (temporary password + TOTP) as a real person.
  Credential delivery has no SMTP — admin hands over secrets once.
- **Provisioner privilege residuals:** Keycloak access-provisioner
  manage-users can assign any group (app only assigns validated role
  groups); Forgejo access-provisioner is site admin with a scoped
  token. Fine-grained permissions are a later step.
- **Retention undecided:** 7-day metrics/logs, gateway request_logs
  grow unbounded, app/agent logs not collected (data classification).
- **Shared ChatGPT subscription** behind the gateway is a terms and
  rate-limit risk; a standard API key or per-user credentials are the
  fallback.
- **Kyverno 1.19** ClusterPolicies must migrate to CEL types before
  upgrading past 1.19.
- Rancher in Docker on the same host (dev/test grade, same fate) —
  migration to a management cluster is post-pilot (#16).

Decided, not a gap: **alert notifications** — Lu decided 2026-12-14
that alerts are not sent anywhere for now; Grafana/Alertmanager
visibility is enough for the pilot. The Alertmanager receiver stays
explicitly null.

## Recommended next steps

Before real users:

1. Off-VPS backups + restore test (#11), including OpenBao unseal
   procedure and Rancher data volume.
2. Bootstrap the first real admin (Lu) through the access-approval
   flow; decide credential delivery (SMTP or manual handover).
3. Fleet read-only git identity; raise required_approvals once the
   builder has its own Forgejo identity.
4. Decide data classification, prompt-log and request_logs retention.
5. Per-role login smoke test as a repeatable script (the acceptance
   harness pattern), run after component upgrades.

Before scaling to hundreds:

1. Rancher to a separate management cluster; workload clusters by
   environment/security-zone labels (#16).
2. Per-user builder instances; Pi/Codex adapters and voice channel
   (#16).
3. HA for data layer (PostgreSQL, SeaweedFS, OpenBao auto-unseal),
   gateway replicas with budget behaviour verified.
4. LLM access on a standard API key / contract instead of a shared
   subscription; monthly budget cap decision.
5. Kyverno CEL policy migration; component upgrade cadence and
   ownership (who operates the platform).
