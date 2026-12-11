#!/usr/bin/env bash
# Clone exactly one supported root implementation at a verified commit; ports
# the GH root-setup action (replaces the old Wild_KSU canary clone). The
# commit comes from resolve-sources.sh — always the resolved tip, no stale
# pins — and is re-verified here after checkout.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

: "${ROOT_FLAVOR:?ROOT_FLAVOR missing (resolve-sources.sh must run first)}"

# avd.yml gates root-setup on flavor != 'none'; the script list here is
# static, so the no-root case exits cleanly instead.
if [ "$ROOT_FLAVOR" = "none" ]; then
  echo "ROOT_FLAVOR=none: no root implementation, nothing to set up"
  exit 0
fi

: "${ROOT_COMMIT:?ROOT_COMMIT missing (resolve-sources.sh must run first)}"
configure_network

flavor="$ROOT_FLAVOR"
expected_commit="$ROOT_COMMIT"

case "$flavor" in
  kernelsu)
    repo="https://github.com/tiann/KernelSU.git"
    directory="KernelSU"
    manager="KernelSU Manager"
    ;;
  next)
    repo="https://github.com/KernelSU-Next/KernelSU-Next.git"
    directory="KernelSU-Next"
    manager="KernelSU Next Manager"
    ;;
  bakasu)
    repo="https://github.com/Baka-SU/BakaSU.git"
    directory="BakaSU"
    manager="BakaSU Manager"
    ;;
  sukisu-ultra)
    repo="https://github.com/SukiSU-Ultra/SukiSU-Ultra.git"
    directory="SukiSU-Ultra"
    manager="SukiSU-Ultra Manager"
    ;;
  kowsu)
    repo="https://github.com/KOWX712/KernelSU.git"
    directory="KowSU"
    manager="KowSU Manager"
    ;;
  finasu)
    repo="https://github.com/LyraVoid/FinaSU.git"
    directory="FinaSU"
    manager="FinaSU Manager"
    ;;
  *)
    echo "Unsupported root flavor: $flavor" >&2
    exit 2
    ;;
esac

if ! [[ "$expected_commit" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Root commit must be a full 40-character SHA." >&2
  exit 2
fi

cd "$WORKSPACE/kernel"

for candidate in KernelSU KernelSU-Next BakaSU FinaSU SukiSU-Ultra KowSU; do
  if [ "$candidate" != "$directory" ] && [ -e "$candidate" ]; then
    echo "Refusing mixed root implementations: found $candidate." >&2
    exit 1
  fi
done

if [ -d common/drivers ]; then
  drivers_dir="common/drivers"
elif [ -d drivers ]; then
  drivers_dir="drivers"
else
  echo "Kernel drivers directory not found." >&2
  exit 1
fi

if [ -e "$drivers_dir/kernelsu" ] || [ -L "$drivers_dir/kernelsu" ]; then
  echo "Refusing to replace an existing kernelsu integration." >&2
  exit 1
fi
if [ -e "$directory" ]; then
  echo "Refusing to reuse an existing root checkout: $directory." >&2
  exit 1
fi

retry git clone --no-checkout "$repo" "$directory"
git -C "$directory" fetch --depth=1 origin "$expected_commit"
git -C "$directory" checkout --detach "$expected_commit"
actual_commit="$(git -C "$directory" rev-parse HEAD)"
if [ "$actual_commit" != "$expected_commit" ]; then
  echo "Root commit mismatch: expected $expected_commit, got $actual_commit." >&2
  exit 1
fi

# ---- deterministic KSU version -----------------------------------------
# kernel/Kbuild derives KSU_VERSION from git: BASE_BRANCH comes from
# `rev-parse --abbrev-ref HEAD`, then it counts merge-base(HEAD,
# origin/<branch>). On our detached checkout `rev-parse` returns the literal
# "HEAD", so the merge-base runs against whatever branch the remote happens
# to default to, and a still-shallow clone silently counts a truncated
# history on top of it. Unshallow, resolve the upstream base explicitly, and
# pin the result.
if [ -f "$directory/.git/shallow" ]; then
  git -C "$directory" fetch --unshallow --tags origin 2>/dev/null || true
fi
if [ -f "$directory/.git/shallow" ]; then
  echo "ERROR: $directory is still a shallow clone -- KSU_VERSION would be wrong." >&2
  exit 1
fi
case "$flavor" in
  next)         upstream_branch="dev" ;;
  kowsu|finasu) upstream_branch="master" ;;
  *)            upstream_branch="main" ;;
esac
base_commit="$(git -C "$directory" merge-base HEAD "refs/remotes/origin/${upstream_branch}" 2>/dev/null || echo "$actual_commit")"
ksu_count="$(git -C "$directory" rev-list --count "$base_commit")"
ksu_tag="$(git -C "$directory" describe --tags --abbrev=0 "$base_commit" 2>/dev/null || echo unknown)"
ksu_version=$((30000 + ksu_count))
echo "[+] KSU version: ${ksu_version} (30000 + ${ksu_count} commits at ${base_commit:0:12}, upstream ${upstream_branch})"
set_env ROOT_BASE_COMMIT "$base_commit"
set_env ROOT_VERSION_CODE "$ksu_version"
# Only override files that carry the git-derived heuristic; other root
# implementations compute their own version and are left alone.
kbuild="$directory/kernel/Kbuild"
if [ -f "$kbuild" ] && grep -q 'BASE_BRANCH' "$kbuild" && ! grep -q '^# CI: deterministic KSU_VERSION' "$kbuild"; then
  {
    echo ''
    echo '# CI: deterministic KSU_VERSION (appended by ci/steps/root-setup.sh).'
    echo '# The git heuristic above reads rev-parse --abbrev-ref HEAD, which is'
    echo '# "HEAD" on a detached checkout, so it counts the wrong ref.'
    echo "KSU_VERSION := $ksu_version"
    echo "KSU_VERSION_TAG := \"$ksu_tag\""
  } >> "$kbuild"
  echo "[+] pinned KSU_VERSION=${ksu_version} / tag ${ksu_tag} in $kbuild"
fi
if [ ! -f "$directory/kernel/Kconfig" ] || [ ! -f "$directory/kernel/Makefile" ]; then
  echo "Selected root checkout does not contain a kernel integration." >&2
  exit 1
fi
root_version="$(git -C "$directory" describe --tags --always --dirty)"
set_env ROOT_VERSION "$root_version"

relative_kernel="$(realpath --relative-to="$drivers_dir" "$PWD/$directory/kernel")"
ln -s "$relative_kernel" "$drivers_dir/kernelsu"
grep -q 'obj-$(CONFIG_KSU) += kernelsu/' "$drivers_dir/Makefile" ||
  printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$drivers_dir/Makefile"
grep -q 'source "drivers/kernelsu/Kconfig"' "$drivers_dir/Kconfig" ||
  sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' "$drivers_dir/Kconfig"

set_env ROOT_IMPLEMENTATION "$flavor"
set_env ROOT_MANAGER "$manager"

# Enable the root configuration in the shared fragment
append_fragment "$WORKSPACE/.github/actions/root-setup/enable-root-configuration.fragment" \
  enable-root-configuration
