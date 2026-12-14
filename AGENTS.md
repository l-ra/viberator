# AGENTS.md

Operating manual for agents (and humans) working in this repository.
The platform is developed here and runs self-hosted; roadmap is epic #1.

## Documentation conventions

Documentation is continuous, not an afterthought. Every change that
installs, configures or removes something on the platform is documented
in the same commit or pull request that makes the change.

- Every installation is repeatable from scratch: pinned versions (never
  `latest`), an idempotent script or manifest in this repository, and an
  entry in `docs/install-log.md` recording date, component, version,
  configuration, verification and known gaps.
- Scripts live in `platform/bootstrap/` numbered in execution order and
  are safe to re-run. Manifests live in `platform/manifests/`.
- Architecture decisions go to `docs/adr/` as short numbered records:
  context, decision, consequences.
- No secrets in git, in docs, in issue comments or in commit messages.
  Record where a secret lives (host path, vault), never its value.
- When a manual step was unavoidable, write it down in the install log
  with the exact commands, so the next run can script it.
- Update `docs/plan.md` (phase/status sections) in the same commit as
  `docs/worklog.md` and `docs/install-log.md` whenever a step finishes
  or its status changes. plan.md is the source of truth for current
  status; the pilot dashboard reads it, so a stale plan.md means a
  stale dashboard.
- Update the relevant GitHub issue with what was done and what remains,
  in the same step as plan.md. Muse does this without per-write
  approval through a scoped issues-only token (custom.github-issues
  helper); close an issue only when its acceptance criteria are met,
  otherwise comment with what remains.
- Documentation language is English; issue discussion may be Czech.
  Exception: `docs/user-guide.md` is Czech, for business users.
- User-facing documentation lives in `docs/admin-guide.md`,
  `docs/user-guide.md` and `docs/operator-guide.md` and is published
  at https://docs.vib.xmob.cz (git-sync from this repo, rendered
  automatically; user guide for ai-user and up, /admin/ for
  ai-platform-admin only). Every change to platform behaviour updates
  the affected guide in the same commit; the site redeploys itself
  from `main` within ~2 minutes, never edit it by hand.

## Working conventions

- Changes through pull requests once the platform is past bootstrap;
  direct commits to `main` only during initial bootstrap.
- Verify before claiming done: run the component, check its health
  endpoint or status, and record the verification in the install log.
- Generated application code is untrusted: least-privilege service
  accounts, per-app database role and bucket, publishing only through an
  approved pull request.
- LLM provider credentials exist only in the gateway layer. Nothing else
  may hold or receive them.
