#!/usr/bin/env bash
# Set up the build environment; ports the GH setup-build-environment action:
# git identity, repo launcher on PATH, kernel_patches cloned at the pinned
# commit (feeds the tracked build-helper pin check). AnyKernel3 is skipped:
# the AVD build does not package through it.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

configure_network

git config --global user.name "gitlab-ci[bot]"
git config --global user.email "gitlab-ci[bot]@users.noreply.gitlab.com"

mkdir -p "$WORKSPACE/kernel" "$WORKSPACE/git-repo"
retry curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$WORKSPACE/git-repo/repo"
chmod +x "$WORKSPACE/git-repo/repo"
export PATH="$WORKSPACE/git-repo:$PATH"

if [ -d "$WORKSPACE/kernel_patches" ]; then rm -rf "$WORKSPACE/kernel_patches"; fi
retry git clone https://github.com/WildKernels/kernel_patches.git "$WORKSPACE/kernel_patches"
if [ -n "${KERNEL_PATCHES_COMMIT:-}" ]; then
  # Same retry as the clone above: fetching a specific SHA is the call most
  # likely to need a second round trip, since upstreams that don't have the
  # SHA at a branch tip reject the first shallow fetch.
  retry git -C "$WORKSPACE/kernel_patches" fetch --depth=1 origin "$KERNEL_PATCHES_COMMIT"
  git -C "$WORKSPACE/kernel_patches" checkout "$KERNEL_PATCHES_COMMIT"
  [ "$(git -C "$WORKSPACE/kernel_patches" rev-parse HEAD)" = "$KERNEL_PATCHES_COMMIT" ] \
    || { echo "kernel_patches pin mismatch" >&2; exit 1; }
fi
echo "kernel_patches @ $(git -C "$WORKSPACE/kernel_patches" rev-parse --short HEAD)"
