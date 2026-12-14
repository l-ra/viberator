# Platform app template
TypeScript / React+Vite / Fastify / PostgreSQL / S3 / Keycloak OIDC.
Provision with platform/bootstrap/14-provision-app.sh <name> in the
platform repo. Secrets arrive via env (External Secrets from OpenBao):
DATABASE_URL, S3_*, OIDC_CLIENT_SECRET, GATEWAY_KEY.

## CI and release

`.forgejo/workflows/ci.yaml` builds the Dockerfile with rootless buildah
in the gVisor sandbox runner and scans the image with Trivy (fails on
fixable CRITICAL/HIGH). Pull requests only build and scan; this repo
holds no Actions secrets. After merge to protected `main`, CI uploads
the image tar as an artifact. The separate `platform-admin/release-signing`
repo (the only place holding the cosign key and the ci-release token)
pushes it to the Forgejo registry, cosign-signs the registry digest and
opens a digest PR for `chart/values.yaml`; merging it deploys by digest
via Fleet.
