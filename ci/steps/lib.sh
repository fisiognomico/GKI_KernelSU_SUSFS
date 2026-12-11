# Shared helpers for ci/steps/*.sh — sourced, never executed.
# WORKSPACE: build root; defaults to the GitLab checkout, override for local runs.

WORKSPACE="${WORKSPACE:-${CI_PROJECT_DIR:-$PWD}}"
BUILD_ENV="$WORKSPACE/build.env"

load_env() {
  if [ -f "$BUILD_ENV" ]; then
    # shellcheck disable=SC1090
    . "$BUILD_ENV"
  fi
}

# set_env KEY VALUE — create or update KEY=VALUE in build.env (dotenv-safe).
# Values containing spaces are double-quoted: both the dotenv report parser and
# load_env's sourcing understand quotes (e.g. KBUILD_BUILD_TIMESTAMP).
set_env() {
  local key="$1" value="$2"
  case "$value" in
    *" "*) value="\"$value\"" ;;
  esac
  touch "$BUILD_ENV"
  if grep -q "^${key}=" "$BUILD_ENV"; then
    sed -i "s|^${key}=.*|${key}=${value}|" "$BUILD_ENV"
  else
    printf '%s=%s\n' "$key" "$value" >> "$BUILD_ENV"
  fi
}

# retry CMD... — transient network errors: up to 5 attempts, 5s backoff.
# Ports the retry() helper the post-restructure GH actions define inline.
retry() {
  local n=0
  until [ "$n" -ge 5 ]; do
    "$@" && return 0
    n=$((n+1))
    echo "retry $n/5 failed for: $*" >&2
    sleep 5
  done
  return 1
}

# append_fragment SOURCE LABEL — append a tracked fragment to the shared
# kernel/common/wild_defconfig.fragment via the repo's append_fragment.py.
# Runs from kernel/common so the script's Kconfig scan sees the synced tree
# plus the symlinked root checkout, exactly like the GH actions do.
append_fragment() {
  local source="$1" label="$2"
  local dest_dir="$WORKSPACE/kernel/common"
  mkdir -p "$dest_dir"
  (cd "$dest_dir" && python3 "$WORKSPACE/.github/scripts/append_fragment.py" \
    "$source" --dest wild_defconfig.fragment --label "$label")
}

# configure_network — proxy/network hygiene for the job container. Ports the
# fixes from the act setup (docker/act/Dockerfile + scripts/act-release.sh):
#   - REPO_URL pinned to the Google source (repo launcher never has to guess)
#   - git low-speed abort so a stalled fetch fails instead of hanging the job
#     (the gki-act image sets this at --system level; re-applied --global here
#     for any other image)
#   - no_proxy always covers localhost,127.0.0.1; warns when no proxy vars are
#     present (the docker executor does not forward host proxy vars — set them
#     in the runner's config.toml [runners.environment]; STRICT_PROXY=1 fails)
# Network-touching steps call this after load_env; the calls are idempotent.
configure_network() {
  export REPO_URL="${REPO_URL:-https://android.googlesource.com/tools/repo}"

  git config --global http.lowSpeedLimit 1000 2>/dev/null || true
  git config --global http.lowSpeedTime 60 2>/dev/null || true

  local np="${no_proxy:-${NO_PROXY:-}}"
  if [[ -z "${http_proxy:-}${https_proxy:-}${HTTP_PROXY:-}${HTTPS_PROXY:-}" ]]; then
    echo "warning: no proxy env vars in the job; set http_proxy/https_proxy in" \
         "the runner's config.toml [runners.environment] if one is required" >&2
    if [ -n "${STRICT_PROXY:-}" ]; then
      echo "error: no proxy env vars in the job (STRICT_PROXY=1)" >&2
      exit 1
    fi
  fi
  export no_proxy="${np:+$np,}localhost,127.0.0.1"
  export NO_PROXY="${np:+$np,}localhost,127.0.0.1"
}
