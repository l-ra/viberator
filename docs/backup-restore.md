# Backup and restore runbook

Off-VPS backups of the pilot (issue #11), implemented 2026-12-14.

## What runs

- `viberator-backup.timer` on the host, daily 03:30 (+ up to 30 min
  random delay, persistent across downtime).
- Job: `/usr/local/bin/viberator-backup`
  (`platform/backup/viberator-backup.sh`), installed by
  `platform/bootstrap/23-backups.sh`.
- Tool: restic 0.20.0 (pinned, checksum-verified), encrypted
  repository in Hetzner Object Storage, prefix `viberator/` in the
  bucket named in `/root/backup-s3.env`.
- Retention: `restic forget --keep-daily 7 --keep-weekly 4 --prune`
  after every run.
- Monitoring: the job writes
  `/var/lib/node_exporter/textfile/viberator-backup.prom`
  (`viberator_backup_success`,
  `viberator_backup_last_success_timestamp_seconds`,
  `viberator_backup_duration_seconds`), scraped by node-exporter.
  Alerts `BackupFailed` and `BackupStale` (>36 h) fire into
  Alertmanager/Grafana; per Lu's decision alerts are not sent
  anywhere for now.

## What is in a snapshot

Staging tree `/var/backups/viberator/staging` plus PVC file trees:

- `postgres/pg_dumpall.sql` — all PostgreSQL databases incl. globals
  (`pg_dumpall` in the CNPG pod).
- `openbao/raft.snap` — OpenBao raft snapshot.
- `k3s/etcd-snapshot`, `k3s/config.yaml` — k3s embedded etcd
  snapshot and server config.
- `rancher/rancher-data.tar` + `compose.yaml` — Rancher docker
  volume, tarred while the container is paused.
- `k8s/resources.yaml` — namespaces, secrets, configmaps, PVCs,
  workloads, RBAC, ExternalSecrets (all namespaces).
- `root/` — every regular file in `/root` (component passwords and
  tokens, `openbao-init.json`, `backup-s3.env`, `restic-password`,
  cosign key) plus `/root/backups`.
- PVC dirs from local-path storage: Forgejo (git repositories +
  OCI registry), SeaweedFS (master/filer/volume), CLIProxyAPI auth,
  Open WebUI data, builder workspace, Grafana data.

Excluded on purpose: Prometheus/Loki/Alertmanager/Alloy data
(regenerable), PostgreSQL and OpenBao PVCs (covered by dump and
raft snapshot), container images (rebuildable / in Forgejo
registry backup).

Consistency: database dump, raft snapshot, etcd snapshot and the
paused Rancher tar are consistent. Plain file trees are copied
live; for Forgejo and SeaweedFS the matching database state comes
from the PostgreSQL dump taken minutes earlier in the same run.

## Credentials — read this first

Restore needs **both**:

1. S3 keys for the bucket — on the host in `/root/backup-s3.env`
   (0600, placed by Lu). They are also inside every backup
   snapshot, but that does not help if the host is gone: keep a
   copy outside the pilot (Hetzner Console can regenerate keys for
   the project).
2. The restic repository password — on the host in
   `/root/restic-password` (0600) and in OpenBao
   `kv/platform/restic`. Lu can read it over SSH
   (`sudo cat /root/restic-password`) and store it in his own
   password manager. It is never in git, chat or issue comments.

Without the restic password the backup is unrecoverable, by design.

## Restore onto a clean host

Goal: platform running again on a fresh VPS. Order matters:
host → k3s → data layer → secrets → components.

1. Provision a VPS (same sizing class), install Docker + k3s +
   Rancher per `platform/bootstrap/01-host.sh` and
   `03-rancher-ingress.sh`, point DNS (`*.vib.xmob.cz`) at it.
   Do not import the cluster into Rancher yet.
2. Install restic 0.20.0, write `/root/backup-s3.env` and
   `/root/restic-password` (from Lu's copies), then:
   `restic snapshots` and `restic restore latest --target /restore`.
3. Restore `/root` files from `/restore/.../staging/root/` so all
   component passwords, `openbao-init.json` and keys are back.
4. Data layer first (`07-data.sh` shape): PostgreSQL, SeaweedFS,
   OpenBao. Restore PVC trees for SeaweedFS from the snapshot,
   load `pg_dumpall.sql` into PostgreSQL
   (`psql -U postgres < pg_dumpall.sql`), restore the OpenBao raft
   snapshot (`bao operator raft snapshot restore raft.snap`) and
   **unseal manually** with the key from `openbao-init.json`
   (single share, threshold 1). OpenBao unseal after every restart
   stays manual in the pilot.
5. Restore Forgejo, CLIProxyAPI, Open WebUI, builder and Grafana
   PVC trees, then run the bootstrap scripts in order
   (06 namespaces → 08 Keycloak → 09 Forgejo → 10 runner/cosign →
   12 gateway → 13 Open WebUI → 16 builder → 17–22 hardening and
   observability → 23 backups). Scripts are idempotent and read
   their secrets from `/root`, so restored files make them
   converge to the backed-up state. Alternatively apply
   `k8s/resources.yaml` for a faster, less clean reconstruction.
6. Rancher: stop the container, unpack `rancher-data.tar` into the
   `rancher_rancher-data` volume, start it, then import the cluster
   (`02-import-cluster.py`) if the restored Rancher does not know
   the new cluster. Fleet GitRepos then reconcile app deployments
   from Forgejo.
7. Verify: `kubectl get pods -A`, https checks for
   rancher/auth/git/chat/builder/grafana/access-approval, one chat
   completion through the gateway, `systemctl start
   viberator-backup` for a fresh snapshot.

Alternative faster path when only the host died but etcd is the
main loss: restore k3s from `k3s/etcd-snapshot`
(`k3s server --cluster-reset --cluster-reset-restore-path=...`)
plus PVC trees; the scripted rebuild above is the documented,
tested-in-parts path.

## Restore test

Performed 2026-12-14 on a temporary Hetzner server (see install
log): restic snapshot restored from Object Storage, PostgreSQL
dump loaded into a throwaway PostgreSQL and queried, Forgejo
repository and registry content verified, OpenBao raft snapshot
restored into a throwaway OpenBao and unsealed, root secret files
present. The temporary server was deleted after the test.
