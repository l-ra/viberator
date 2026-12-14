# ADR 0006: Forgejo for git, issues, CI and the OCI registry

Date: 2026-12-14. Status: accepted (pilot). Issue #8.

## Context

Everything platform-side (app repos, issues, CI, images) lives in
one self-hosted forge; platform development itself is external on
GitHub. No existing git/issue tracker had to be kept. A separate
registry (Harbor, Nexus, Zot) was evaluated and rejected for the
pilot: Nexus Community has component/request limits and OIDC SSO
only in Pro, and one less system to operate mattered more than
registry features.

## Decision

- Forgejo 17.0.3 in namespace forgejo, PostgreSQL backend, Keycloak
  OIDC login, registration disabled, at https://git.vib.xmob.cz.
- Forgejo provides git hosting, issue tracking, Actions CI and the
  OCI registry for app images. Image scanning is done in CI (Trivy),
  signing by cosign in the release-signing split (ADR 0001).
- App repos live in org `ai-platform` (package push requires org team
  package write); image pull uses a dedicated non-admin
  `registry-pull` user with a read:package-only token.
- The Actions runner runs in namespace sandbox under gVisor with
  ephemeral jobs (ADR 0001, ADR 0009).

## Consequences

- One system to back up, upgrade and secure; Forgejo is on the
  critical path for git, CI and image pulls.
- Registry limitations accepted for the pilot: no cross-cluster
  mirroring, scanning handled by CI, pulls depend on Forgejo being
  up. Zot is the recorded next step if that proves insufficient.
- Forgejo quirks shape the design (automatic Actions token cannot
  push packages, same-repo PRs can read repo secrets, no OCI
  referrers API); each is recorded in ADR 0001 and the install log.
