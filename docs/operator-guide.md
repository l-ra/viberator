# Operator guide

Running the viberator pilot day to day. Admin tasks (users, roles,
keys) are in [admin-guide.md](admin-guide.md); backup/restore detail
in [backup-restore.md](backup-restore.md); published at
https://docs.vib.xmob.cz/admin/ (ai-platform-admin only), generated
automatically from `docs/` in l-ra/viberator. Install history and exact
versions in [install-log.md](install-log.md).

## Shape of the pilot

- One Hetzner VPS `viberator-pilot` (ccx33, hel1, 8 dedicated vCPU /
  32 GB / 240 GB), Ubuntu 24.04, IPv4 kept across pause via primary
  IP with `auto_delete=false`. Firewall: 22/80/443 + icmp only.
- k3s single node (embedded etcd, Traefik, local-path) on the host;
  Rancher in a Docker container outside the cluster on the same host
  (2 CPU / 6 GB limits), cluster imported as downstream
  `viberator-pilot` (label `env=pilot`), Fleet GitOps from Rancher.
  `local` in Rancher is its internal state cluster, nothing deploys
  there.
- DNS `*.vib.xmob.cz` wildcard CNAME to the host; certificates from
  Let's Encrypt via cert-manager. Bootstrap order matters:
  01-host, 03-rancher-ingress (cert-manager), then 02-import-cluster.
- Namespaces: identity (Keycloak), forgejo, chat (Open WebUI),
  gateway (agentgateway + CLIProxyAPI), data (PostgreSQL/SeaweedFS/
  OpenBao), egress (squid allowlist), sandbox (CI runner, gVisor),
  agents (builder + OIDC proxy), apps, preview, observability,
  platform. Default-deny NetworkPolicy everywhere; only the gateway
  namespace egresses directly to LLM providers, everything else goes
  through the egress proxy allowlist.

## Access

- Host SSH: `ssh lu@viberator-pilot.xmob.cz` (passwordless sudo) or
  root with the platform key. `k3s kubectl` on the host talks to the
  cluster; kubeconfig `/etc/rancher/k3s/k3s.yaml`.
- Rancher UI https://rancher.vib.xmob.cz, local admin, password in
  `/root/.rancher-bootstrap-password` on the host.
- Grafana https://grafana.vib.xmob.cz, Keycloak OIDC,
  ai-platform-admin only (local break-glass admin password in
  `/root/grafana-admin-password`).

## Health checks

```bash
# public endpoints (expect 200 or 302 to Keycloak)
for h in auth chat git builder grafana access-approval rancher; do
  printf "%s " $h; curl -s -o /dev/null -w "%{http_code}\n" https://$h.vib.xmob.cz/
done
# on the host
k3s kubectl get pods -A | grep -v Running   # expect only headers/completed jobs
k3s kubectl get nodes
docker ps --filter name=rancher
systemctl status viberator-backup.timer
```

Grafana has the platform dashboard (component probes, gateway usage,
backup metrics, Loki logs by namespace). Prometheus/Alertmanager/Loki
have no ingress; reach them by port-forward from the host if needed.

## Alerts

Alert rules exist (component down, deployment replicas unavailable,
disk pressure, crash loops, BackupFailed, BackupStale > 36 h) and
fire into Alertmanager/Grafana. **Per Lu's decision (2026-12-14)
alerts are not sent anywhere**; the Alertmanager receiver stays
empty and Grafana visibility is enough for the pilot. Revisit before
real users depend on the platform.

## Backups

Daily encrypted restic backup to Hetzner Object Storage, timer
03:30 UTC, retention 7 daily / 4 weekly, restore test passed
2026-12-14. Full runbook: [backup-restore.md](backup-restore.md).
Without the restic password (`/root/restic-password`, also OpenBao
`kv/platform/restic`, and Lu's own copy) plus the S3 keys
(`/root/backup-s3.env`) a restore is impossible.

## Pause and resume the server

The server bills hourly while it exists, running or stopped. Pause =
shutdown, snapshot, delete server, keep primary IP and firewall;
resume recreates from the snapshot with the same IP. Standalone
script in this repo, runnable by Lu without Muse:

```bash
export HETZNER_API_TOKEN=...   # Read & Write, pilot project
python3 scripts/hetzner_pilot.py status
python3 scripts/hetzner_pilot.py pause
python3 scripts/hetzner_pilot.py resume
```

It rediscovers server/snapshot/IP/firewall via the API, so a fresh
clone works. After a manual pause/resume, tell Muse so records
stay in sync. After resume, check OpenBao seal state (below) and
pod health; certificates and DNS survive because the IP is kept.

## Restarts and recovery

- Component restart: `k3s kubectl -n <ns> rollout restart deploy/<name>`
  then `rollout status`. Bootstrap scripts in `platform/bootstrap/`
  are idempotent and safe to re-run; they are the repeatable record
  of how each component is configured.
- **OpenBao unseal is manual after a restart.** Keys/init data in
  `/root/openbao-init.json` (0600). Until unsealed, External Secrets
  cannot sync new secrets (running pods keep theirs). Unseal via the
  OpenBao CLI/API with the stored keys, then verify
  `ClusterSecretStore openbao` is Valid.
- **Rancher 502 after a host reboot:** if its embedded k3s stalls
  with fsnotify "too many open files", check host inotify limits;
  they must be fs.inotify.max_user_instances=8192 and
  max_user_watches=1048576 (persisted in /etc/sysctl.d/99-rancher.conf),
  then `docker restart rancher` and rollout-restart
  cattle-cluster-agent in namespace cattle-system.
- **CLIProxyAPI after a Codex device login must be restarted** to
  load the new auth entry:
  `k3s kubectl -n gateway rollout restart deploy/cliproxy`.
  Device login itself:
  `k3s kubectl -n gateway exec -it deploy/cliproxy -- /CLIProxyAPI/CLIProxyAPI --config /config/config.yaml --codex-device-login`
  and approve the code in a browser with the subscription account.
  Auth persists on the `cliproxy-auth` PVC and auto-refreshes.
- Builder server-password rotation: re-run
  `platform/bootstrap/16-builder-agent.sh`, then
  `19-builder-auth-proxy.sh`.
- kube-router NetworkPolicy sync for new pods lags ~15-30 s; a fresh
  pod briefly failing egress/ingress checks is usually this, retest
  before debugging.

## Updates

- Versions are pinned everywhere (never `latest`); upgrades are a
  deliberate change: bump the pin in the manifest/script, re-run it,
  verify health, record in install-log.md and plan.md in the same
  commit. Watch the known pins: k3s version must stay within the
  Rancher/cert-manager support overlap; buildah in the CI runner is
  pinned because a newer version broke under gVisor.
- Platform development happens in this repo (GitHub) with automatic
  commit/push; the platform itself (apps) lives in Forgejo and
  deploys via Fleet from signed images by digest.

## Known pilot limits

- Single VPS, no HA: host loss = platform down until restore from
  backup onto a new host (component-level restore tested, full
  rebuild not yet).
- Rancher in Docker is officially dev/test only and shares fate with
  the cluster; migrate to a management cluster before scaling
  (issue #16, with Pi/Codex adapters and voice).
- LLM upstream is a shared ChatGPT subscription behind CLIProxyAPI:
  terms/rate-limit risk, model catalog can change; fallback is a
  standard API key by config change. Token budgets are the control,
  USD budgets do not apply.
- One shared builder instance/workspace for all builders.
- No SMTP: temporary passwords and keys are delivered out of band.
- Fleet git secret still uses Forgejo admin basic auth; a
  read-only repository identity is a hardening step. Kyverno uses
  the current policy set; CEL migration before scaling.
- Alerts go nowhere (decision above); Grafana is the only signal.

## Escalation

1. Check Grafana + pod status + recent events
   (`k3s kubectl get events -A --sort-by=.lastTimestamp`).
2. Check the component's bootstrap script and install-log entry for
   how it is wired and what was verified.
3. If identity is broken, use break-glass local admins (host
   `/root/*-password`) to get in, fix OIDC, then log out of them.
4. If the host is gone, follow backup-restore.md onto a fresh
   server; DNS/IP handling is in the pause/resume section above.
