#!/usr/bin/env bash
set -euo pipefail

KERNEL_DIR="${1:?Usage: apply_susfs.sh <kernel_dir> <base_defconfig> <susfs_dir>}"
BASE_DEFCONFIG="${2:?}"
SUSFS_DIR="${3:?}"
LOCALVERSION_STR="${LOCALVERSION_STR:--4k-g01ee97578159}"
BAKASU_REF="${BAKASU_REF:-main}"
ENABLE_KPM="${ENABLE_KPM:-false}"

cd "$KERNEL_DIR"

echo "=== [1/5] Integrating BakaSU (${BAKASU_REF}) ==="
curl -fLSs "https://raw.githubusercontent.com/Baka-SU/BakaSU/main/kernel/setup.sh" | bash -s -- "$BAKASU_REF"

echo "=== [2/5] Copying SuSFS kernel sources ==="
cp -v "$SUSFS_DIR"/kernel_patches/fs/* ./fs/
cp -v "$SUSFS_DIR"/kernel_patches/include/linux/* ./include/linux/

echo "=== [3/5] Applying SuSFS kernel patch (gki-android15-6.6) ==="
PATCH_FILE="$SUSFS_DIR/kernel_patches/50_add_susfs_in_gki-android15-6.6.patch"
cp "$PATCH_FILE" ./50_add_susfs.patch

set +e
patch -p1 --forward --fuzz=3 < ./50_add_susfs.patch
PATCH_RC=$?
set -e

REJ_FILES=$(find . -name "*.rej" -not -path "./.git/*")
if [ -n "$REJ_FILES" ]; then
  echo "!!! Found rejected hunks while applying SuSFS patch (rc=$PATCH_RC) !!!"
  for r in $REJ_FILES; do
    echo "==================== $r ===================="
    cat "$r"
  done
  echo "Aborting so rejected hunks can be fixed cleanly."
  exit 1
fi
rm -f ./50_add_susfs.patch

echo "=== [4/5] Applying optimal Kconfig (4K + locked vermagic + BakaSU + SuSFS) ==="
mkdir -p out
cp "$BASE_DEFCONFIG" out/.config

# Lock vermagic to match existing /vendor_dlkm/lib/modules/*.ko
scripts/config --file out/.config --disable LOCALVERSION_AUTO
scripts/config --file out/.config --set-str LOCALVERSION "$LOCALVERSION_STR"

# Avoid spurious compiler warning failures across Clang revisions
scripts/config --file out/.config --disable WERROR

# Ensure core dependencies
scripts/config --file out/.config --enable ARM64_4K_PAGES
scripts/config --file out/.config --enable KPROBES
scripts/config --file out/.config --enable KRETPROBES
scripts/config --file out/.config --enable OVERLAY_FS
scripts/config --file out/.config --enable TMPFS_XATTR
scripts/config --file out/.config --enable TMPFS_POSIX_ACL

# BakaSU built-in + SUSFS Inline Hook (minimal attack surface, no debug/toolkit)
scripts/config --file out/.config --enable KSU
scripts/config --file out/.config --disable KSU_DEBUG
scripts/config --file out/.config --disable KSU_TOOLKIT_SUPPORT
scripts/config --file out/.config --enable KSU_MULTI_MANAGER_SUPPORT
scripts/config --file out/.config --disable KSU_TRACEPOINT_HOOK
scripts/config --file out/.config --disable KSU_MANUAL_HOOK
scripts/config --file out/.config --enable KSU_SUSFS

# Full SuSFS stealth suite (including sus_path, sus_mount, sus_map, sus_kstat, kallsyms hiding)
scripts/config --file out/.config --enable KSU_SUSFS_SUS_PATH
scripts/config --file out/.config --enable KSU_SUSFS_SUS_MOUNT
scripts/config --file out/.config --enable KSU_SUSFS_SUS_KSTAT
scripts/config --file out/.config --enable KSU_SUSFS_SPOOF_UNAME
scripts/config --file out/.config --enable KSU_SUSFS_ENABLE_LOG
scripts/config --file out/.config --enable KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS
scripts/config --file out/.config --enable KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG
scripts/config --file out/.config --enable KSU_SUSFS_OPEN_REDIRECT
scripts/config --file out/.config --enable KSU_SUSFS_SUS_MAP
scripts/config --file out/.config --enable KSU_SUSFS_PRIORITY_UID_FILTER

if [ "$ENABLE_KPM" = "true" ]; then
  scripts/config --file out/.config --enable KPM
  scripts/config --file out/.config --enable KALLSYMS_ALL
else
  scripts/config --file out/.config --disable KPM || true
fi

echo "=== [5/5] Committing patched tree so scripts/setlocalversion adds no '+' suffix ==="
git config user.name "github-actions[bot]"
git config user.email "github-actions[bot]@users.noreply.github.com"
git add -A
git commit -q -m "Integrate BakaSU + SuSFS" || true

echo "=== apply_susfs.sh completed cleanly ==="
