# Platform app template
TypeScript / React+Vite / Fastify / PostgreSQL / S3 / Keycloak OIDC.
Provision with platform/bootstrap/14-provision-app.sh <name> in the
platform repo. Secrets arrive via env (External Secrets from OpenBao):
DATABASE_URL, S3_*, OIDC_CLIENT_SECRET, GATEWAY_KEY.
