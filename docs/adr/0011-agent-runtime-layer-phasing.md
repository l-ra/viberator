# ADR 0011: Agent runtime layer and phasing

Date: 2026-12-14. Status: accepted (pilot). Issues #13, #16.

## Context

The platform must embed support for running standalone agents across
multiple runtimes (Pi, Codex, OpenCode), agents with a voice
channel, and coding itself done by a specific agent. Phasing was
confirmed by Lu: the pilot proves agent definition + OpenCode
adapter + builder agent; Pi/Codex adapters and voice are designed in
from the start but implemented after the pilot.

## Decision

- Agent definitions are code in Forgejo: runtime, model/virtual-key
  limits, prompt, MCP tool allowlist, channels, triggers, owner,
  expiry. Runtime adapters sit behind a common platform API
  (OpenCode server API as the default builder runtime; Codex CLI
  headless with its sandbox/approvals and a custom provider pointing
  at agentgateway; Pi as a minimal harness with RPC/SDK).
- Agents run isolated in namespace `agents` under gVisor with
  per-agent identity, virtual key, quotas, PostgreSQL/SeaweedFS
  state, human approval for sensitive actions and full audit
  (ADR 0009).
- Pilot scope: the builder agent (OpenCode, ADR 0007) only. Its
  definition is currently a ConfigMap in
  `platform/manifests/builder-agent.yaml`.
- Post-pilot (#16): Pi/Codex adapters and the voice channel
  (designed as LiveKit WebRTC, VAD/turn detection, speech-to-text,
  agent, text-to-speech with barge-in; SIP telephony later; caller
  identity mapped to Keycloak/number allowlist; recording/transcript
  retention by policy), plus the Rancher migration (ADR 0005).

## Consequences

- The pilot validates the definition/adapter shape with one runtime
  before multiplying runtimes and channels.
- Voice and extra adapters are design constraints now (identity,
  quotas, audit) but carry no pilot implementation or operational
  cost.
- The builder's ConfigMap definition must move to the
  definitions-as-code form when the second agent arrives, or the
  formats will drift.
