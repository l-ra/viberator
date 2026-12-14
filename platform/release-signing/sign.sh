#!/bin/bash
# Release signing (#8). Runs only in the platform-admin/release-signing
# repository (schedule / manual dispatch by a platform admin). App
# repositories hold no secrets; this workflow holds the cosign key and
# the ci-release token.
#
# For each app in apps.txt it:
#   1. finds the latest successful push-to-main CI run,
#   2. downloads the image-tar artifact from that run and checks it
#      matches the run commit,
#   3. pushes the image to the Forgejo registry with the ci-release
#      machine token (write collaborator on this app repo only) and
#      cosign-signs the digest (key from Actions secret, classic .sig
#      format without transparency log: private registry, Kyverno
#      admission verifies with the public key in this repo; see the
#      signing block below for why not the bundle format),
#   4. opens a digest PR updating chart/values.yaml. A human merges it;
#      Fleet then deploys by digest. Already-deployed digests are skipped,
#      so the schedule is idempotent.
set -euo pipefail
FG="https://git.vib.xmob.cz/api/v1"
AUTH="ci-release:${RELEASE_TOKEN:?}"
export HOME="${HOME:-/tmp}"
mkdir -p "$HOME"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

api() { curl -fsS -u "$AUTH" -H 'Content-Type: application/json' "$@"; }
api_code() { curl -sS -o "$2" -w '%{http_code}' -u "$AUTH" \
  -H 'Content-Type: application/json' "$1" "${@:3}"; }

while IFS= read -r app; do
  case "$app" in ''|'#'*) continue;; esac
  echo "== $app"
  runs="$(api "$FG/repos/$app/actions/runs?limit=20")"
  run="$(printf '%s' "$runs" | jq -c '[.workflow_runs[]
    | select(.event=="push" and .prettyref=="main" and .status=="success"
             and .workflow_id=="ci.yaml")][0] // empty')"
  if [ -z "$run" ]; then echo "no successful push-to-main CI run, skip"; continue; fi
  run_id="$(printf '%s' "$run" | jq -r .id)"
  commit="$(printf '%s' "$run" | jq -r .commit_sha)"
  echo "run $run_id commit $commit"
  arts="$(api "$FG/repos/$app/actions/runs/$run_id/artifacts")"
  art_id="$(printf '%s' "$arts" | jq -r \
    '[.[] | select(.name=="image-tar")][0].id // empty')"
  if [ -z "$art_id" ]; then echo "no image-tar artifact, skip"; continue; fi
  curl -fsS -u "$AUTH" -o "$work/art.zip" \
    "$FG/repos/$app/actions/artifacts/$art_id/zip"
  rm -rf "$work/art"; mkdir -p "$work/art"
  unzip -o -q "$work/art.zip" -d "$work/art"
  art_commit="$(tr -d '[:space:]' < "$work/art/commit-sha.txt")"
  [ "$art_commit" = "$commit" ] || { echo "artifact commit mismatch"; exit 1; }
  # Push (idempotent), then resolve the registry digest: copying from
  # docker-archive can convert the manifest format, so the tar digest
  # is not necessarily the digest the registry serves.
  export REGISTRY_AUTH_FILE="$work/auth.json"
  printf '%s' "$RELEASE_TOKEN" | skopeo login --authfile "$REGISTRY_AUTH_FILE" \
    --username ci-release --password-stdin git.vib.xmob.cz
  skopeo copy --authfile "$REGISTRY_AUTH_FILE" \
    "docker-archive:$work/art/image.tar" "docker://git.vib.xmob.cz/$app:$commit"
  digest="$(skopeo inspect --authfile "$REGISTRY_AUTH_FILE" \
    "docker://git.vib.xmob.cz/$app:$commit" --format '{{.Digest}}')"
  image="git.vib.xmob.cz/$app@$digest"
  echo "image $image"
  # Already deployed?
  values_b64="$(api "$FG/repos/$app/contents/chart/values.yaml?ref=main" \
    | jq -r .content)"
  values="$(printf '%s' "$values_b64" | base64 -d)"
  if printf '%s' "$values" | grep -q "$digest"; then
    echo "digest $digest already in chart/values.yaml, skip"; continue
  fi
  # Sign if needed, then verify. Classic .sig tag format, not the
  # cosign v3 default Sigstore bundle: Kyverno's ClusterPolicy
  # verifyImages (21-kyverno.sh) cannot discover bundle signatures on
  # the Forgejo registry (no OCI referrers API; the bundle lands in a
  # referrers fallback tag the verifier does not read, verified
  # 2026-12-14: "no signatures found" for a bundle-signed image).
  # No transparency log either (private registry, verification uses
  # the public key with --insecure-ignore-tlog). The "already signed"
  # check therefore looks for the classic .sig tag specifically: a
  # bundle-only signature from the old workflow must not count.
  printf '%s' "$RELEASE_TOKEN" | cosign login git.vib.xmob.cz \
    --username ci-release --password-stdin
  if curl -fsS -u "$AUTH" "https://git.vib.xmob.cz/v2/$app/tags/list" \
       | grep -q "\"sha256-${digest#sha256:}.sig\""; then
    echo "already signed (classic .sig tag present)"
  else
    COSIGN_PASSWORD="${COSIGN_PASSWORD:?}" cosign sign \
      --key env://COSIGN_KEY --use-signing-config=false \
      --new-bundle-format=false --tlog-upload=false -y "$image"
  fi
  cosign verify --key cosign.pub --insecure-ignore-tlog "$image" >/dev/null
  echo "cosign verify ok: $image"
  # Digest PR.
  branch="ci/deploy-${commit:0:12}"
  open_pr="$(api "$FG/repos/$app/pulls?state=open&limit=50" | jq -r \
    --arg b "$branch" '[.[] | select(.head.ref==$b)][0].number // empty')"
  if [ -n "$open_pr" ]; then echo "digest PR #$open_pr already open"; continue; fi
  code="$(api_code "$FG/repos/$app/branches" "$work/resp.json" -X POST \
    -d "{\"new_branch_name\":\"$branch\",\"old_branch_name\":\"main\"}")"
  echo "create branch $branch -> $code"
  file_json="$(api "$FG/repos/$app/contents/chart/values.yaml?ref=$branch")"
  file_sha="$(printf '%s' "$file_json" | jq -r .sha)"
  new_values="$(printf '%s' "$values" \
    | sed -E "s|^image:.*|image: $image|")"
  body="$(jq -n --arg msg "chore(deploy): image $digest" \
    --arg content "$(printf '%s\n' "$new_values" | base64 -w0)" \
    --arg sha "$file_sha" --arg branch "$branch" \
    '{message:$msg, content:$content, sha:$sha, branch:$branch}')"
  api -X PUT "$FG/repos/$app/contents/chart/values.yaml" -d "$body" >/dev/null
  pr_body="$(jq -n --arg head "$branch" \
    --arg title "chore(deploy): signed image ${digest:0:19}…" \
    --arg body "Image built and Trivy-scanned by CI run $run_id (push to main, commit $commit), cosign-signed by release-signing. Merging deploys this digest via Fleet." \
    '{head:$head, base:"main", title:$title, body:$body}')"
  pr="$(api -X POST "$FG/repos/$app/pulls" -d "$pr_body")"
  echo "opened digest PR #$(printf '%s' "$pr" | jq -r .number)"
done < apps.txt
