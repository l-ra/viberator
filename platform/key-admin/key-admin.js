// gateway key-admin sidecar (#14).
//
// agentgateway standalone serves its config-resource admin API only on
// 127.0.0.1:15000 with no authentication; anyone who can reach it can
// list/create/delete virtual keys and edit models/policies. It must never
// be exposed directly. This sidecar runs in the same pod (same loopback),
// requires a bearer token, and exposes only per-user virtual-key CRUD:
// names must match user-<username> and the daily token budget is capped.
// The access-approval app is the only intended caller (NetworkPolicy).
//
// Requires agentgateway config.storage.mode=hybrid so keys created through
// the admin API persist in the gateway PostgreSQL database and survive
// restarts; file-defined keys (chat, builder) stay in the config file.
import { createServer } from "node:http";
import { randomBytes, timingSafeEqual } from "node:crypto";

const TOKEN = process.env.KEY_ADMIN_TOKEN ?? "";
const ADMIN = process.env.AGENTGATEWAY_ADMIN_URL ?? "http://127.0.0.1:15000";
const PORT = Number(process.env.PORT ?? "15001");
const MAX_DAILY_TOKENS = 5_000_000;
const NAME_RE = /^user-[a-z0-9][a-z0-9._-]{0,63}$/;

if (!TOKEN) {
  console.error("KEY_ADMIN_TOKEN is required");
  process.exit(1);
}

function authed(req) {
  const got = Buffer.from((req.headers.authorization ?? "").replace(/^Bearer /, ""));
  const want = Buffer.from(TOKEN);
  return got.length === want.length && timingSafeEqual(got, want);
}

function send(reply, code, body) {
  reply.writeHead(code, { "content-type": "application/json" });
  reply.end(JSON.stringify(body));
}

async function admin(path, init = {}) {
  const res = await fetch(`${ADMIN}${path}`, {
    ...init,
    headers: { "content-type": "application/json", ...(init.headers ?? {}) },
  });
  const text = await res.text();
  let body = null;
  try { body = JSON.parse(text); } catch { /* keep null */ }
  if (!res.ok) {
    const msg = (body?.error ?? body?.message ?? text ?? "")
      .toString().replace(/sk-[A-Za-z0-9_-]+/g, "sk-REDACTED").slice(0, 300);
    throw Object.assign(new Error(`agentgateway admin ${res.status}: ${msg}`),
      { status: res.status });
  }
  return body;
}

async function listKeys() {
  const body = await admin("/api/config/resources/llm.apiKey");
  return (body?.resources ?? []).map((r) => ({
    id: r.id ?? r.value?.metadata?.id,
    value: r.value ?? r,
  }));
}

async function findKey(name) {
  return (await listKeys()).find((k) => k.value?.metadata?.name === name);
}

function publicView(k) {
  return {
    exists: true,
    id: k.id,
    name: k.value?.metadata?.name,
    allowedModels: k.value?.allowedModels ?? null,
    budgets: k.value?.budgets ?? null,
  };
}

const server = createServer(async (req, reply) => {
  try {
    const url = new URL(req.url, "http://localhost");
    if (req.method === "GET" && url.pathname === "/healthz")
      return send(reply, 200, { ok: true });
    if (!authed(req)) return send(reply, 401, { error: "unauthorized" });

    const m = url.pathname.match(/^\/keys\/([^/]+)$/);
    if (m && req.method === "GET") {
      const name = decodeURIComponent(m[1]);
      if (!NAME_RE.test(name)) return send(reply, 400, { error: "bad key name" });
      const k = await findKey(name);
      return k ? send(reply, 200, publicView(k))
               : send(reply, 404, { exists: false, name });
    }
    if (m && req.method === "DELETE") {
      const name = decodeURIComponent(m[1]);
      if (!NAME_RE.test(name)) return send(reply, 400, { error: "bad key name" });
      const k = await findKey(name);
      if (!k) return send(reply, 404, { exists: false, name });
      await admin(`/api/config/resources/llm.apiKey/${encodeURIComponent(k.id)}`,
        { method: "DELETE" });
      return send(reply, 200, { deleted: true, name, id: k.id });
    }
    if (req.method === "POST" && url.pathname === "/keys") {
      let raw = "";
      for await (const chunk of req) raw += chunk;
      const { name, dailyTokens } = JSON.parse(raw || "{}");
      if (!NAME_RE.test(name ?? ""))
        return send(reply, 400, { error: "name must match user-<username>" });
      if (!Number.isInteger(dailyTokens) || dailyTokens < 1 ||
          dailyTokens > MAX_DAILY_TOKENS)
        return send(reply, 400,
          { error: `dailyTokens must be an integer 1..${MAX_DAILY_TOKENS}` });
      const existing = await findKey(name);
      if (existing) return send(reply, 409, publicView(existing));
      const key = `sk-${randomBytes(24).toString("hex")}`;
      const body = await admin("/api/config/resources/llm.apiKey", {
        method: "PUT",
        body: JSON.stringify({
          resources: [{
            value: {
              key,
              metadata: { name, user: name },
              allowedModels: ["*"],
              budgets: [{
                name: "daily-tokens",
                limit: { unit: "Tokens", amount: dailyTokens },
                window: { rolling: "24h" },
                onBudgetExceeded: "Block",
              }],
            },
          }],
        }),
      });
      const created = (body?.resources ?? [])
        .map((r) => ({ id: r.id ?? r.value?.metadata?.id, value: r.value ?? r }))
        .find((k) => k.value?.metadata?.name === name) ?? await findKey(name);
      // The key value is returned exactly once, to the provisioning app,
      // which hands it to the admin for delivery and stores only metadata.
      return send(reply, 201, { id: created?.id, name, key, dailyTokens });
    }
    return send(reply, 404, { error: "not found" });
  } catch (e) {
    console.error(e.message);
    return send(reply, e.status && e.status < 500 ? e.status : 502,
      { error: e.message });
  }
});

server.listen(PORT, "0.0.0.0", () =>
  console.log(`key-admin listening on ${PORT}, admin=${ADMIN}`));
