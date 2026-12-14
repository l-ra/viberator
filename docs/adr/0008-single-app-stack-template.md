# ADR 0008: One application stack, enforced by the template

Date: 2026-12-14. Status: accepted (pilot). Issue #12.

## Context

Users are business users, not developers. Generated code is
untrusted. One unified stack with predefined rules that cannot be
exited inside the platform keeps provisioning, review, CI checks and
operations uniform; other approaches are for later versions. The
stack was confirmed by Lu on 2026-12-14.

## Decision

- Every app is built from `templates/app`: TypeScript, React + Vite
  frontend, Fastify backend, PostgreSQL, S3 (SeaweedFS), OIDC via
  Keycloak, Helm chart, Forgejo CI with template-rule checks.
- Provisioning is scripted and identical for every app: DB role/db,
  S3 bucket and per-app S3 identity, Keycloak client +
  `app-<name>-user/admin` groups, Forgejo repo in org `ai-platform`,
  OpenBao secret + ExternalSecret, Fleet GitRepo deploying by image
  digest.
- Apps get least-privilege service accounts for internal APIs
  (ideally read-only in the pilot), their own database role and
  bucket, and publish only through an approved PR (ADR 0001).

## Consequences

- The builder agent, CI rules and reviewers only ever deal with one
  shape of app; security fixes to the template propagate by
  re-templating.
- Apps that do not fit the stack cannot be built on the platform in
  v1; that is accepted, not worked around per app.
- Template drift in existing apps is not auto-fixed; updating apps
  to a newer template is a deliberate PR per app.
