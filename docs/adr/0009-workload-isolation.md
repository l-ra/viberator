# ADR 0009: Workload isolation — namespaces, default-deny, gVisor, Kyverno

Date: 2026-12-14. Status: accepted (pilot). Issues #6, #15.

## Context

Generated application code and agent/CI workloads are untrusted and
run on the same single-node cluster as platform components in the
pilot. Isolation therefore has to come from namespaces, network
policy, runtime sandboxing and admission control, verified live
rather than assumed.

## Decision

- Namespace per concern (`apps`, `preview`, `sandbox`, `agents` for
  workloads; platform namespaces separate), Pod Security Standards
  restricted enforced on workload namespaces, ResourceQuota and
  LimitRange on apps/preview/sandbox/agents.
- Default-deny NetworkPolicy per namespace with explicit allows
  (DNS, Traefik ingress, data, identity, gateway, forgejo, egress
  proxy where needed). Internet egress only through the squid egress
  proxy with a domain allowlist; only the gateway namespace may
  egress directly to LLM providers.
- gVisor RuntimeClass required for sandbox, agents and preview
  (CI runner, builder agent, previews); verified from a sandbox pod
  (direct egress blocked, proxy allowlist enforced, gVisor kernel).
- Kyverno admission on workload namespaces only (platform namespaces
  outside the webhook selector and policy matches, so a Kyverno
  outage cannot block platform pods): app images only from
  `git.vib.xmob.cz/ai-platform` by digest with a valid platform
  cosign signature, gVisor where required, no service-account token
  automount. PSS restricted stays with built-in Pod Security
  Admission, not duplicated in Kyverno. Rollout was audit-first,
  then Enforce, with admission cases verified.

## Consequences

- A compromised app or agent is contained by namespace, network
  policy and gVisor; it cannot reach provider credentials, other
  apps' data, or the internet outside the allowlist.
- kube-router policy sync for new pods lags ~15-30 s; tests and
  runbooks must not treat instant enforcement as guaranteed.
- Kyverno fails closed for workload namespaces by design; policies
  must migrate to CEL types before Kyverno 1.20. Ephemeral (debug)
  containers bypass the Pod-kind rules (PSS restricted still
  applies).
- Adding a workload namespace means updating the Kyverno webhook
  selector, the policies and the network policies together.
