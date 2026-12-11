#!/usr/bin/env bash
# Apply kernel branding; ports the GH apply-kernel-branding action with the
# parameters avd.yml passes (brand_name=Wild, keep_kmi=false — the legacy
# hardcoded replace path). The old GitLab port had no branding step at all.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

VERSION="${ANDROID_VERSION}-${KERNEL_VERSION}"   # android16-6.12
BRAND="Wild"

if [ -z "$BRAND" ]; then
  echo "brand_name is empty, keeping stock kernel version string"
  exit 0
fi

cd "$WORKSPACE/kernel/common"
ANDROID_PART=$(echo "$VERSION" | cut -d- -f1)
KERNEL_PART=$(echo "$VERSION" | cut -d- -f2)

if [[ "$VERSION" == "android15-6.6" || "$VERSION" == "android16-6.12" || "$VERSION" == "android17-6.18" ]]; then
  KERNEL_STRING="$KERNEL_PART.${SUB_LEVEL:-0}-$ANDROID_PART"
  sed -i '$d' scripts/setlocalversion && echo "echo \"$KERNEL_STRING-$BRAND\"" >> scripts/setlocalversion
else
  sed -i '$d' scripts/setlocalversion && echo "echo \"-$ANDROID_PART-$BRAND\"" >> scripts/setlocalversion
fi
chmod +x scripts/setlocalversion
tail -n 1 scripts/setlocalversion
