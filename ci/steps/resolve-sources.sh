#!/usr/bin/env bash
# Resolve the root implementation and SUSFS commits into build.env; ports the
# GH avd.yml resolve-sources job. No stale pins: tips are resolved at
# ls-remote time, exactly like the workflow (the old Wild_KSU canary and the
# SUSFS_COMMIT_MAP branch scan are gone — a fixed AVD target only ever needs
# the one gki branch, and `next` resolves it in the susfs step itself).
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

configure_network

# Map the human-facing flavor to the root-setup flavor + repo/ref. The default
# matches avd.yml's workflow_dispatch input.
case "${ROOT_FLAVOR:-KernelSU-Next}" in
  KernelSU-Next) FLAVOR=next;     ROOT_REPO=https://github.com/pershoot/KernelSU-Next.git; ROOT_REF=refs/heads/dev-susfs ;;
  KernelSU)      FLAVOR=kernelsu; ROOT_REPO=https://github.com/tiann/KernelSU.git;         ROOT_REF=refs/heads/main ;;
  BakaSU)        FLAVOR=bakasu;   ROOT_REPO=https://github.com/Baka-SU/BakaSU.git;         ROOT_REF=refs/heads/main ;;
  None)          FLAVOR=none;     ROOT_REPO="";                                            ROOT_REF="" ;;
  *) echo "ERROR: unknown ROOT_FLAVOR '${ROOT_FLAVOR:-}' (use KernelSU-Next, KernelSU, BakaSU or None)" >&2; exit 1 ;;
esac

ROOT_COMMIT=""
if [ -n "$ROOT_REPO" ]; then
  ROOT_COMMIT=$(git ls-remote "$ROOT_REPO" "$ROOT_REF" | awk '{print $1; exit}')
  [ -n "$ROOT_COMMIT" ] || { echo "ERROR: could not resolve $ROOT_REF on $ROOT_REPO" >&2; exit 1; }
fi

# SUSFS: for `next` the susfs step resolves the gki branch tip itself; other
# root flavors need the commit passed in. Branch derived from the parsed
# target (avd.yml hardcodes gki-android16-6.12 for its fixed target).
SUSFS_COMMIT=""
if [ "$FLAVOR" != "none" ] && [ "$FLAVOR" != "next" ]; then
  SUSFS_COMMIT=$(git ls-remote https://gitlab.com/simonpunk/susfs4ksu.git \
    "refs/heads/gki-${ANDROID_VERSION}-${KERNEL_VERSION}" | awk '{print $1; exit}')
  [ -n "$SUSFS_COMMIT" ] || { echo "ERROR: could not resolve gki-${ANDROID_VERSION}-${KERNEL_VERSION} tip" >&2; exit 1; }
fi

# Tracked build helper (feeds setup-build-env.sh's pin check)
KERNEL_PATCHES_COMMIT=$(git ls-remote https://github.com/WildKernels/kernel_patches.git refs/heads/main | awk '{print $1; exit}')

set_env ROOT_FLAVOR "$FLAVOR"
set_env ROOT_COMMIT "$ROOT_COMMIT"
set_env SUSFS_COMMIT "$SUSFS_COMMIT"
set_env KERNEL_PATCHES_COMMIT "$KERNEL_PATCHES_COMMIT"
echo "Resolved: flavor=$FLAVOR root=${ROOT_COMMIT:0:12} susfs=${SUSFS_COMMIT:0:12} patches=${KERNEL_PATCHES_COMMIT:0:12}"
