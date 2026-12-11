#!/usr/bin/env bash
# Upload AVD artifacts to the Generic Package Registry, then create the release
# via the Releases API. CI_JOB_TOKEN covers both (no PAT needed).
# Deviations from the GitHub release: assets are package files (GitLab releases
# only take links) and Pre-Release is a name suffix (no badge concept).
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

configure_network

PKG="gki-avd"
PKG_URL="$CI_API_V4_URL/projects/$CI_PROJECT_ID/packages/generic/$PKG"

# Next -rN tag from the latest existing tag (shallow tag fetch)
git fetch --depth=1 origin '+refs/tags/*:refs/tags/*' --quiet
LATEST_TAG=$(git for-each-ref 'refs/tags' --sort=-creatordate --format='%(refname:short)' | head -1)
if [ -z "$LATEST_TAG" ]; then
  LATEST_TAG="v0.0.0"
fi
if [[ "$LATEST_TAG" =~ ^(.*)-r([0-9]+)$ ]]; then
  NEW_TAG="${BASH_REMATCH[1]}-r$((BASH_REMATCH[2] + 1))"
else
  NEW_TAG="${LATEST_TAG}-r1"
fi
echo "Tag: $LATEST_TAG -> $NEW_TAG"

for F in Image initramfs.img; do
  curl --fail --silent --show-error \
    --header "JOB-TOKEN: $CI_JOB_TOKEN" \
    --upload-file "$WORKSPACE/avd-artifacts/$F" \
    "$PKG_URL/arm64/$F"
  echo "Uploaded arm64/$F"
done

X64_INITRAMFS=false
if [ -f "$WORKSPACE/avd-artifacts-x64/bzImage" ]; then
  curl --fail --silent --show-error \
    --header "JOB-TOKEN: $CI_JOB_TOKEN" \
    --upload-file "$WORKSPACE/avd-artifacts-x64/bzImage" \
    "$PKG_URL/x64/bzImage"
  echo "Uploaded x64/bzImage"
  if [ -f "$WORKSPACE/avd-artifacts-x64/initramfs.img" ]; then
    curl --fail --silent --show-error \
      --header "JOB-TOKEN: $CI_JOB_TOKEN" \
      --upload-file "$WORKSPACE/avd-artifacts-x64/initramfs.img" \
      "$PKG_URL/x64/initramfs.img"
    echo "Uploaded x64/initramfs.img"
    X64_INITRAMFS=true
  fi
fi

# Kept from the GitHub workflow's release body (updated to the KernelSU-Next
# branding the post-restructure avd.yml ships)
cat > release_body.md <<'EOF'

**IMPORTANT DISCLAIMER**
This software is provided for testing and educational purposes only. Use at your own risk.
The developers are not responsible for any damage, data loss, or issues that may occur.
Please ensure you have proper backups before installation.

Features:
-> KernelSU-Next Manager Support
-> SUSFS ඞ v2.0.0
-> SUSFS Inline Hooks
-> IPSet Support for Advanced Network Filtering
-> BBRv1 TCP Congestion Control

Kernel Flasher:
-> https://github.com/fatalcoder524/KernelFlasher/

Manager:
-> KernelSU-Next: https://github.com/KernelSU-Next/KernelSU-Next

Module:
-> https://github.com/sidex15/ksu_module_susfs

AVD Usage:
-> cvd create -kernel_path=./Image -initramfs_path=./initramfs.img
EOF

RELEASE_NAME="$NEW_TAG-AVD"
if [ "${RELEASE_TYPE:-}" = "Pre-Release" ]; then
  RELEASE_NAME="$RELEASE_NAME (Pre-release)"
fi

jq -n \
  --arg tag "$NEW_TAG" \
  --arg name "$RELEASE_NAME" \
  --arg ref "$CI_COMMIT_SHA" \
  --arg pkg "$PKG_URL" \
  --arg file "${FILE_NAME:-}" \
  --argjson x64init "$X64_INITRAMFS" \
  --rawfile body release_body.md \
  '{tag_name: $tag, name: $name, ref: $ref, description: $body,
    assets: {links: (
      [
        {name: ("arm64 Image (" + $file + ")"), url: ($pkg + "/arm64/Image")},
        {name: ("arm64 initramfs.img (" + $file + ")"), url: ($pkg + "/arm64/initramfs.img")},
        {name: ("x64 bzImage (" + $file + ")"), url: ($pkg + "/x64/bzImage")}
      ]
      + (if $x64init
         then [{name: ("x64 initramfs.img (" + $file + ")"), url: ($pkg + "/x64/initramfs.img")}]
         else [] end)
    )}}' > release.json

curl --fail --silent --show-error \
  --request POST \
  --header "JOB-TOKEN: $CI_JOB_TOKEN" \
  --header "Content-Type: application/json" \
  --data @release.json \
  "$CI_API_V4_URL/projects/$CI_PROJECT_ID/releases" > /dev/null

echo "Release $NEW_TAG created"
