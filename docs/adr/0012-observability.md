# ADR 0012: Light observability base

Date: 2026-12-14. Status: accepted (pilot). Issue #17.

## Context

The pilot (one node, 8 vCPU / 32 GB, ~45 pods) had no metrics, no
central logs and no alerts: component health was checked by hand.
Phase 6 asked for a light base, not an enterprise stack, with short
retention and bounded resource use.

## Decision

- Hand-rolled manifests (`platform/manifests/observability.yaml`,
  configs in `platform/observability/`, bootstrap
  `22-observability.sh`) instead of kube-prometheus-stack / the
  Prometheus Operator: one replica of each component, pinned images,
  explicit requests/limits, no CRDs. Prometheus v3.13.7 (LTS line,
  7-day / 8 GB retention), Alertmanager v0.35.1, kube-state-metrics
  v2.20.0, node-exporter v1.13.1, blackbox-exporter v0.29.1,
  Grafana 13.4.0, Loki 3.7.11, Alloy v1.22.0 (Promtail is
  end-of-life).
- Metrics sources: static targets for the stack itself and
  agentgateway's stats listener (:15020), Kubernetes pod discovery
  for platform pods that already expose a metrics port, kubelet
  cAdvisor through the API-server proxy for per-pod CPU/RAM (only
  those series are kept), node-exporter for the node, blackbox
  probes for public hostnames and in-cluster component health.
  Workload namespaces are not scraped; untrusted app code is observed
  through kube-state-metrics, cAdvisor and probes.
- Logs: Loki single-binary on filesystem storage, 7-day retention
  enforced by the compactor; Alloy tails pod logs through the
  Kubernetes API (no hostPath, no DaemonSet) for platform namespaces
  only, with namespaced `pods/log` Roles in exactly those namespaces.
  App/agent logs are excluded until data classification is decided.
- Grafana is the only exposed piece (Traefik + Let's Encrypt),
  Keycloak OIDC only, `ai-platform-admin` group required (strict role
  mapping + allowed groups), login form disabled, local admin is
  break-glass. Dashboards and datasources are provisioned from git.
  Per-key gateway usage comes from a read-only PostgreSQL view over
  `request_logs` (key metadata name, model, status, token counts);
  the Grafana role cannot read payloads or the budget table.
- Alerts: component down > 5 min, scrape target down > 5 min, node
  disk > 85 %, node memory > 90 %, crash-looping pods, unavailable
  deployment replicas. Alertmanager has an explicit null receiver:
  no external notification channel in the pilot. Choosing one
  (e-mail / webhook / chat) is a decision for Lu.
- Isolation follows ADR 0009: namespace `observability` (PSS
  baseline, everything restricted-clean), default-deny with explicit
  scrape/probe egress and matching ingress allowances in component
  namespaces. node-exporter alone sits in `observability-system`
  (PSS privileged) because baseline forbids its read-only hostPath
  mount of `/`; its NetworkPolicy lets only Prometheus scrape it.

## Consequences

- Observed cost on the pilot: ~80m CPU and ~0.5 GiB RAM for the whole
  stack, node at ~15 % CPU / 44 % RAM with it running.
- 7-day metrics/log retention is a pilot choice, not an audit trail;
  prompt/request-log retention in the gateway database is separate
  and still undecided.
- Single replicas and local-path storage: observability data does not
  survive node loss and is not backed up (backups are postponed,
  #11). Losing it loses history, not platform function.
- Alerts nobody is notified about only help when someone looks;
  the notification channel decision should not wait for real users.
- Before scaling: revisit the Operator/charts, long-term storage,
  multi-node node-exporter/Alloy DaemonSets, and log collection from
  workload namespaces under a data-classification policy.
