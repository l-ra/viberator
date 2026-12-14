#!/usr/bin/env bash
# Daily off-VPS backup of the viberator pilot (issue #11).
# Installed to /usr/local/bin/viberator-backup by 23-backups.sh and run
# by viberator-backup.timer. Everything lands in one encrypted restic
# snapshot in Hetzner Object Storage.
#
# Credentials, never in git:
#   /root/backup-s3.env    S3 endpoint/bucket/keys (placed by Lu, 0600)
#   /root/restic-password  restic repository password (0600, also in
#                          OpenBao kv/platform/restic)
# Without BOTH the S3 keys and the restic password the backup cannot
# be restored. See docs/backup-restore.md.
#
# Consistency: PostgreSQL via pg_dumpall, OpenBao via raft snapshot,
# k3s via etcd snapshot, Rancher volume tarred while the container is
# paused. File trees (Forgejo, SeaweedFS, PVCs) are copied live; the
# database dumps and snapshots are the consistent source of truth.
set -uo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
STAGE=/var/backups/viberator/staging
TEXTFILE_DIR=/var/lib/node_exporter/textfile
START=$(date +%s)
STATUS=0

log() { echo "[backup] $*"; }

# --- S3 / restic environment from /root/backup-s3.env -----------------
# Endpoint is forced to https; region is derived from the endpoint
# host (<region>.your-objectstorage.com), ignoring AWS_REGION which
# may carry a typo.
set -a; . /root/backup-s3.env; set +a
HOST=$(printf '%s' "$AWS_API_URL" | sed -E 's#^[a-z]+://##; s#/.*##')
REGION=${HOST%%.*}
export AWS_DEFAULT_REGION="$REGION"
export RESTIC_REPOSITORY="s3:https://${HOST}/${AWS_BUCKET}/viberator"
export RESTIC_PASSWORD_FILE=/root/restic-password
export RESTIC_CACHE_DIR=/var/cache/restic

rm -rf "$STAGE"; mkdir -p "$STAGE"/{postgres,openbao,k3s,rancher,k8s,root}
chmod 700 /var/backups/viberator "$STAGE"

step() { log "== $*"; "$@" || { log "FAILED: $*"; STATUS=1; }; }

# --- PostgreSQL: all databases, globals included ---------------------
pg_dump_all() {
  k3s kubectl -n data exec postgres-1 -c postgres -- \
    pg_dumpall -U postgres > "$STAGE/postgres/pg_dumpall.sql" &&
  [ -s "$STAGE/postgres/pg_dumpall.sql" ]
}
step pg_dump_all

# --- OpenBao raft snapshot -------------------------------------------
openbao_snapshot() {
  local token
  token=$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')
  k3s kubectl -n data exec openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 \
    BAO_TOKEN="$token" bao operator raft snapshot save /tmp/raft.snap >/dev/null &&
  k3s kubectl -n data exec openbao-0 -- cat /tmp/raft.snap \
    > "$STAGE/openbao/raft.snap" && [ -s "$STAGE/openbao/raft.snap" ]
}
step openbao_snapshot

# --- k3s etcd snapshot ------------------------------------------------
k3s_snapshot() {
  k3s etcd-snapshot save --name "backup-$(date +%Y%m%d%H%M%S)" >/dev/null 2>&1
  local snap
  snap=$(ls -t /var/lib/rancher/k3s/server/db/snapshots/backup-* 2>/dev/null | head -1)
  [ -n "$snap" ] && cp "$snap" "$STAGE/k3s/etcd-snapshot"
}
step k3s_snapshot

# --- Rancher docker volume (container paused for a consistent tar) ---
rancher_volume() {
  local vol
  vol=$(docker volume inspect -f '{{.Mountpoint}}' rancher_rancher-data)
  docker pause rancher >/dev/null
  tar -C "$vol" -cf "$STAGE/rancher/rancher-data.tar" . 
  local rc=$?
  docker unpause rancher >/dev/null
  [ $rc -eq 0 ] && cp /opt/rancher/compose.yaml "$STAGE/rancher/compose.yaml"
}
step rancher_volume

# --- Kubernetes resources (incl. secrets; restic encrypts) -----------
k8s_dump() {
  k3s kubectl get ns,sa,secret,configmap,pvc,deploy,sts,ds,svc,ingress,networkpolicy,clusterrole,clusterrolebinding,role,rolebinding,externalsecret,clustersecretstore -A -o yaml \
    > "$STAGE/k8s/resources.yaml" 2>/dev/null
  [ -s "$STAGE/k8s/resources.yaml" ]
}
step k8s_dump

# --- Host root secrets and platform files ----------------------------
root_files() {
  # Every regular file directly in /root (passwords, tokens, keys,
  # openbao-init.json, backup-s3.env, restic-password) plus /root/backups.
  find /root -maxdepth 1 -type f -exec cp -a {} "$STAGE/root/" \;
  cp -a /root/backups "$STAGE/root/backups" 2>/dev/null || true
  cp -a /etc/rancher/k3s/config.yaml "$STAGE/k3s/config.yaml" 2>/dev/null || true
}
step root_files

# --- PVC file trees (live copy; DBs covered by dumps above) ----------
# local-path PVC dirs: forgejo (repos+registry), seaweedfs
# (master/filer/volume), cliproxy auth, open-webui data, builder
# workspace, grafana data. Observability TSDB/logs are excluded
# (regenerable), postgres/openbao PVCs excluded (dump/snapshot above).
PVC_DIRS=()
for d in /var/lib/rancher/k3s/storage/pvc-*; do
  case "$d" in
    *forgejo*|*seaweedfs*|*cliproxy*|*open-webui*|*builder-workspace*|*grafana-data*)
      PVC_DIRS+=("$d") ;;
  esac
done
log "PVC dirs: ${#PVC_DIRS[@]}"

# --- restic backup + retention ---------------------------------------
log "== restic backup"
restic backup --tag viberator --host viberator-pilot \
  "$STAGE" "${PVC_DIRS[@]}" || STATUS=1
log "== restic forget/prune (7 daily, 4 weekly)"
restic forget --tag viberator --keep-daily 7 --keep-weekly 4 --prune || STATUS=1

# --- metrics for node-exporter textfile collector --------------------
mkdir -p "$TEXTFILE_DIR"
LAST_SUCCESS_FILE=/var/backups/viberator/last-success
[ "$STATUS" -eq 0 ] && date +%s > "$LAST_SUCCESS_FILE"
LAST_SUCCESS=$(cat "$LAST_SUCCESS_FILE" 2>/dev/null || echo 0)
cat > "$TEXTFILE_DIR/viberator-backup.prom.tmp" <<EOF
# HELP viberator_backup_success 1 if the last backup run succeeded.
# TYPE viberator_backup_success gauge
viberator_backup_success $([ "$STATUS" -eq 0 ] && echo 1 || echo 0)
# HELP viberator_backup_last_success_timestamp_seconds Unix time of last successful backup.
# TYPE viberator_backup_last_success_timestamp_seconds gauge
viberator_backup_last_success_timestamp_seconds $LAST_SUCCESS
# HELP viberator_backup_duration_seconds Duration of the last backup run.
# TYPE viberator_backup_duration_seconds gauge
viberator_backup_duration_seconds $(( $(date +%s) - START ))
EOF
mv "$TEXTFILE_DIR/viberator-backup.prom.tmp" "$TEXTFILE_DIR/viberator-backup.prom"

log "done status=$STATUS duration=$(( $(date +%s) - START ))s"
exit $STATUS
