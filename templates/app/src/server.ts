// Platform app template: Fastify + PostgreSQL + S3 + Keycloak OIDC.
// Rules (enforced by CI/platform): no direct egress except gateway,
// secrets only via env from External Secrets, groups checked per route.
import Fastify from "fastify";
import fastifyStatic from "./static.js";
import pg from "pg";
import { S3Client, ListObjectsV2Command } from "@aws-sdk/client-s3";
import { createRemoteJWKSet, jwtVerify } from "jose";
import { randomBytes, createHash } from "node:crypto";

const env = (k: string, d = "") => process.env[k] ?? d;
const APP = env("APP_NAME", "app");
const ISSUER = env("OIDC_ISSUER", "https://auth.vib.xmob.cz/realms/viberator");
const CLIENT_ID = env("OIDC_CLIENT_ID", APP);
const CLIENT_SECRET = env("OIDC_CLIENT_SECRET");
const REDIRECT = env("OIDC_REDIRECT_URI", `https://${APP}.vib.xmob.cz/auth/callback`);

export const db = new pg.Pool({ connectionString: env("DATABASE_URL") });
export const s3 = new S3Client({
  endpoint: env("S3_ENDPOINT", "http://seaweedfs-s3.data:8333"),
  region: "us-east-1",
  forcePathStyle: true,
  credentials: { accessKeyId: env("S3_ACCESS_KEY"), secretAccessKey: env("S3_SECRET_KEY") },
});
export const BUCKET = env("S3_BUCKET", APP);

const jwks = createRemoteJWKSet(new URL(`${ISSUER}/protocol/openid-connect/certs`));
type User = { sub: string; email?: string; groups: string[] };
const sessions = new Map<string, User>();

export async function requireGroup(req: any, reply: any, group: string) {
  const sid = (req.headers.cookie ?? "").match(/sid=([a-f0-9]+)/)?.[1];
  const user = sid ? sessions.get(sid) : undefined;
  if (!user) return reply.code(401).send({ error: "login required" });
  if (!user.groups.includes(group) && !user.groups.includes("ai-platform-admin"))
    return reply.code(403).send({ error: `group ${group} required` });
  req.user = user;
}

const app = Fastify({ logger: true });
app.get("/health", async () => ({ ok: true, app: APP }));

app.get("/auth/login", async (_req, reply) => {
  const verifier = randomBytes(32).toString("base64url");
  const challenge = createHash("sha256").update(verifier).digest("base64url");
  reply.header("set-cookie", `pkce=${verifier}; Path=/; HttpOnly; Secure; SameSite=Lax`);
  const url = `${ISSUER}/protocol/openid-connect/auth?client_id=${CLIENT_ID}` +
    `&response_type=code&scope=${encodeURIComponent("openid profile email groups")}` +
    `&redirect_uri=${encodeURIComponent(REDIRECT)}&code_challenge=${challenge}&code_challenge_method=S256`;
  return reply.redirect(url);
});

app.get("/auth/callback", async (req: any, reply) => {
  const verifier = (req.headers.cookie ?? "").match(/pkce=([A-Za-z0-9_-]+)/)?.[1] ?? "";
  const res = await fetch(`${ISSUER}/protocol/openid-connect/token`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "authorization_code", code: req.query.code,
      redirect_uri: REDIRECT, client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET, code_verifier: verifier,
    }),
  });
  const tok: any = await res.json();
  if (!tok.id_token) return reply.code(401).send({ error: "token exchange failed" });
  const { payload } = await jwtVerify(tok.id_token, jwks, { issuer: ISSUER, audience: CLIENT_ID });
  const sid = randomBytes(24).toString("hex");
  sessions.set(sid, {
    sub: String(payload.sub), email: payload.email as string,
    groups: (payload.groups as string[]) ?? [],
  });
  reply.header("set-cookie", `sid=${sid}; Path=/; HttpOnly; Secure; SameSite=Lax`);
  return reply.redirect("/");
});

app.get("/api/me", async (req: any, reply) => {
  await requireGroup(req, reply, `app-${APP}-user`);
  if (reply.sent) return;
  return req.user;
});

app.get("/api/files", async (req: any, reply) => {
  await requireGroup(req, reply, `app-${APP}-user`);
  if (reply.sent) return;
  const out = await s3.send(new ListObjectsV2Command({ Bucket: BUCKET }));
  return { files: (out.Contents ?? []).map((o) => o.Key) };
});

await fastifyStatic(app);
const port = Number(env("PORT", "3000"));
await app.listen({ port, host: "0.0.0.0" });
