# Forgejo Actions runner with OCI build tooling (#8, phase 6 step 4).
# Upstream runner (host executor) + rootless buildah for Dockerfile builds
# inside the gVisor sandbox, Trivy for image scanning, cosign for the
# release-signing workflow. No Docker daemon anywhere.
# Built and pushed by platform/bootstrap/20-ci-build-sign.sh; the sandbox
# deployment pins the resulting image by digest.
FROM code.forgejo.org/forgejo/runner:12.13.3@sha256:89b58bbed7d829a0a9f50044440c6d7139df656fdb0e47767c1d7b46e48da3ac

USER root
# buildah 1.42.2 is the newest line verified to build in the sandbox:
# 1.43+ mounts an overlay over the build context, which fails in gVisor
# (fuse/kernel overlay userxattr). See docs/install-log.md.
RUN apk add --no-cache \
      buildah=1.42.2-r1 \
      crun=1.28-r0 \
      curl=8.23.0-r0 \
      jq=1.8.2-r0 \
      netavark=1.16.1-r0 \
      nodejs=24.24.0-r0 \
      skopeo=1.20.1-r0 \
      unzip=6.0-r16 \
 && addgroup -g 1000 runner \
 && adduser -D -u 1000 -G runner -h /tmp runner \
 && printf 'runner:100000:65536\n' > /etc/subuid \
 && printf 'runner:100000:65536\n' > /etc/subgid \
 && printf 'unqualified-search-registries = ["docker.io"]\n' \
      > /etc/containers/registries.conf

ARG TRIVY_VERSION=0.77.0
ARG TRIVY_SHA256=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
ARG COSIGN_VERSION=v3.1.6
ARG COSIGN_SHA256=318a99ade4156a0c4113aa983b46c0a0830fa7896a096c63121ee47b610a94c6
RUN cd /tmp \
 && curl -fsSL -o trivy.tar.gz \
      "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" \
 && echo "${TRIVY_SHA256}  trivy.tar.gz" | sha256sum -c - \
 && tar -xzf trivy.tar.gz trivy \
 && install -m 0755 trivy /usr/local/bin/trivy \
 && curl -fsSL -o cosign \
      "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-amd64" \
 && echo "${COSIGN_SHA256}  cosign" | sha256sum -c - \
 && install -m 0755 cosign /usr/local/bin/cosign \
 && rm -f trivy.tar.gz trivy cosign \
 && buildah --version && trivy --version && cosign version 2>/dev/null | grep GitVersion

USER 1000
