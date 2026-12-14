# ADR 0007: Open WebUI for chat, OpenCode as the builder agent

Date: 2026-12-14. Status: accepted (pilot). Issues #10, #13.

## Context

Users need chat against the gateway, and a coding agent that builds
apps inside the template while business users talk to it and approve
publishing. LibreChat (chat) and OpenHands (coding) were the initial
candidates and were replaced: the requirements were no MongoDB for
chat and unrestricted open source for the coding agent.

## Decision

- Open WebUI v0.14.0 at https://chat.vib.xmob.cz on
  PostgreSQL/pgvector. Keycloak OIDC only: login form, password auth,
  user API keys and direct connections disabled; groups/roles from
  the groups claim; sole LLM endpoint is agentgateway with the `chat`
  virtual key. (License is BSD-3 plus a branding clause above 50
  users; features are not paywalled. AnythingLLM is the MIT fallback
  but lacks documented OIDC.)
- OpenCode (MIT, no paid edition or feature limits) runs as the
  builder agent: `serve` in namespace agents under gVisor, managed
  config pinning the provider to agentgateway with the `builder`
  virtual key. It has no multi-user SSO, so it sits behind an OIDC
  proxy (Keycloak login, only ai-builder/ai-platform-admin, server
  password injected server-side); one shared instance/workspace in
  the pilot, per-user instances later.
- The builder agent does the coding within the app template; the
  OpenCode web UI is the developer view into its session. Publishing
  still goes through PR review and the digest-PR merge (ADR 0001).

## Consequences

- Chat and builder can only reach models through the gateway, so
  budgets and revocation apply uniformly.
- The shared builder instance means builders share a workspace and
  session in the pilot; isolation between builders is a later step.
- Open WebUI's branding clause needs revisiting before passing 50
  users.
