#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# scripts/act-release.sh — run .github/workflows/avd.yml locally via `act`
# and (optionally) produce a real GitHub release for both AVD targets.
#
#   ./scripts/act-release.sh image          # build the runner image
#   ./scripts/act-release.sh build          # both AVD builds, NO release
#   ./scripts/act-release.sh release        # both builds + real GH release
#   ./scripts/act-release.sh build -j build-avd   # one target only
#
# Env:
#   IMAGE           image tag            (default: gki-act:local)
#   JOBS            concurrent jobs      (default: 1)
#   KSU_COMMIT      optional KSU override
#   GITHUB_TOKEN    PAT; required for `release`, optional for `build`
#   ACT_ARTIFACTS   artifact server dir  (default: ./.act/artifacts)
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

IMAGE="${IMAGE:-gki-act:local}"
WORKFLOW_SRC=".github/workflows/avd.yml"
WORKFLOW="$REPO_ROOT/.act/avd.act.yml"   # generated overlay, see render_overlay()
JOBS="${JOBS:-1}"
ACT_ARTIFACTS="${ACT_ARTIFACTS:-$REPO_ROOT/.act/artifacts}"

die() { echo "error: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Derive an act-only overlay of avd.yml instead of editing the real workflow.
# The single change: neutralise `endersonmenezes/free-disk-space@v3`, because
# this image is already slim and that action runs
#   apt-get purge -y azure-cli google-cloud-cli temurin-* *llvm* ...
# whose globs match no package in an Ubuntu base -> exit 100 -> job fails.
# Everything else in avd.yml is already act-compatible.
# ---------------------------------------------------------------------------
render_overlay() {
  mkdir -p "$(dirname "$WORKFLOW")"

  awk '
    { line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (line[i] ~ /^[[:space:]]*if: true[[:space:]]*$/) {
          for (j = i + 1; j <= i + 8 && j <= NR; j++) {
            if (line[j] ~ /free-disk-space/) { line[i] = "      if: false"; break }
            if (line[j] ~ /^[[:space:]]*- name:/) break
          }
        }
        print line[i]
      }
    }
  ' "$WORKFLOW_SRC" > "$WORKFLOW"

  # Contract check: we expect exactly 3 neutralised steps and no leftover
  # `if: true`. Fail loudly if avd.yml drifted so the overlay is not trusted.
  local n_fds n_true
  n_fds=$(grep -c 'endersonmenezes/free-disk-space' "$WORKFLOW" || true)
  n_true=$(grep -c 'if: true' "$WORKFLOW" || true)
  [[ "$n_true" == "0" ]] || die "overlay still has $n_true 'if: true' (expected 0)"
  [[ "$n_fds" == "3" ]]  || [[ "$n_fds" == "0" ]] \
    || die "overlay: found $n_fds free-disk-space steps, expected 0 or 3"
  echo "   overlay: $WORKFLOW (free-disk-space neutralised: ${n_fds})"
}

preflight() {
  command -v act    >/dev/null || die "act not found: brew install act"
  command -v docker >/dev/null || die "docker not found"

  # upload-artifact/download-artifact @v4 need a recent act artifact server.
  local ver
  ver=$(act --version 2>/dev/null | awk '{print $NF}' | sed 's/^v//')
  echo "   act ${ver:-unknown}" >&2
  case "$ver" in
    0.2.[0-5]*|0.2.60) echo "   warning: act < 0.2.61 may not support actions/*-artifact@v4" >&2 ;;
  esac

  # Each target does its own repo sync (~6-10 GB) plus a bazel out tree
  # (~20-40 GB), and act gives every job its own container. Peak per job is
  # roughly 50 GB; act tears containers down between jobs, so --concurrent-jobs 1
  # needs ~60 GB free, --concurrent-jobs 2 needs ~110 GB.
  local avail_gb
  # -Pk is POSIX and works on both BSD (macOS) and GNU df. $4 is KB.
  avail_gb=$(df -Pk . | awk 'NR==2 {print int($4/1024/1024)}')
  local need_gb=$(( JOBS >= 2 ? 110 : 60 ))
  if (( avail_gb < need_gb )); then
    echo "warning: ${avail_gb} GB free on docker data root, ~${need_gb} GB recommended for JOBS=${JOBS}" >&2
    echo "         (bazel will fail with 'No space left on device' otherwise)" >&2
  fi
}

cmd_image() {
  echo ">> building $IMAGE"
  DOCKER_BUILDKIT=1 docker build \
    -f docker/act/Dockerfile \
    -t "$IMAGE" \
    docker/act
}

act_run() {
  local release_type="$1"; shift
  render_overlay
  mkdir -p "$ACT_ARTIFACTS"

  local -a args=(
    workflow_dispatch
    -W "$WORKFLOW"
    -P "ubuntu-latest=${IMAGE}"
    --artifact-server-path "$ACT_ARTIFACTS"
    --container-architecture linux/amd64
    --container-options "--shm-size=4g"
    --pull=false
    --concurrent-jobs "$JOBS"
    --input "release_type=${release_type}"
    --input "ksu_commit=${KSU_COMMIT:-}"
  )

  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    args+=( -s "GITHUB_TOKEN=${GITHUB_TOKEN}" )
  fi

  act "${args[@]}" "$@"
}

cmd_build() {
  preflight
  echo ">> act: both AVD builds, release_type=Actions (no release side effects)"
  act_run Actions "$@"
  echo ">> artifacts under: $ACT_ARTIFACTS"
}

cmd_release() {
  preflight
  [[ -n "${GITHUB_TOKEN:-}" ]] || die "GITHUB_TOKEN required for release"

  # Hard guard: this path creates REAL tags and a REAL release in
  # $GITHUB_REPOSITORY, because avd.yml derives it from the git remote.
  local slug
  slug=$(git remote get-url origin \
         | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')
  [[ -n "${FORCE_RELEASE:-}" ]] || {
    echo "About to create a real release on: ${slug}"
    echo "Set FORCE_RELEASE=1 to confirm, or run './scripts/act-release.sh build' instead."
    exit 1
  }

  echo ">> act: both AVD builds + release on ${slug}"
  act_run Release "$@"
}

case "${1:-}" in
  image)   shift; cmd_image "$@" ;;
  build)   shift; cmd_build "$@" ;;
  release) shift; cmd_release "$@" ;;
  *) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
