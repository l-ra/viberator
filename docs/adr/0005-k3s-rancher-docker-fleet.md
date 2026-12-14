# ADR 0005: k3s + Rancher in Docker on one VPS, Fleet GitOps

Date: 2026-12-14. Status: accepted (pilot). Issue #5.

## Context

Infrastructure is outside the platform: the platform starts with a
cluster available from Rancher. The pilot is one VPS with one k3s
cluster, isolation via namespaces, no HA accepted, sizing in the
units of users (target: hundreds later). Publishing generated apps
needs GitOps targeting clusters by label; Fleet was chosen over
Argo CD (and Coolify earlier) because Rancher/Fleet is the management
layer.

## Decision

- One Hetzner VPS runs k3s v1.36.6+k3s1 single node (embedded etcd,
  Traefik, local-path) as the workload cluster `viberator-pilot`,
  label `env=pilot`.
- Rancher v2.16.0 runs in a Docker container outside the cluster on
  the same VPS (hard limits 2 CPU / 6 GB RAM, own hostname and
  Let's Encrypt certificate via cluster Traefik), with the k3s
  cluster imported as downstream. Rancher's role is Fleet GitOps,
  cluster/project management and admin visibility only; identity is
  Keycloak, git/registry Forgejo, LLM access agentgateway.
- Fleet deploys apps from Forgejo repos by image digest; bundles
  target clusters by selector/labels, promotion via PR to a protected
  branch. Verified with a private Forgejo repo before the first app.
- cert-manager is installed before cluster import (rancher-webhook
  needs it or namespace creation breaks); bootstrap order is recorded
  in the install log.

## Consequences

- Conscious pilot compromise: Docker Rancher is officially dev/test
  only, and same-host means same fate and a weaker security boundary
  than a separate management cluster.
- Before scaling to hundreds of users, Rancher migrates to a separate
  management cluster (backup operator), and workload clusters are
  added by environment/security-zone labels; when to add them is an
  open decision.
- Single node = no HA and local-path storage; off-VPS backups are
  postponed (docs/plan.md), so the pilot must not hold irreplaceable
  data yet.
