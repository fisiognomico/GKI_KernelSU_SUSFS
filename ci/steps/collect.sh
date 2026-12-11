#!/usr/bin/env bash
# Copy the built kernels into avd-artifacts/ (arm64: Image + initramfs.img) and
# avd-artifacts-x64/ (x86_64: bzImage + initramfs.img); mirrors the GH workflow.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

# arm64 target
mkdir -p "$WORKSPACE/avd-artifacts"

IMAGE_PATH=$(find "$WORKSPACE/kernel" -name "Image" -type f \
  | grep -E "(virtual-device|kernel_aarch64)" | head -1 || true)
if [ -n "$IMAGE_PATH" ]; then
  cp "$IMAGE_PATH" "$WORKSPACE/avd-artifacts/Image"
  echo "Found Image at: $IMAGE_PATH"
else
  echo "Error: Image file not found"
  find "$WORKSPACE/kernel" -name "Image" -type f 2>/dev/null || true
  exit 1
fi

# grep aarch64: with the x86_64 build added, avoid picking up its initramfs
INITRAMFS_PATH=$(find "$WORKSPACE/kernel" -name "initramfs.img" -type f | grep aarch64 | head -1 || true)
if [ -n "$INITRAMFS_PATH" ]; then
  cp "$INITRAMFS_PATH" "$WORKSPACE/avd-artifacts/initramfs.img"
  echo "Found initramfs.img at: $INITRAMFS_PATH"
else
  echo "Error: initramfs.img not found"
  find "$WORKSPACE/kernel" -name "initramfs.img" -type f 2>/dev/null || true
  exit 1
fi

ls -la "$WORKSPACE/avd-artifacts/"

# x86_64 target
BZIMAGE_PATH=$(find "$WORKSPACE/kernel" -name "bzImage" -type f | grep x86_64 | head -1 || true)
if [ -n "$BZIMAGE_PATH" ]; then
  mkdir -p "$WORKSPACE/avd-artifacts-x64"
  cp "$BZIMAGE_PATH" "$WORKSPACE/avd-artifacts-x64/bzImage"
  echo "Found bzImage at: $BZIMAGE_PATH"
else
  echo "Error: bzImage file not found"
  find "$WORKSPACE/kernel" -name "bzImage" -type f 2>/dev/null || true
  exit 1
fi

# x86_64 initramfs is best-effort (same as the GH workflow)
INITRAMFS_X64=$(find "$WORKSPACE/kernel" -name "initramfs.img" -type f | grep x86_64 | head -1 || true)
if [ -n "$INITRAMFS_X64" ]; then
  cp "$INITRAMFS_X64" "$WORKSPACE/avd-artifacts-x64/initramfs.img"
  echo "Found x86_64 initramfs.img at: $INITRAMFS_X64"
fi

if [ -d "$WORKSPACE/avd-artifacts-x64" ]; then
  ls -la "$WORKSPACE/avd-artifacts-x64/"
fi
