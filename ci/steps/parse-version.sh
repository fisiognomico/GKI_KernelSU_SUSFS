#!/usr/bin/env bash
# Parse $AVD_VERSION ("6.1.157-android14-2025-12") into components; seed build.env.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

: "${AVD_VERSION:?AVD_VERSION must be set}"
IFS='-' read -r KERNEL_PART ANDROID_PART REST <<< "$AVD_VERSION"
KERNEL_VERSION="${KERNEL_PART%.*}"
SUB_LEVEL="${KERNEL_PART##*.}"
ANDROID_VERSION="$ANDROID_PART"
OS_PATCH_LEVEL="$REST"

set_env KERNEL_VERSION "$KERNEL_VERSION"
set_env SUB_LEVEL "$SUB_LEVEL"
set_env ANDROID_VERSION "$ANDROID_VERSION"
set_env OS_PATCH_LEVEL "$OS_PATCH_LEVEL"
set_env FILE_NAME "$AVD_VERSION"  # corrected to the real sublevel after sync

echo "Parsed: KERNEL=$KERNEL_VERSION SUB=$SUB_LEVEL ANDROID=$ANDROID_VERSION PATCH=$OS_PATCH_LEVEL"
