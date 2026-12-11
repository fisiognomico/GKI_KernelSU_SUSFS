#!/usr/bin/env bash
# Resolve, clone and enable SUSFS in one step; ports the GH susfs +
# susfs-setup actions (resolve -> clone -> per-flavor fixes -> config). The
# GH action's android17-6.18 special cases (local 6.18 bundle) are not ported:
# the AVD target is fixed at 6.12, matching avd.yml.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

: "${ROOT_FLAVOR:?ROOT_FLAVOR missing (resolve-sources.sh must run first)}"

# avd.yml passes enabled: root_flavor != 'none'; with no root there is no
# SUSFS integration and the patch steps are skipped.
if [ "$ROOT_FLAVOR" = "none" ]; then
  echo "ROOT_FLAVOR=none: skipping SUSFS (same as the GH susfs action with enabled=false)"
  exit 0
fi

SUSFS_REPO="https://gitlab.com/simonpunk/susfs4ksu.git"
SUSFS_BRANCH="gki-${ANDROID_VERSION}-${KERNEL_VERSION}"

configure_network

# Resolve the commit: `next` always uses the latest susfs4ksu gki branch tip
# so SUSFS stays API-matched to the always-latest KernelSU-Next tree; all
# other roots use the pinned verified commit from resolve-sources.sh.
if [ "$ROOT_FLAVOR" = "next" ]; then
  SUSFS_COMMIT=$(git ls-remote "$SUSFS_REPO" "refs/heads/$SUSFS_BRANCH" | cut -f1)
  [ -n "$SUSFS_COMMIT" ] || { echo "ERROR: could not resolve $SUSFS_BRANCH tip" >&2; exit 1; }
  echo "KernelSU-Next: resolving SUSFS at latest on $SUSFS_BRANCH -> $SUSFS_COMMIT"
else
  : "${SUSFS_COMMIT:?SUSFS_COMMIT missing (resolve-sources.sh must run first)}"
  echo "Using pinned SUSFS commit: $SUSFS_COMMIT"
fi

cd "$WORKSPACE"
rm -rf susfs4ksu
echo "Preparing SUSFS for branch: $SUSFS_BRANCH"
retry git clone "$SUSFS_REPO" -b "$SUSFS_BRANCH" susfs4ksu

if [ -n "$SUSFS_COMMIT" ]; then
  echo "Checking out SUSFS commit: $SUSFS_COMMIT"
  retry git -C susfs4ksu checkout "$SUSFS_COMMIT"
fi
cd susfs4ksu
SUSFS_COMMIT=$(git rev-parse HEAD)
set_env SUSFS_COMMIT "$SUSFS_COMMIT"
set_env SUSFS_VERSION "2.0.0"
echo "Using SUSFS commit: $SUSFS_COMMIT"

# Pershoot's KernelSU-Next (dev-susfs fork) SUSFS fixes. Other flavors use the
# simonpunk checkout as-is. Two specific commits, in order (verified clean by
# rehearsal upstream): 6387756 "fs/susfs: Allow core to be built with no
# features" and 161c058 "fs/susfs: Implement SuSFS and Toolkit coexistence".
# Fail-loud: a failed pick must kill the job, never march on with a
# half-merged tree.
if [ "$ROOT_FLAVOR" = "next" ]; then
  git fetch https://gitlab.com/pershoot/susfs4ksu.git \
    6387756d64b3ab9ececefc4523627a9ee05a7519 \
    161c058fed5544a6573d87124f346dadd5c4962d
  git cherry-pick 6387756d64b3ab9ececefc4523627a9ee05a7519
  git cherry-pick 161c058fed5544a6573d87124f346dadd5c4962d
fi

# Enable SUSFS for KernelSU (tiann): tiann/KernelSU main does NOT carry
# SUSFS, so for the kernelsu flavor the enable patch goes onto the KernelSU
# checkout. pershoot dev-susfs (next) and BakaSU already include SUSFS, so
# this is a no-op for those flavors.
if [ "$ROOT_FLAVOR" = "kernelsu" ]; then
  cd "$WORKSPACE/kernel/KernelSU"
  UPSTREAM="$WORKSPACE/susfs4ksu/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch"
  VENDORED="$WORKSPACE/.github/patches/susfs-ksu/10_enable_susfs_for_ksu.patch"
  PATCH="$UPSTREAM"
  [ -f "$UPSTREAM" ] || { echo "Missing 10_enable_susfs_for_ksu.patch at $UPSTREAM" >&2; exit 1; }
  if [ -f "$VENDORED" ] && patch -p1 --dry-run --forward -f < "$VENDORED" >/dev/null 2>&1; then
    PATCH="$VENDORED"
    echo "[*] using the vendored SUSFS enable patch (applies clean to this KernelSU)"
  else
    echo "[*] vendored enable patch does not fit; using the family's own copy"
  fi
  echo "Applying SUSFS enable patch to KernelSU (tiann) checkout (kernel/KernelSU/kernel)"
  patch -p1 --forward < "$PATCH"
  # A silently partial apply is the failure mode worth guarding: the kernel
  # then builds without SUSFS hooks and only fails much later.
  REJ="$(find . -name '*.rej' -print -quit)"
  if [ -n "$REJ" ]; then
    echo "ERROR: $PATCH left rejects ($REJ)" >&2
    exit 1
  fi
fi

# Enable the SUSFS kernel configs in the shared fragment
append_fragment "$WORKSPACE/.github/actions/susfs-config/enable-susfs-kernel-configs.fragment" \
  enable-susfs-kernel-configs
