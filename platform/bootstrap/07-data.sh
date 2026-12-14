#!/usr/bin/env bash
# Data foundation (#11 first half): CloudNativePG + PostgreSQL, SeaweedFS,
# OpenBao, External Secrets. Idempotent. Run as root from a repo checkout.
# OpenBao unseal keys/root token: /root/openbao-init.json (0600), never in git.
set -euo pipefail
cd "$(dirname "$0")/../.."
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

CNPG_CHART=0.30.0
SEAWEEDFS_CHART=4.57.0
OPENBAO_CHART=0.30.8
ESO_CHART=2.15.0

k3s kubectl apply -f platform/manifests/kube-api-egress.yaml

helm repo add cnpg https://cloudnative-pg.github.io/charts >/dev/null 2>&1 || true
helm repo add seaweedfs https://seaweedfs.github.io/seaweedfs/helm >/dev/null 2>&1 || true
helm repo add openbao https://openbao.github.io/openbao-helm >/dev/null 2>&1 || true
helm repo add external-secrets https://charts.external-secrets.io >/dev/null 2>&1 || true
helm repo update >/dev/null

helm upgrade --install cnpg cnpg/cloudnative-pg --version "${CNPG_CHART}" -n data --wait --timeout 5m
k3s kubectl apply -f platform/manifests/postgres.yaml
k3s kubectl -n data wait --for=condition=Ready clusters.postgresql.cnpg.io/postgres --timeout=600s

helm upgrade --install seaweedfs seaweedfs/seaweedfs --version "${SEAWEEDFS_CHART}" \
  -n data -f platform/values/seaweedfs.yaml --wait --timeout 10m

helm upgrade --install openbao openbao/openbao --version "${OPENBAO_CHART}" \
  -n data -f platform/values/openbao.yaml --wait --timeout 5m || true
for i in $(seq 1 60); do
  phase="$(k3s kubectl -n data get pod openbao-0 -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  [ "${phase}" = "Running" ] && break
  sleep 5
done
k3s kubectl -n data get pod openbao-0

# Init + unseal OpenBao (once; keys stay on the host).
bao() { k3s kubectl -n data exec openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 bao "$@"; }
for i in $(seq 1 30); do bao status >/dev/null 2>&1 && break; bao status 2>&1 | grep -qi sealed && break; sleep 5; done
if [ ! -s /root/openbao-init.json ]; then
  bao operator init -key-shares=1 -key-threshold=1 -format=json > /root/openbao-init.json
  chmod 600 /root/openbao-init.json
fi
if bao status -format=json 2>/dev/null | grep -q '"sealed": true'; then
  bao operator unseal "$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["unseal_keys_b64"][0])')" >/dev/null
fi
ROOT_TOKEN="$(python3 -c 'import json;print(json.load(open("/root/openbao-init.json"))["root_token"])')"
baor() { k3s kubectl -n data exec openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="${ROOT_TOKEN}" bao "$@"; }
baor secrets list -format=json | grep -q '"kv/"' || baor secrets enable -path=kv kv-v2
baor auth list -format=json | grep -q '"kubernetes/"' || baor auth enable kubernetes
baor write auth/kubernetes/config \
  kubernetes_host="https://10.43.0.1:443" \
  token_reviewer_jwt="$(k3s kubectl -n data create token external-secrets --duration=8760h 2>/dev/null || echo pending)" \
  kubernetes_ca_cert="$(k3s kubectl config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d)" >/dev/null || true
baor policy write eso-read - <<'EOF'
path "kv/data/*" { capabilities = ["read"] }
path "kv/metadata/*" { capabilities = ["read", "list"] }
EOF
baor write auth/kubernetes/role/eso \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=data \
  policies=eso-read ttl=1h >/dev/null

helm upgrade --install external-secrets external-secrets/external-secrets \
  --version "${ESO_CHART}" -n data --wait --timeout 5m
# ESO service account now exists; refresh the token reviewer JWT.
baor write auth/kubernetes/config \
  kubernetes_host="https://10.43.0.1:443" \
  token_reviewer_jwt="$(k3s kubectl -n data create token external-secrets --duration=8760h)" \
  kubernetes_ca_cert="$(k3s kubectl config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d)" >/dev/null

cat <<'EOF' | k3s kubectl apply -f -
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: openbao
spec:
  provider:
    vault:
      server: "http://openbao.data.svc:8200"
      path: kv
      version: v2
      auth:
        kubernetes:
          mountPath: kubernetes
          role: eso
          serviceAccountRef:
            name: external-secrets
            namespace: data
EOF
k3s kubectl get clustersecretstore openbao
k3s kubectl -n data get pods
bao status | head -8
