# ADR 0004: Codex OAuth via CLIProxyAPI behind the gateway

Date: 2026-12-14. Status: accepted (pilot). Issues #3, #9.

## Context

LLMs in v1 are exclusively external, transparently behind the
gateway, with access controlled by virtual-key permissions. The
gateway must support OpenAI OAuth Codex authentication: agentgateway
can target the Codex backend but does not hold or refresh the OAuth
token. This was spiked first (step 0) because using a subscription
account through a shared gateway is a terms and rate-limit risk.

## Decision

- CLIProxyAPI v8.1.25 runs in namespace gateway as an upstream
  adapter behind agentgateway. It holds and refreshes the Codex OAuth
  credential (persisted on the `cliproxy-auth` PVC, loaded after a
  restart) and exposes an OpenAI-compatible endpoint reachable only
  by agentgateway.
- The spike used a personal ChatGPT Plus account with the account
  holder approving the device login interactively; account details
  stay out of the repository. The spike passed end to end: chat
  completions through agentgateway with a virtual key answered with
  usage reported.
- Usable model names come from the upstream account catalog; unknown
  names return `model_not_found`.
- Fallback if the OAuth path breaks or is disallowed: LiteLLM (native
  Codex OAuth device flow) or a standard provider API key behind the
  same gateway; virtual keys and budgets are unaffected either way.

## Consequences

- No provider API key is needed for the pilot, but the platform
  depends on a subscription account's terms, rate limits and catalog;
  that risk is accepted for the pilot only.
- The credential is a single point of failure: losing or revoking it
  stops all LLM access until a new device login (manual, interactive)
  or the API-key fallback is in place.
- Nothing outside the gateway namespace can reach CLIProxyAPI, so the
  OAuth credential cannot be used directly by apps or users.
