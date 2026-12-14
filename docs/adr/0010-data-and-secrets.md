# ADR 0010: Data and secrets — CloudNativePG, SeaweedFS, OpenBao

Date: 2026-12-14. Status: accepted (pilot). Issue #11.

## Context

Each app needs structured storage and blob storage with its own
credentials, platform components need PostgreSQL, and secrets must
reach pods without living in git. Backups off-VPS were postponed by
Lu on 2026-12-14, so this ADR covers the data/secrets layer without
the backup half of #11.

## Decision

- CloudNativePG/PostgreSQL 18.7 in namespace data is the one
  database system: per-app role and database, plus databases for
  Keycloak, Forgejo, Open WebUI (pgvector) and agentgateway.
- SeaweedFS provides S3 object storage; each app gets its own bucket
  and its own S3 identity (Read/Write/List/Tagging on the own bucket
  only, verified: foreign bucket access is 403). Apps never hold
  SeaweedFS admin credentials.
- OpenBao (raft, kv-v2) is the secret store; External Secrets syncs
  `kv/apps/<name>` and platform bundles into namespace secrets.
  Provisioning merges into the OpenBao bundle instead of overwriting.
- Bootstrap secrets that cannot live in OpenBao yet (unseal keys,
  admin passwords, cosign key) live only on the host under /root
  with 0600; docs record where a secret lives, never its value.

## Consequences

- Per-app blast radius: a leaked app credential reaches only that
  app's database and bucket.
- Single-instance PostgreSQL and local-path storage on one node: no
  HA in the pilot, and OpenBao unseal after restart is manual.
- Until off-VPS backups and a restore test land (needed before real
  users), data loss on VPS failure is an accepted pilot risk, not a
  covered one.
