#!/usr/bin/env python3
"""Import the local k3s cluster into Rancher and wait until it is active.

Runs on the pilot host as root. Idempotent: reuses an existing cluster
named viberator-pilot. The bootstrap password stays in
/root/.rancher-bootstrap-password and is never printed.
"""
import json, ssl, subprocess, sys, time, urllib.request

BASE = "https://127.0.0.1:8443"
PUBLIC_IP = sys.argv[1] if len(sys.argv) > 1 else "2.29.173.224"
CTX = ssl._create_unverified_context()

def req(method, path, body=None, token=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"Content-Type": "application/json"})
    if token:
        r.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(r, context=CTX, timeout=60) as resp:
        return json.loads(resp.read().decode() or "{}")

password = open("/root/.rancher-bootstrap-password").read().strip()
login = req("POST", "/v3-public/localProviders/local?action=login",
            {"username": "admin", "password": password})
token = login["token"]

# Server URL must be reachable from the downstream agent (same host here).
req("PUT", "/v3/settings/server-url", {"value": f"https://{PUBLIC_IP}:8443"}, token)

clusters = req("GET", "/v3/clusters?name=viberator-pilot", token=token)["data"]
if clusters:
    cluster = clusters[0]
else:
    cluster = req("POST", "/v3/cluster",
                  {"name": "viberator-pilot", "labels": {"env": "pilot"}}, token)
print("cluster", cluster["id"], cluster["state"])

tokens = req("GET", f"/v3/clusterregistrationtokens?clusterId={cluster['id']}",
             token=token)["data"]
if tokens:
    reg = tokens[0]
else:
    reg = req("POST", "/v3/clusterregistrationtokens",
              {"clusterId": cluster["id"]}, token)
manifest_url = reg["manifestUrl"]
print("applying registration manifest")
# Rancher serves a self-signed cert until a real domain exists; fetch with
# verification off, the manifest itself carries the CA checksum for the agent.
with urllib.request.urlopen(manifest_url, context=CTX, timeout=60) as resp:
    open("/root/rancher-import.yaml", "wb").write(resp.read())
subprocess.run(["k3s", "kubectl", "apply", "-f", "/root/rancher-import.yaml"], check=True)

for _ in range(90):
    c = req("GET", f"/v3/clusters/{cluster['id']}", token=token)
    print("state", c["state"])
    if c["state"] == "active":
        break
    time.sleep(10)
else:
    sys.exit("cluster did not become active")

# Fleet: the cluster should appear in the fleet-default workspace.
out = subprocess.run(["k3s", "kubectl", "-n", "cattle-fleet-system", "get", "pods",
                      "--no-headers"], capture_output=True, text=True)
print(out.stdout or out.stderr)
print("import done")
