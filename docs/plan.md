# Pilot plan by dependency

Order is driven by what each step needs from earlier steps, not by issue
number. Issue numbers refer to l-ra/viberator.

## Done

- #5 (mostly) VPS, k3s, Rancher in Docker, cluster import, domain + TLS.
  Remaining: Fleet GitRepo test, blocked on Forgejo (#8).
- #4 (mostly) repository bootstrap, AGENTS.md, install log. Remaining:
  ADR records for decisions already made.

## Phase 1 — foundations (parallel tracks)

Track A, risk first:
1. #3 Codex OAuth spike. No dependencies. Gates the gateway design (#9):
   CLIProxyAPI + agentgateway, or fallback LiteLLM / standard API key.
   Decision needed: whose ChatGPT account and plan.

Track B, cluster isolation:
2. #6 Namespaces, default-deny network policies, egress proxy allowlist,
   Pod Security Standards, gVisor runtime class. Needs only the cluster.
   Gates every component deployment after it.

Track C, data and secrets foundation (first half of #11):
3. CloudNativePG/PostgreSQL, SeaweedFS, OpenBao + External Secrets.
   Keycloak, Forgejo, Open WebUI and agentgateway all need a database
   and secret delivery; none should start with local throwaway storage.
   Decision needed: off-VPS backup target (second half of #11, backups
   and restore test, can finish later but before real users).

## Phase 2 — identity and git

4. #7 Keycloak. Needs #6 (namespace, policies), #11 (database), TLS
   (done). Realm, MFA for everyone, groups, OIDC clients. Gates SSO for
   Forgejo, Open WebUI, agentgateway admin and every published app.
5. #8 Forgejo + OCI registry + CI runner isolation + cosign. Needs #6,
   #11 (database, storage), #7 (OIDC). Gates Fleet GitOps, app
   repositories, image builds.
6. #5 remainder: Fleet GitRepo test bundle from Forgejo to the
   viberator-pilot cluster. Needs #8. Proves the publishing path early,
   before the template exists.

## Phase 3 — LLM access and chat

7. #9 agentgateway + CLIProxyAPI. Needs #3 (spike result), #6, #11
   (database), #7 (admin OIDC). Virtual keys, model allowlists, token
   budgets, logging levels. Gates Open WebUI and all agents.
8. #10 Open WebUI. Needs #7 (OIDC, group mapping), #9 (only LLM
   endpoint), #11 (PostgreSQL/pgvector, SeaweedFS files).

## Phase 4 — applications and agents

9. #12 App template and provisioning. Needs #8 (repos, CI, registry),
   Fleet (#5 remainder), #11 (per-app database role and bucket), #7
   (per-app OIDC client), #9 (per-app virtual key). Decision needed:
   confirm the one stack (proposed TypeScript/React/Fastify/PostgreSQL/S3).
10. #13 Agent definition, OpenCode adapter, builder agent. Needs #9
    (virtual key), #8 (agent definitions as code, workspace), #12
    (template the builder works within).
11. #14 First app: access approval. Needs #12 and #13 to be built the
    platform way, plus Keycloak Admin API, gateway key provisioning and
    Forgejo membership. This is the pilot success criterion.

## Phase 5 — proof

12. #15 Security acceptance tests and pilot evaluation. Needs everything
    above. Includes the backup restore test from #11.
13. #16 Post-pilot: Pi/Codex adapters, voice channel, Rancher migration
    to a management cluster.

## Critical path

#6 -> #11 (data) -> #7 -> #8 -> Fleet test -> #12 -> #13 -> #14 -> #15,
with #3 -> #9 feeding #12/#13 from the side. The spike is the only item
that can invalidate a design decision, so it runs first and in parallel.
