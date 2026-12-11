#!/usr/bin/env bash
# Pin the build timestamp to the 5th day of the patch level at 04:20 UTC;
# ports the GH set-build-timestamp-from-kernel-commit action. Written to
# build.env so the clean-kernel-flags commit and the bazel build inherit the
# same fixed timestamp (the old GitLab port had no timestamp pinning at all).
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

OS_PATCH_LEVEL_INPUT="${OS_PATCH_LEVEL:-}"
if [[ "$OS_PATCH_LEVEL_INPUT" == lts* ]]; then
  if [[ "$OS_PATCH_LEVEL_INPUT" =~ ^lts-([0-9]{2})$ ]]; then
    OS_PATCH_LEVEL_YM="$(date -u +%Y)-${BASH_REMATCH[1]}"
  else
    OS_PATCH_LEVEL_YM="$(date -u +%Y-%m)"
  fi
else
  OS_PATCH_LEVEL_YM="$OS_PATCH_LEVEL_INPUT"
fi

FIXED_BUILD_DATE="${OS_PATCH_LEVEL_YM}-05 04:20:00 UTC"
SOURCE_DATE_EPOCH=$(date -u -d "$FIXED_BUILD_DATE" +%s)
KBUILD_TS=$(date -u -d "@${SOURCE_DATE_EPOCH}" '+%a %b %d %H:%M:%S UTC %Y')
GIT_DATE=$(date -u -d "@${SOURCE_DATE_EPOCH}" '+%Y-%m-%dT%H:%M:%SZ')

set_env SOURCE_DATE_EPOCH "$SOURCE_DATE_EPOCH"
set_env KBUILD_BUILD_TIMESTAMP "$KBUILD_TS"
set_env GIT_COMMITTER_DATE "$GIT_DATE"
set_env GIT_AUTHOR_DATE "$GIT_DATE"
echo "Build timestamp set to: $(date -u -d "@${SOURCE_DATE_EPOCH}" '+%Y-%m-%d %H:%M:%S UTC') (epoch: $SOURCE_DATE_EPOCH)"
