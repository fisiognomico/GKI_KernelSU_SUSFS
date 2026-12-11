#!/usr/bin/env bash
# Build the AVD kernels (virtual_device_aarch64_dist + virtual_device_x86_64_dist)
# with Kleaf/bazel; mirrors the GH workflow's Build AVD Kernel step.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

# The fragment lives at kernel/common/wild_defconfig.fragment (initialized by
# init-config-fragment.sh, filled by root-setup / setup-susfs / networking, and
# committed into the tree by clean-kernel-flags.sh) — no copy into
# arch/arm64/configs/ needed anymore.
if [ ! -f "$WORKSPACE/kernel/common/wild_defconfig.fragment" ]; then
  echo "ERROR: $WORKSPACE/kernel/common/wild_defconfig.fragment missing" \
       "(init-config-fragment.sh must run first)" >&2
  exit 1
fi

# Fixed build timestamp from set-build-timestamp.sh
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
  export SOURCE_DATE_EPOCH
fi
if [ -n "${KBUILD_BUILD_TIMESTAMP:-}" ]; then
  export KBUILD_BUILD_TIMESTAMP
fi

cd "$WORKSPACE/kernel"

BAZEL_ARGS=(build --config=fast --lto=thin)
if [ -n "${BAZEL_JOBS:-}" ]; then
  BAZEL_ARGS=(--jobs="$BAZEL_JOBS" "${BAZEL_ARGS[@]}")
fi
if [ -n "${BAZEL_DISK_CACHE:-}" ]; then
  BAZEL_ARGS+=(--disk_cache="$BAZEL_DISK_CACHE")
fi

tools/bazel "${BAZEL_ARGS[@]}" \
  --defconfig_fragment=//common:wild_defconfig.fragment \
  //common-modules/virtual-device:virtual_device_aarch64_dist

# x86_64 target: same fragment as the GH workflow, isolated dist dir
tools/bazel "${BAZEL_ARGS[@]}" \
  --defconfig_fragment=//common:wild_defconfig.fragment \
  --dist_dir=dist-x86_64 \
  //common-modules/virtual-device:virtual_device_x86_64_dist
