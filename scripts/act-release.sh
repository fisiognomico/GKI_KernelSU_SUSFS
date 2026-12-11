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
#   CONTAINER_ENGINE podman|docker      (default: podman)
#   PODMAN_SOCKET    podman API socket  (default: $XDG_RUNTIME_DIR/podman/podman.sock, or .act/podman.sock)
#   DOCKER_HOST      explicit endpoint for act; wins over PODMAN_SOCKET
#   IMAGE            image tag          (default: localhost/gki-act:local)
#   JOBS             concurrent jobs      (default: 1)
#   ROOT_FLAVOR      root implementation for the AVD build
#                    (default: KernelSU-Next; also KernelSU, BakaSU, None)
#   GITHUB_TOKEN     PAT; required for `release`, optional for `build`
#   ACT_ARTIFACTS    artifact server dir  (default: ./.act/artifacts)
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

ENGINE="${CONTAINER_ENGINE:-podman}"
IMAGE="${IMAGE:-localhost/gki-act:local}"
if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
  PODMAN_SOCKET="${PODMAN_SOCKET:-$XDG_RUNTIME_DIR/podman/podman.sock}"
else
  PODMAN_SOCKET="${PODMAN_SOCKET:-$REPO_ROOT/.act/podman.sock}"
fi
WORKFLOW_SRC=".github/workflows/avd.yml"
WORKFLOW="$REPO_ROOT/.act/avd.act.yml"   # generated overlay, see render_overlay()
JOBS="${JOBS:-1}"
ACT_ARTIFACTS="${ACT_ARTIFACTS:-$REPO_ROOT/.act/artifacts}"

# podman speaks docker's API on its rootless socket; act reads DOCKER_HOST.
if [[ "$ENGINE" == podman && -z "${DOCKER_HOST:-}" ]]; then
  export DOCKER_HOST="unix://$PODMAN_SOCKET"
fi

die() { echo "error: $*" >&2; exit 1; }

# podman is daemonless, but act needs its docker-compat API; serve it on demand
# (no systemd unit required).
PODMAN_SERVICE_PID=""
ensure_api_socket() {
  [[ "$ENGINE" == podman && "${DOCKER_HOST:-}" == "unix://$PODMAN_SOCKET" ]] || return 0
  curl -sf --unix-socket "$PODMAN_SOCKET" http://d/_ping >/dev/null 2>&1 && return 0
  mkdir -p "$REPO_ROOT/.act" "$(dirname "$PODMAN_SOCKET")"
  nohup podman system service --time=0 "unix://$PODMAN_SOCKET" \
    >"$REPO_ROOT/.act/podman-service.log" 2>&1 &
  PODMAN_SERVICE_PID=$!
  trap 'kill "$PODMAN_SERVICE_PID" 2>/dev/null || true' EXIT
  local i=0
  while (( i < 50 )); do
    curl -sf --unix-socket "$PODMAN_SOCKET" http://d/_ping >/dev/null 2>&1 && return 0
    sleep 0.1
    i=$((i + 1))
  done
  die "podman system service not up on $PODMAN_SOCKET, see $REPO_ROOT/.act/podman-service.log"
}

# ---------------------------------------------------------------------------
# Derive an act-only overlay of avd.yml instead of editing the real workflow.
# Two changes, both no-ops on this image:
#   1. neutralise `endersonmenezes/free-disk-space@v4`, because this image is
#      already slim and that action runs
#        apt-get purge -y azure-cli google-cloud-cli temurin-* *llvm* ...
#      whose globs match no package in an Ubuntu base -> exit 100 -> job fails.
#   2. neutralise the "Kernel Fixes" step: its `ldd --version | head -n1`
#      detection races SIGPIPE (exit 141) under the container's slower I/O,
#      and with glibc 2.35 (< 2.38) here the step skips everything anyway -
#      its content (resolve_btfids / parse-options fixes) never applies to the
#      AVD 6.12 target, and avd.yml consumes none of its outputs. The action
#      file is upstream's and is churned often, so it is deliberately NOT
#      touched: this stays an overlay-only concern.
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

  # Neutralise the Kernel Fixes step (see the block comment above): insert an
  # `if: false` right after the step name. Upstream's own env docs live on the
  # action side; here the step is provably a no-op for the AVD build.
  sed -i '/- name: Kernel Fixes$/a\      if: false' "$WORKFLOW"

  # Contract check: we expect exactly 2 neutralised free-disk-space steps, the
  # Kernel Fixes step neutralised, and no leftover `if: true`. Fail loudly if
  # avd.yml drifted so the overlay is not trusted.
  local n_fds n_true n_kf
  n_fds=$(grep -c 'endersonmenezes/free-disk-space' "$WORKFLOW" || true)
  n_true=$(grep -c 'if: true' "$WORKFLOW" || true)
  n_kf=$(grep -A1 -- '- name: Kernel Fixes' "$WORKFLOW" | grep -c 'if: false' || true)
  [[ "$n_true" == "0" ]] || die "overlay still has $n_true 'if: true' (expected 0)"
  [[ "$n_fds" == "2" ]]  || [[ "$n_fds" == "0" ]] \
    || die "overlay: found $n_fds free-disk-space steps, expected 2 (build + release) or 0"
  [[ "$n_kf" == "1" ]] \
    || die "overlay: Kernel Fixes step not neutralised (found $n_kf 'if: false' under it)"
  echo "   overlay: $WORKFLOW (free-disk-space neutralised: ${n_fds}, kernel-fixes skipped: ${n_kf})"
}

cmd_image() {
  echo ">> building $IMAGE with $ENGINE"
  DOCKER_BUILDKIT=1 "$ENGINE" build \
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
    --input "root_flavor=${ROOT_FLAVOR:-KernelSU-Next}"
  )

  # act does not forward host proxy vars into job containers; pass them through.
  local -a proxy_envs=()
  local p np="${no_proxy:-${NO_PROXY:-}}"
  for p in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY; do
    if [[ -n "${!p:-}" ]]; then
      proxy_envs+=( --env "$p=${!p}" )
    fi
  done
  proxy_envs+=( --env "no_proxy=${np:+$np,}localhost,127.0.0.1" )
  if [[ -z "${http_proxy:-}${https_proxy:-}${HTTP_PROXY:-}${HTTPS_PROXY:-}" ]]; then
    echo "warning: no proxy env vars on host; job containers will run without proxy" >&2
    [[ -n "${STRICT_PROXY:-}" ]] && die "no proxy env vars on host (STRICT_PROXY=1)"
  fi
  args+=( "${proxy_envs[@]}" )

  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    args+=( -s "GITHUB_TOKEN=${GITHUB_TOKEN}" )
  fi

  ensure_api_socket
  act "${args[@]}" "$@"
}

cmd_build() {
  echo ">> act: both AVD builds, release_type=Actions (no release side effects)"
  act_run Actions "$@"
  echo ">> artifacts under: $ACT_ARTIFACTS"
}

cmd_release() {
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
  *) sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
