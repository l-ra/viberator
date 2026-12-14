# ADR 0002: Keycloak OIDC as the only identity source

Date: 2026-12-14. Status: accepted (pilot). Issue #7.

## Context

The platform needs one identity source for its components (Forgejo,
Open WebUI, builder agent) and for published applications, with
group-based roles and MFA. Company SSO was decided as OIDC, with
Keycloak for the first version. Keycloak manages only its own
accounts; no directory integration in the pilot.

## Decision

- Keycloak 26.8.2 in namespace identity, PostgreSQL backend, realm
  `viberator`, exposed at https://auth.vib.xmob.cz.
- Local accounts only: self-registration off, no LDAP/AD federation.
  Accounts are created by the access-approval flow (temporary
  password, UPDATE_PASSWORD + CONFIGURE_TOTP required actions) or
  manually for the bootstrap admin.
- MFA (TOTP) is a default required action for everyone; password
  policy 12+ mixed.
- Platform groups `ai-platform-admin` / `ai-builder` / `ai-user`;
  per-app groups `app-<name>-user` / `app-<name>-admin` and a per-app
  OIDC client are created by provisioning. Components map roles from
  the groups claim.
- Local accounts in components are off except break-glass admins
  (e.g. Forgejo `platform-admin`, Keycloak admin; passwords only on
  the host, never in git).

## Consequences

- One place to provision, disable and audit access; revoking access
  disables the Keycloak account and removes groups (account kept for
  audit, not deleted).
- No directory sync means joiner/leaver handling is the platform's
  own process (access-approval app) until federation is added.
- Fine-grained Keycloak admin permissions are not used yet: the
  provisioning service account's `manage-users` role could assign any
  group; the app only assigns validated role groups (recorded in the
  install log).
- Realm details beyond the pilot, password policy tuning and
  group-to-role mapping remain open decisions (docs/plan.md).
