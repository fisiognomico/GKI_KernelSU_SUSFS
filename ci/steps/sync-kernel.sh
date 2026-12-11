#!/usr/bin/env bash
# repo init + sync of the GKI kernel source; ports the hardened download-kernel
# action (retry with graduated backoff, 20m sync timeout, stall abort, tag
# fallback for retired monthly heads) and keeps the sublevel re-read from the
# synced Makefile.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

FORMATTED_BRANCH="${ANDROID_VERSION}-${KERNEL_VERSION}-${OS_PATCH_LEVEL}"  # kernel/common branch
MANIFEST_BRANCH="common-${FORMATTED_BRANCH}"                               # kernel/manifest branch

configure_network

# repo launcher is installed by setup-build-env.sh; re-add defensively so this
# step stays runnable standalone (WORKSPACE=... ./sync-kernel.sh)
command -v repo >/dev/null 2>&1 || export PATH="$WORKSPACE/git-repo:$PATH"

# Applied via git's env-config mechanism (GIT_CONFIG_KEY/VALUE pairs,
# inherited by every git repo sync spawns — repo has no -c passthrough of its
# own). The lowSpeed pair only fires on transfer stalls (no server progress),
# never on a legitimately slow-but-moving fetch of a big repo.
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=http.lowSpeedLimit
export GIT_CONFIG_VALUE_0=1024
export GIT_CONFIG_KEY_1=http.lowSpeedTime
export GIT_CONFIG_VALUE_1=60

REPO_SYNC_JOBS="${REPO_SYNC_JOBS:-16}"
REPO_CHECKOUT_JOBS="${REPO_CHECKOUT_JOBS:-$(nproc)}"
TAG_FALLBACK=""

init_repo() {
  # </dev/null: repo init waits for user interaction when the manifest URL is
  # unreachable; failing fast here lets the retry loop below handle it.
  repo init -u https://android.googlesource.com/kernel/manifest -b "$MANIFEST_BRANCH" --depth=1 </dev/null

  REMOTE_BRANCH=$(git ls-remote https://android.googlesource.com/kernel/common "$FORMATTED_BRANCH") || return 1
  local deprecated=false
  if grep -q deprecated <<< "$REMOTE_BRANCH"; then
    sed -i "s|\"$FORMATTED_BRANCH\"|\"deprecated/$FORMATTED_BRANCH\"|g" .repo/manifests/default.xml
    echo "Note: branch $FORMATTED_BRANCH is deprecated upstream"
    deprecated=true
  fi

  # Google retires old monthly heads entirely (neither live nor deprecated/);
  # the manifest still pins common to the dead branch. Fall back to the latest
  # immutable release tag so the build keeps working. Tags are never deleted.
  if [ "$deprecated" = "false" ] && [ -z "$REMOTE_BRANCH" ]; then
    local latest_tag
    latest_tag=$(git ls-remote https://android.googlesource.com/kernel/common "refs/tags/${FORMATTED_BRANCH}_r*" 2>/dev/null \
      | awk '{print $2}' | grep -v '\^{}$' | sed 's|refs/tags/||' \
      | awk -F'_r' '{print $NF+0, $0}' | sort -n | tail -n 1 | cut -d' ' -f2- || true)
    if [ -n "$latest_tag" ]; then
      echo "Note: branch $FORMATTED_BRANCH head missing upstream; using tag $latest_tag."
      # repo resolves revision as a branch name unless given a full ref path,
      # so pin the tag explicitly as refs/tags/... .
      sed -i "/path=\"common\"/ s|revision=\"${FORMATTED_BRANCH}\"|revision=\"refs/tags/${latest_tag}\"|" \
        .repo/manifests/default.xml
      TAG_FALLBACK="$latest_tag"
    else
      echo "WARNING: no head or tag found for $FORMATTED_BRANCH; sync will likely fail." >&2
    fi
  fi
}

clean_kernel_dir() {
  echo "Disk before cleanup:"
  df -h "$PWD" | tail -n +2 || true
  # Remove repo metadata AND any half-checked-out project dirs from the
  # previous attempt. Deleting only .repo leaves stale checkouts behind and
  # every later sync fails with "Checking out local projects failed".
  find "$WORKSPACE/kernel" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  echo "Disk after cleanup:"
  df -h "$PWD" | tail -n +2 || true
}

# Retry policy: googlesource periodically serves deprecated branches at ZERO
# progress — the fetch hangs with no bytes and only dies when the timeout
# wrapper kills it 20 minutes later. Two fixes:
#   1. git's own lowSpeed abort (exported above): die after 60s below 1KB/s.
#   2. With cheap attempts, afford 5 rounds — a stalled fetch often triggers
#      upstream rehydration of the cold branch, so a later attempt can catch
#      the warmed cache. Backoff graduates 15s/30s/60s/120s/240s.
MAX_RETRIES=5
RETRY_DELAYS=(15 30 60 120 240)

attempt=1
sync_ok=""
while [ "$attempt" -le "$MAX_RETRIES" ]; do
  echo "Attempt $attempt/$MAX_RETRIES: initialize and sync kernel repository ($MANIFEST_BRANCH," \
       "sync timeout 20m, stall abort: <1KB/s for 60s)..."
  df -h "$WORKSPACE/kernel" 2>/dev/null | tail -n +2 || true
  if init_repo; then
    # Tag revisions are not fetched when --no-tags is set; drop the flag when
    # the manifest was pinned to a fallback tag.
    SYNC_TAG_FLAGS=(--no-tags)
    if [ -n "$TAG_FALLBACK" ]; then SYNC_TAG_FLAGS=(); fi
    SYNC_START=$(date +%s)
    if timeout 20m repo sync -c --current-branch --no-clone-bundle "${SYNC_TAG_FLAGS[@]}" \
         --jobs-checkout="$REPO_CHECKOUT_JOBS" -j"$REPO_SYNC_JOBS"; then
      echo "Kernel repository initialization and sync succeeded on attempt $attempt" \
           "in $(( $(date +%s) - SYNC_START ))s."
      sync_ok=1
      break
    else
      rc=$?
      if [ "$rc" -eq 124 ]; then
        echo "repo sync timed out after 20m (no stall-abort fired: transfer was progressing, just slow)."
      else
        echo "repo sync failed with exit code $rc."
      fi
    fi
  else
    rc=$?
    echo "repo init or branch preflight failed with exit code $rc."
  fi

  if [ "$attempt" -lt "$MAX_RETRIES" ]; then
    DELAY="${RETRY_DELAYS[$((attempt-1))]}"
    echo "Cleaning workspace and retrying after ${DELAY}s..."
    clean_kernel_dir || true
    sleep "$DELAY"
  fi
  attempt=$((attempt+1))
done
if [ -z "$sync_ok" ]; then
  echo "All $MAX_RETRIES attempts failed." >&2
  exit "${rc:-1}"
fi

# Real sublevel from the synced tree; FILE_NAME depends on it
COMMON="$WORKSPACE/kernel/common"
SUBLEVEL="$SUB_LEVEL"
if [ -f "$COMMON/Makefile" ]; then
  EXTRACTED=$(grep '^SUBLEVEL = ' "$COMMON/Makefile" | awk '{print $3}' || true)
  if [ -n "$EXTRACTED" ]; then
    SUBLEVEL="$EXTRACTED"
  fi
fi
set_env SUB_LEVEL "$SUBLEVEL"
set_env FILE_NAME "$KERNEL_VERSION.$SUBLEVEL-$ANDROID_VERSION-$OS_PATCH_LEVEL"
echo "SUBLEVEL=$SUBLEVEL"
echo "FILE_NAME=$FILE_NAME"
