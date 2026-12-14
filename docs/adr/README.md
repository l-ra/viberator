# Architecture decision records

Short numbered records: context, decision, consequences (AGENTS.md).
Status `accepted (pilot)` means the decision holds for the pilot and
is revisited before scaling, not that it is permanent.

- [0001](0001-ci-build-and-release-signing.md) — CI image build in the
  sandbox, release signing split
- [0002](0002-keycloak-oidc-identity.md) — Keycloak OIDC as the only
  identity source
- [0003](0003-agentgateway-llm-gateway.md) — agentgateway standalone
  as the only LLM entry point
- [0004](0004-codex-oauth-cliproxyapi.md) — Codex OAuth via
  CLIProxyAPI behind the gateway
- [0005](0005-k3s-rancher-docker-fleet.md) — k3s + Rancher in Docker
  on one VPS, Fleet GitOps
- [0006](0006-forgejo-git-ci-registry.md) — Forgejo for git, issues,
  CI and the OCI registry
- [0007](0007-open-webui-opencode-builder.md) — Open WebUI for chat,
  OpenCode as the builder agent
- [0008](0008-single-app-stack-template.md) — One application stack,
  enforced by the template
- [0009](0009-workload-isolation.md) — Workload isolation:
  namespaces, default-deny, gVisor, Kyverno
- [0010](0010-data-and-secrets.md) — Data and secrets: CloudNativePG,
  SeaweedFS, OpenBao
- [0011](0011-agent-runtime-layer-phasing.md) — Agent runtime layer
  and phasing
- [0012](0012-observability.md) — Light observability base:
  Prometheus, Grafana, Loki, alerts without a notification channel
