# ADR 0001: CI image build in the sandbox, release signing split

Date: 2026-12-14. Status: accepted (pilot). Issue #8.

## Context

App images were built on the host Docker and cosign-signed by hand.
Requirements: build in the sandbox namespace under gVisor with no
privileged pod and no Kubernetes credentials, egress only through the
proxy allowlist, and the cosign key plus registry push token available
only after merge to the protected branch, never to PR jobs.

Empirical constraints on the pilot (Forgejo 17.0.3, runner 12.13.3,
gVisor, restricted Pod Security):

- Rootless Docker/Podman/BuildKit need user namespaces; the default
  seccomp profile blocks `unshare`. A localhost seccomp profile derived
  from Docker's default profile plus the mount/namespace syscalls
  buildah needs works inside the gVisor guest while the pod stays
  restricted-PSS compliant (non-root, drop ALL, no privilege
  escalation, no service-account token).
- Buildah 1.42.2 (Alpine 3.23) builds with kernel overlay storage,
  `ignore_chown_errors`, OCI isolation (crun) and `--network host`
  (egress still forced through the proxy by NetworkPolicy + env).
  Buildah 1.46.1 fails in gVisor mounting overlay over the build
  context; newer versions are therefore not used until retested.
- The Forgejo automatic Actions token cannot push packages (verified:
  login succeeds, blob upload returns authentication required, with and
  without `permissions: packages: write`).
- Same-repository pull requests can read repository Actions secrets
  (verified with a dummy secret), so app repos must not hold the
  signing key or push token at all.
- Forgejo package push requires package write on the owning org team;
  a write/admin collaborator on a user-owned repo cannot push
  (verified 401). App repos therefore live in org `ai-platform`.

## Decision

- Runner: custom image (platform/runner/Dockerfile) = upstream
  forgejo-runner 12.13.3 + buildah 1.42.2, crun, netavark, skopeo,
  Trivy 0.77.0, cosign v3.1.6, nodejs for JS actions; pinned by digest
  in the sandbox deployment. Ephemeral registration per job
  (`register --ephemeral` + `one-job --wait` in a loop that wipes the
  workspace/build storage and kills leftover processes between jobs).
- App CI (templates/app/.forgejo/workflows/ci.yaml): template rules,
  buildah build, Trivy scan failing on fixable CRITICAL/HIGH
  (`--ignore-unfixed --exit-code 1`, DB from ghcr.io). PR runs do only
  this. Push to protected `main` additionally uploads the image tar as
  an artifact (3-day retention). App repos hold no Actions secrets.
- Release signing: separate private repo
  `platform-admin/release-signing` (schedule every 5 min + manual
  dispatch) is the only holder of the cosign key and the `ci-release`
  machine token (write:repository, write/read:package; org team
  ai-platform/ci-release with code/pulls/packages/actions write on the
  app repos it releases only). It verifies the artifact came from a
  successful push-to-main run and matches its commit, pushes the image
  tagged with the commit SHA, cosign-signs the registry digest
  (signing-config without transparency log), verifies, and opens a
  digest PR. A human merges it; Fleet deploys by digest. Chart-only
  merges do not retrigger CI (`paths-ignore: chart/**`).
- Branch protection on app `main`: direct push only platform-admin,
  required status check `ci / build (pull_request)`,
  `required_approvals: 0` in the pilot (the sole human approver cannot
  approve own PRs; the digest-PR merge is the approval gate). Raise to
  1 when the builder agent has its own Forgejo identity.

## Consequences

- PR authors (including the builder agent) cannot reach the signing
  key or push token, even by modifying the workflow.
- Release latency up to 5 minutes (schedule) unless dispatched manually.
- The runner image itself is still built on host Docker as bootstrap
  (platform tooling, not an app image); dogfooding it through CI is a
  later step.
- The seccomp profile is a node-local file
  (/var/lib/kubelet/seccomp/ci-runner.json); multi-node needs a
  distribution mechanism.
- Buildah is pinned to 1.42.2 until a newer version is retested in
  gVisor.
