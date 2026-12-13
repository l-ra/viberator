# viberator

Internal AI platform: chat, vibe-coded applications built by a builder
agent, strictly controlled LLM access through a gateway, git and issue
tracking in Forgejo. Development of the platform itself happens here;
the platform runs self-hosted on Kubernetes.

Roadmap and work breakdown: GitHub issues, epic #1.

## Layout

- `docs/` — install log, architecture decisions (ADR)
- `platform/` — Fleet bundles, Helm values, bootstrap scripts
- `template/` — the one application stack template
- `agents/` — agent definitions as code
- `scripts/` — operational scripts

## Rules

- Changes through pull requests.
- No secrets in git. Ever.
- Every installation is pinned to a version, scripted idempotently and
  recorded in `docs/install-log.md` so it can be repeated from scratch.
