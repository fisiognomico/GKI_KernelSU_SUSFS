#!/usr/bin/env bash
# Networking options (IPSet, BBR, TTL/HL, CIFS, Wireguard); replaces the old
# configure-kernel heredoc. The upstream networking action appends the tracked
# fragments via append_fragment.py and drops now-built-in modules from the GKI
# module list. BBRv3 stays disabled: its patches live on feat/bbrv3, so
# running them here only logs warnings on every leg (same as upstream).
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

append_fragment "$WORKSPACE/.github/actions/networking-config/networking-config.fragment" \
  networking-config

append_fragment "$WORKSPACE/.github/actions/cifs/enable-cifs-configs.fragment" \
  enable-cifs-configs

# The configs above are =y, so the modules are not produced, but Kleaf
# verifies every module in its GKI list exists and fails otherwise:
#   ERROR: Unable to find fs/netfs/netfs.ko in any of the following directories:
# 6.12's list lives in modules.bzl (6.18 moved it to bazel/modules_private.bzl,
# which is why upstream gates this on both).
if [ "${ANDROID_VERSION}-${KERNEL_VERSION}" = "android16-6.12" ] || \
   [ "${ANDROID_VERSION}-${KERNEL_VERSION}" = "android17-6.18" ]; then
  cd "$WORKSPACE/kernel/common"
  python3 "$WORKSPACE/.github/scripts/cifs_modules_fix.py" "$PWD" fs/netfs/netfs.ko
fi
