# ADR 0003: agentgateway standalone as the only LLM entry point

Date: 2026-12-14. Status: accepted (pilot). Issue #9.

## Context

LLM access must be strictly controlled: provider credentials exist
only in the gateway layer (AGENTS.md), users and apps get virtual
keys with limits, and nothing else may reach LLM providers. LiteLLM
was the initial candidate; agentgateway was chosen instead, with
Bifrost recorded as the fallback if agentgateway fails pilot
acceptance tests. Per-key USD/token budgets and allowed models are
available in agentgateway standalone mode, so it runs standalone
rather than as a Kubernetes Gateway API controller.

## Decision

- agentgateway v1.6.0 as a standalone Deployment in namespace
  gateway, PostgreSQL database `gateway` for budgets/logs, strict
  apiKey mode: no key, no request (401 verified).
- Virtual keys per consumer with daily token budgets: shared `chat`
  (2M tokens/day) and `builder` (5M/day) keys from files, plus
  per-user keys `user-<username>` issued on access approval
  (ai-user 500k, ai-builder 2M, block on exceed) and deleted on
  revoke/expiry.
- Only the gateway namespace may egress to LLM providers; chat,
  builder and apps talk only to agentgateway.
- The config-resource admin API is unauthenticated and loopback-only,
  so it is never exposed: a bearer-token key-admin sidecar in the
  gateway pod exposes only per-user key CRUD (name pattern enforced,
  budget capped), reachable only from the access-approval pod.
  `config.storage.mode=hybrid` makes API-created keys persistent.

## Consequences

- Provider credentials and budget enforcement live in one auditable
  place; rotating or revoking a virtual key does not touch users'
  other access.
- Known caveats from the evaluation: USD budgets are standalone-only,
  charging happens after the response, and models missing from the
  price catalog charge zero USD; token budgets are the pilot's
  enforced limit.
- The key-admin sidecar is platform-maintained glue around an
  unauthenticated admin API; it must stay loopback-scoped and
  NetworkPolicy-restricted.
- If agentgateway fails acceptance tests, Bifrost is the recorded
  fallback; monthly budget cap and prompt-log retention are still
  open decisions.
