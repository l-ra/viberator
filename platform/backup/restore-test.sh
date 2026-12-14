#!/usr/bin/env bash
# Restore test for the off-VPS backup (issue #11). Run as root on a
# THROWAWAY host with /root/backup-s3.env and /root/restic-password
# copied onto it. Restores the latest restic snapshot and verifies:
# PostgreSQL dump loads and answers queries, OpenBao raft snapshot
# restores and unseals, Forgejo repositories/registry are present,
# root secret files are present. Prints PASS/FAIL lines only; never
# prints secret values.
set -uo pipefail
RESTIC_VERSION=0.20.0
FAIL=0
ok()   { echo "PASS: $*"; }
bad()  { echo "FAIL: $*"; FAIL=1; }

# --- tools ------------------------------------------------------------
if ! restic version 2>/dev/null | grep -q "restic ${RESTIC_VERSION} "; then
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/restic.bz2" \
    "https://github.com/restic/restic/releases/download/v${RESTIC_VERSION}/restic_${RESTIC_VERSION}_linux_amd64.bz2"
  curl -fsSL -o "$tmp/SHA256SUMS" \
    "https://github.com/restic/restic/releases/download/v${RESTIC_VERSION}/SHA256SUMS"
  (cd "$tmp" && grep "restic_${RESTIC_VERSION}_linux_amd64.bz2" SHA256SUMS \
     | sed 's| .*|  restic.bz2|' | sha256sum -c - >/dev/null)
  python3 -c 'import bz2,sys; sys.stdout.buffer.write(bz2.decompress(open(sys.argv[1],"rb").read()))' "$tmp/restic.bz2" > /usr/local/bin/restic; chmod 755 /usr/local/bin/restic
fi
command -v docker >/dev/null || { apt-get update -qq && apt-get install -y -qq docker.io >/dev/null; }
systemctl start docker 2>/dev/null || service docker start

set -a; . /root/backup-s3.env; set +a
HOST=$(printf '%s' "$AWS_API_URL" | sed -E 's#^[a-z]+://##; s#/.*##')
export AWS_DEFAULT_REGION="${HOST%%.*}"
export RESTIC_REPOSITORY="s3:https://${HOST}/${AWS_BUCKET}/viberator"
export RESTIC_PASSWORD_FILE=/root/restic-password

restic snapshots --compact
rm -rf /restore; mkdir -p /restore
restic restore latest --target /restore >/dev/null && ok "restic restore latest" || bad "restic restore"
STAGE=$(find /restore -type d -path '*var/backups/viberator/staging' | head -1)
[ -n "$STAGE" ] && ok "staging tree found" || bad "staging tree"

# --- root secret files -------------------------------------------------
for f in openbao-init.json backup-s3.env restic-password cosign.key; do
  [ -s "$STAGE/root/$f" ] && ok "root/$f present" || bad "root/$f missing"
done

# --- PostgreSQL dump loads ---------------------------------------------
docker rm -f restore-pg >/dev/null 2>&1
docker run -d --name restore-pg --entrypoint sh \
  ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie \
  -c 'initdb -D /tmp/pgdata -U postgres --auth=trust >/dev/null && exec postgres -D /tmp/pgdata -c listen_addresses= -k /tmp' >/dev/null
export PGHOST=/tmp
for i in $(seq 1 30); do docker exec -e PGHOST=/tmp restore-pg pg_isready -U postgres >/dev/null 2>&1 && break; sleep 2; done
# pg_dumpall contains CREATE ROLE/DATABASE for existing objects; load
# tolerantly and then verify content.
docker exec -i -e PGHOST=/tmp restore-pg psql -U postgres -q -v ON_ERROR_STOP=0 \
  < "$STAGE/postgres/pg_dumpall.sql" >/dev/null 2>&1
DBS=$(docker exec -e PGHOST=/tmp restore-pg psql -U postgres -Atc \
  "select string_agg(datname,',') from pg_database where not datistemplate")
echo "databases: $DBS"
for db in keycloak forgejo openwebui gateway app_access_approval; do
  case ",$DBS," in *",$db,"*) ok "database $db";; *) bad "database $db";; esac
done
TABLES=$(docker exec -e PGHOST=/tmp restore-pg psql -U postgres -d keycloak -Atc \
  "select count(*) from information_schema.tables where table_schema='public'")
[ "${TABLES:-0}" -gt 50 ] && ok "keycloak tables=$TABLES" || bad "keycloak tables=$TABLES"
REQS=$(docker exec -e PGHOST=/tmp restore-pg psql -U postgres -d app_access_approval -Atc \
  "select count(*) from information_schema.tables where table_schema='public'")
[ "${REQS:-0}" -gt 0 ] && ok "app_access_approval tables=$REQS" || bad "app_access_approval tables"

# --- OpenBao raft snapshot restores and unseals ------------------------
docker rm -f restore-bao >/dev/null 2>&1
rm -rf /tmp/bao-data; mkdir -p /tmp/bao-data; chmod 777 /tmp/bao-data
cat > /tmp/bao.hcl <<'EOF'
storage "raft" { path = "/bao/data" }
listener "tcp" { address = "0.0.0.0:8200" cluster_address = "0.0.0.0:8201" tls_disable = true }
api_addr = "http://127.0.0.1:8200"
cluster_addr = "http://127.0.0.1:8201"
EOF
docker run -d --name restore-bao -p 127.0.0.1:18200:8200 \
  -v /tmp/bao-data:/bao/data -v /tmp/bao.hcl:/tmp/bao.hcl \
  -e BAO_ADDR=http://127.0.0.1:8200 \
  quay.io/openbao/openbao:2.7.3 server -config=/tmp/bao.hcl >/dev/null
sleep 5
# Fresh init (throwaway keys), then force-restore the real snapshot;
# afterwards the ORIGINAL unseal key from the backup must unseal it.
docker exec restore-bao bao operator init -key-shares=1 -key-threshold=1 -format=json > /tmp/bao-throwaway.json
docker cp "$STAGE/openbao/raft.snap" restore-bao:/tmp/raft.snap
docker exec restore-bao sh -c 'BAO_TOKEN=$(cat /tmp/throwaway-token 2>/dev/null) true' 2>/dev/null
TTOKEN=$(python3 -c 'import json;print(json.load(open("/tmp/bao-throwaway.json"))["root_token"])')
TUNSEAL=$(python3 -c 'import json;print(json.load(open("/tmp/bao-throwaway.json"))["unseal_keys_b64"][0])')
docker exec restore-bao bao operator unseal "$TUNSEAL" >/dev/null
docker exec -e BAO_TOKEN="$TTOKEN" restore-bao bao operator raft snapshot restore -force /tmp/raft.snap >/dev/null 2>&1
# After restore the seal belongs to the backed-up cluster.
UNSEAL=$(python3 -c "import json;print(json.load(open('$STAGE/root/openbao-init.json'))['unseal_keys_b64'][0])")
docker exec restore-bao bao operator unseal "$UNSEAL" >/dev/null 2>&1
SEALED=$(docker exec restore-bao bao status -format=json 2>/dev/null | python3 -c 'import sys,json;print(json.load(sys.stdin)["sealed"])' 2>/dev/null)
[ "$SEALED" = "False" ] && ok "openbao snapshot restored + unsealed with backed-up key" || bad "openbao sealed=$SEALED"
RTOKEN=$(python3 -c "import json;print(json.load(open('$STAGE/root/openbao-init.json'))['root_token'])")
KV=$(docker exec -e BAO_TOKEN="$RTOKEN" restore-bao bao kv list -format=json kv/platform 2>/dev/null | python3 -c 'import sys,json;print(len(json.load(sys.stdin)))' 2>/dev/null)
[ "${KV:-0}" -gt 0 ] && ok "openbao kv/platform entries=$KV" || bad "openbao kv entries=$KV"

# --- Forgejo repositories + registry -----------------------------------
FORGEJO_PVC=$(find /restore -type d -name '*forgejo*forgejo-data*' | head -1)
REPOS=$(find "$FORGEJO_PVC" -type d -name '*.git' 2>/dev/null | wc -l)
[ "$REPOS" -gt 0 ] && ok "forgejo git repositories=$REPOS" || bad "forgejo repositories=$REPOS"
REG=$(find "$FORGEJO_PVC" -path '*packages*' -type f 2>/dev/null | wc -l)
echo "forgejo package/registry files: $REG"
[ "$REG" -gt 0 ] && ok "forgejo registry/package files present" || bad "forgejo registry files"
SEA=$(find /restore -type d -name '*seaweedfs-volume*' | head -1)
[ -n "$SEA" ] && ok "seaweedfs volume tree present" || bad "seaweedfs volume tree"
[ -s "$STAGE/k3s/etcd-snapshot" ] && ok "k3s etcd snapshot present" || bad "k3s etcd snapshot"
[ -s "$STAGE/rancher/rancher-data.tar" ] && ok "rancher volume tar present" || bad "rancher tar"

docker rm -f restore-pg restore-bao >/dev/null 2>&1
echo "RESTORE TEST RESULT: $([ $FAIL -eq 0 ] && echo PASS || echo FAIL)"
exit $FAIL
