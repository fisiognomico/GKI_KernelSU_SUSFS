#!/usr/bin/env bash
# Strip dirty flags, then commit the kernel tree — including the shared config
# fragment, which the build applies via //common:wild_defconfig.fragment.
# Protected-exports removal now lives in remove-protected-exports.sh.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

cd "$WORKSPACE/kernel"
if [ -f "build/build.sh" ]; then
  # Old build system (5.10/5.15/early 6.1) — not hit by the AVD target
  sed -i 's/-dirty//' ./common/scripts/setlocalversion
else
  sed -i "/stable_scmversion_cmd/s/-maybe-dirty//g" ./build/kernel/kleaf/impl/stamp.bzl
  sed -i 's/-dirty//' ./common/scripts/setlocalversion
fi

# Commit so the build tree is not "dirty"
cd common
git config user.name "gitlab-ci[bot]"
git config user.email "gitlab-ci[bot]@users.noreply.gitlab.com"
# Keep git metadata aligned with the fixed build timestamp from
# set-build-timestamp.sh (GIT_COMMITTER_DATE/GIT_AUTHOR_DATE in build.env)
if [ -n "${GIT_COMMITTER_DATE:-}" ]; then
  export GIT_COMMITTER_DATE
fi
if [ -n "${GIT_AUTHOR_DATE:-}" ]; then
  export GIT_AUTHOR_DATE
fi
git add .
git commit -m "Wild: Clean Dirty Flag"
