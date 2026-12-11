#!/usr/bin/env bash
# Copy the SUSFS patch files into the tree and apply the base GKI patch; ports
# the GH susfs-patches action plus the susfs action's selinux_hide post-fix.
# The version-specific fake patches stay disabled for 6.12 (all are -ge
# context-removal blocks, same as the commented-out block upstream), and the
# old susfs-fixups.sh script is gone — its only live case (android14-6.1 fix
# patches) is upstream's now too.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_env

# avd.yml passes enabled: root_flavor != 'none'; with no root the patch steps
# are skipped entirely (the GH action's enabled=false path).
if [ "${ROOT_FLAVOR:-}" = "none" ]; then
  echo "ROOT_FLAVOR=none: skipping SUSFS patches (same as the GH susfs action with enabled=false)"
  exit 0
fi

VERSION="${ANDROID_VERSION}-${KERNEL_VERSION}"   # e.g. android16-6.12
BASE_PATCH="50_add_susfs_in_gki-${VERSION}.patch"

cd "$WORKSPACE/kernel/common"

# Apply base SUSFS patches
cp "$WORKSPACE/susfs4ksu/kernel_patches/fs/"* fs/
cp "$WORKSPACE/susfs4ksu/kernel_patches/include/linux/"* include/linux/
cp "$WORKSPACE/susfs4ksu/kernel_patches/$BASE_PATCH" ./

# Guard the priority-uid-filter credential helpers: upstream added
# susfs_switch_to_ksu_domain()/susfs_restore_creds() outside the #ifdef that
# guards their only callers, so they compile out and die as unused functions
# where the symbol is absent. No-op where the symbol exists.
python3 "$WORKSPACE/.github/scripts/susfs_guard_priority_helpers.py" fs/susfs.c

# Pre-i_user_ns() kernels (5.10/5.15, old 6.1) only; 6.12 has the helper so
# this is a no-op on the AVD target.
if grep -q 'i_user_ns' include/linux/fs.h; then
  echo "i_user_ns() present - fs/susfs.c needs no idmap adaptation"
else
  # Python, not sed: '&' in a sed replacement expands to the whole match and
  # mangles the call site (learned the hard way).
  python3 "$WORKSPACE/.github/scripts/susfs_idmap_compat.py" fs/susfs.c
fi

# Restore patch include context: Google keeps dropping `#include <trace/hooks/*.h>`
# lines from the GKI sources while the SUSFS patch still lists them as hunk #1
# context. Re-inserts the missing lines in the order the patch expects and
# stubs any header that no longer exists. Idempotent, no version gates.
python3 "$WORKSPACE/.github/scripts/susfs_restore_context.py" "$BASE_PATCH" "$PWD"

# 6.12: adapt the patch for the source shape first (ported from PR #342), then
# apply strictly — a reversed/already-applied hunk must fail loudly, never be
# skipped. Deliberately no `|| true` and no --forward (the old GitLab port's
# non-strict apply is gone with the new standard).
python3 "$WORKSPACE/.github/scripts/apply_susfs_compat.py" "$PWD" "$BASE_PATCH"
patch -p1 < "$BASE_PATCH"

# ---- selinux_hide pointer-bool-conversion fix on 6.6+ (all flavors) ----
# Not a SUSFS fix: selinux_hide.c ships in the root flavour's own tree, so
# this is needed whenever a root flavour is built, SUSFS or not. With no root
# there is no such file — gated so that case is explicit (the ROOT_FLAVOR=none
# case already exited above).
if [ -z "${ROOT_FLAVOR:-}" ]; then
  echo "[-] ROOT_FLAVOR not set; no selinux_hide fix needed"
  exit 0
fi
KVER="$KERNEL_VERSION"
if [ "$(printf '%s\n' "6.6" "$KVER" | sort -V | head -n1)" != "6.6" ]; then
  echo "[-] KVER $KVER < 6.6; no selinux_hide fix needed"
  exit 0
fi
echo "[*] KVER $KVER >= 6.6, patching selinux_hide.c (all flavors/branches)"
mapfile -d '' FILES < <(find "$WORKSPACE/kernel" -name selinux_hide.c \
  -not -path '*/.git/*' -print0 2>/dev/null || true)
if [ "${#FILES[@]}" -eq 0 ]; then
  echo "[-] no selinux_hide.c under $WORKSPACE/kernel (root_flavor='$ROOT_FLAVOR'); nothing to patch"
  exit 0
fi
for f in "${FILES[@]}"; do
  # After SUSFS 10_enable (kernelsu only) the declaration becomes a function,
  # and both `if (fn)` and `if (fn != NULL)` trigger -Werror. For the function
  # form, &func != NULL silences both (clang note); for the pointer form
  # (bakasu/next/sukisu-ultra/finasu, no 10_enable) we want ptr != NULL.
  if grep -q "extern void security_dump_masked_av_fn" "$f"; then
    echo "[*] $f is extern-function form (10_enable applied), patching with &"
    sed -i 's/if (security_dump_masked_av_fn)/if (\&security_dump_masked_av_fn)/g' "$f"
    sed -i 's/if (security_dump_masked_av_fn != NULL)/if (\&security_dump_masked_av_fn != NULL)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn)/if (\&context_struct_compute_av_fn)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn != NULL)/if (\&context_struct_compute_av_fn != NULL)/g' "$f"
    echo "[+] Patched $f (function form)"
  elif grep -q "if (security_dump_masked_av_fn" "$f"; then
    echo "[*] $f is pointer form, patching with != NULL"
    sed -i 's/if (security_dump_masked_av_fn)/if (security_dump_masked_av_fn != NULL)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn)/if (context_struct_compute_av_fn != NULL)/g' "$f"
    echo "[+] Patched $f (pointer form)"
  else
    echo "[*] $f already patched"
  fi
  # Next (and tiann without 10_enable fallback) declares the 3 helpers as
  # static on 6.6, but kernel hooks.c/selinuxfs.c reference them as extern
  # after SUSFS. Strip static so the linker can resolve them.
  if grep -q "^static int security_context_to_sid_with_policy" "$f"; then
    echo "[*] Stripping static from $f helpers (Next 6.6)"
    sed -i 's/^static int security_context_to_sid_with_policy/int security_context_to_sid_with_policy/g' "$f"
    sed -i 's/^static int security_sid_to_context_with_policy/int security_sid_to_context_with_policy/g' "$f"
    sed -i 's/^static void security_compute_av_user_with_policy/void security_compute_av_user_with_policy/g' "$f"
    # tiann's definition carries __nocfi on 6.6+, so the plain pattern above
    # misses it and the prototype loses static while the definition keeps it.
    sed -i 's/^static void __nocfi security_compute_av_user_with_policy/void __nocfi security_compute_av_user_with_policy/g' "$f"
    echo "[+] Stripped static from $f"
  fi
done
