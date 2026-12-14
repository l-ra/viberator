#!/usr/bin/env python3
"""Pilot VM lifecycle on Hetzner Cloud: provision / pause / resume / status.

Standalone, standard library only. Needs a Hetzner Cloud API token with
Read & Write permission for the pilot project:

    export HETZNER_API_TOKEN=...        # never commit this
    python3 scripts/hetzner_pilot.py status
    python3 scripts/hetzner_pilot.py pause    # shutdown, snapshot, delete server
    python3 scripts/hetzner_pilot.py resume   # recreate from snapshot, same IP

Pause keeps the primary IPv4 (auto_delete=false) and the firewall, so DNS
stays valid; while paused you pay only for the snapshot and the IP.
State (ids only, no secrets) is cached in hetzner-state.json next to this
script, but everything is also rediscovered from the API by name/labels,
so a fresh clone works without the state file.
"""
import json, os, sys, time, urllib.error, urllib.request

API = "https://api.hetzner.cloud/v1"

def call(method, path, body=None):
    token = os.environ.get("HETZNER_API_TOKEN")
    if not token:
        sys.exit("set HETZNER_API_TOKEN (Hetzner Console -> project -> Security -> API Tokens, Read & Write)")
    req = urllib.request.Request(
        API + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {token}",
                 "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            raw = resp.read().decode()
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        return e.code, json.loads(raw) if raw else {}

STATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hetzner-state.json")
NAME = "viberator-pilot"
TYPE = "ccx33"
LOCATION = "hel1"
IMAGE = "ubuntu-24.04"

def load():
    return json.load(open(STATE)) if os.path.exists(STATE) else {}

def save(s):
    json.dump(s, open(STATE, "w"), indent=1)

def must(status, body, what):
    if status >= 300:
        sys.exit(f"{what} failed: HTTP {status} {json.dumps(body)[:400]}")
    return body

def wait_action(action_id, what, timeout=1800):
    start = time.time()
    while time.time() - start < timeout:
        status, body = call("GET", f"/actions/{action_id}")
        a = must(status, body, what)["action"]
        if a["status"] == "success":
            return a
        if a["status"] == "error":
            sys.exit(f"{what} action error: {a.get('error')}")
        time.sleep(10)
    sys.exit(f"{what} timed out after {timeout}s")

def find_server():
    status, body = call("GET", f"/servers?name={NAME}")
    servers = must(status, body, "list servers")["servers"]
    return servers[0] if servers else None

def ensure_ssh_key():
    pub = open(os.path.expanduser("~/.ssh/id_ed25519.pub")).read().strip()
    status, body = call("GET", "/ssh_keys")
    for k in must(status, body, "list ssh keys")["ssh_keys"]:
        if k["public_key"].split()[1] == pub.split()[1]:
            return k["id"]
    status, body = call("POST", "/ssh_keys", {"name": "muse", "public_key": pub})
    return must(status, body, "create ssh key")["ssh_key"]["id"]

def ensure_firewall():
    status, body = call("GET", "/firewalls")
    for f in must(status, body, "list firewalls")["firewalls"]:
        if f["name"] == "viberator-pilot":
            return f["id"]
    rules = [{"direction": "in", "protocol": "tcp", "port": p,
              "source_ips": ["0.0.0.0/0", "::/0"], "description": d}
             for p, d in [("22", "ssh"), ("80", "http"), ("443", "https")]]
    rules.append({"direction": "in", "protocol": "icmp",
                  "source_ips": ["0.0.0.0/0", "::/0"], "description": "ping"})
    status, body = call("POST", "/firewalls", {"name": "viberator-pilot", "rules": rules})
    return must(status, body, "create firewall")["firewall"]["id"]

def protect(server_id, on):
    status, body = call("POST", f"/servers/{server_id}/actions/change_protection",
                        {"delete": on, "rebuild": on})
    a = must(status, body, "change protection")["action"]
    wait_action(a["id"], "change protection", 300)

def create_server(image, ssh_key_id, firewall_id, primary_ipv4_id=None):
    payload = {"name": NAME, "server_type": TYPE, "image": image, "location": LOCATION,
               "ssh_keys": [ssh_key_id] if ssh_key_id else [],
               "firewalls": [{"firewall": firewall_id}],
               "labels": {"project": "viberator", "role": "pilot"},
               "start_after_create": True}
    if primary_ipv4_id:
        payload["public_net"] = {"enable_ipv4": True, "enable_ipv6": True,
                                 "ipv4": primary_ipv4_id}
    status, body = call("POST", "/servers", payload)
    body = must(status, body, "create server")
    for a in body.get("next_actions", []):
        wait_action(a["id"], "server create follow-up", 900)
    return body["server"]

def keep_primary_ip(server):
    ipv4 = server["public_net"]["ipv4"]
    status, body = call("PUT", f"/primary_ips/{ipv4['id']}",
                        {"name": "viberator-pilot-ipv4", "auto_delete": False})
    if status == 409:  # name taken by the kept IP from a previous life
        status, body = call("PUT", f"/primary_ips/{ipv4['id']}", {"auto_delete": False})
    must(status, body, "keep primary ip")
    return ipv4["id"], ipv4["ip"]

def provision():
    if find_server():
        sys.exit("server already exists")
    s = load()
    s["ssh_key_id"] = ensure_ssh_key()
    s["firewall_id"] = ensure_firewall()
    server = create_server(IMAGE, s["ssh_key_id"], s["firewall_id"],
                           s.get("primary_ipv4_id"))
    s["primary_ipv4_id"], s["ipv4"] = keep_primary_ip(server)
    s.update(server_id=server["id"], type=TYPE, location=LOCATION, state="running")
    protect(server["id"], True)
    save(s)
    print(json.dumps(s, indent=1))

def pause():
    server = find_server()
    if not server:
        sys.exit("no server to pause")
    s = load()
    if server["status"] != "off":
        status, body = call("POST", f"/servers/{server['id']}/actions/shutdown", {})
        wait_action(must(status, body, "shutdown")["action"]["id"], "shutdown", 600)
    status, body = call("POST", f"/servers/{server['id']}/actions/create_image",
                        {"type": "snapshot", "description": f"{NAME} pause snapshot",
                         "labels": {"project": "viberator", "role": "pause"}})
    body = must(status, body, "create snapshot")
    wait_action(body["action"]["id"], "snapshot")
    s["snapshot_id"] = body["image"]["id"]
    protect(server["id"], False)
    status, body = call("DELETE", f"/servers/{server['id']}")
    wait_action(must(status, body, "delete server")["action"]["id"], "delete server", 600)
    s.update(server_id=None, state="paused")
    save(s)
    print(json.dumps(s, indent=1))

def discover():
    """Fill missing ids from the API so a fresh clone can resume."""
    s = load()
    if not s.get("snapshot_id"):
        status, body = call("GET", "/images?type=snapshot&label_selector=role%3Dpause")
        images = must(status, body, "list snapshots")["images"]
        if images:
            s["snapshot_id"] = sorted(images, key=lambda i: i["created"])[-1]["id"]
    if not s.get("firewall_id"):
        s["firewall_id"] = ensure_firewall()
    if not s.get("primary_ipv4_id"):
        status, body = call("GET", "/primary_ips?name=viberator-pilot-ipv4")
        ips = must(status, body, "list primary ips")["primary_ips"]
        if ips:
            s["primary_ipv4_id"], s["ipv4"] = ips[0]["id"], ips[0]["ip"]
    if not s.get("ssh_key_id"):
        status, body = call("GET", "/ssh_keys")
        keys = must(status, body, "list ssh keys")["ssh_keys"]
        if keys:
            s["ssh_key_id"] = keys[0]["id"]
    return s

def resume():
    if find_server():
        sys.exit("server already exists")
    s = discover()
    if not s.get("snapshot_id"):
        sys.exit("no pause snapshot found")
    server = create_server(s["snapshot_id"], s.get("ssh_key_id"),
                           s["firewall_id"], s.get("primary_ipv4_id"))
    s.update(server_id=server["id"], state="running")
    protect(server["id"], True)
    save(s)
    print(json.dumps(s, indent=1))

def status_cmd():
    server = find_server()
    print(json.dumps({"state_file": load(),
                      "server": {k: server[k] for k in ("id", "name", "status")}
                      if server else None}, indent=1))

if __name__ == "__main__":
    {"provision": provision, "pause": pause, "resume": resume,
     "status": status_cmd}[sys.argv[1]]()
