#!/usr/bin/env bash
# Create the empty shared config fragment at kernel/common/wild_defconfig.fragment;
# ports the GH initialize-config-fragment action. root-setup / setup-susfs /
# networking append to it, and clean-kernel-flags.sh commits it into the tree,
# so the build consumes it as //common:wild_defconfig.fragment.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

mkdir -p "$WORKSPACE/kernel/common"
: > "$WORKSPACE/kernel/common/wild_defconfig.fragment"
echo "Initialized $WORKSPACE/kernel/common/wild_defconfig.fragment"
