#!/usr/bin/env bash
set -euo pipefail

KERNEL_DIR="${1:?Usage: apply_susfs.sh <kernel_dir> <base_defconfig> <susfs_dir> <patches_dir> <droidspaces_dir>}"
BASE_DEFCONFIG="${2:?}"
SUSFS_DIR="${3:?}"
KERNEL_PATCHES_DIR="${4:?}"
DROIDSPACES_DIR="${5:?}"

LOCALVERSION_STR="${LOCALVERSION_STR:--4k-g01ee97578159}"
BAKASU_REF="${BAKASU_REF:-main}"
SUSFS_BRANCH="${SUSFS_BRANCH:-gki-android15-6.6}"
ENABLE_KPM="${ENABLE_KPM:-false}"
ENABLE_BBG="${ENABLE_BBG:-true}"
ENABLE_DROIDSPACES="${ENABLE_DROIDSPACES:-true}"
ENABLE_NTSYNC="${ENABLE_NTSYNC:-true}"
ENABLE_NOMOUNT="${ENABLE_NOMOUNT:-true}"
ENABLE_EXTRA_FS="${ENABLE_EXTRA_FS:-true}"

cd "$KERNEL_DIR"

check_rejects() {
  local stage="$1"
  local rej_files
  rej_files=$(find . -name "*.rej" -not -path "./.git/*" -not -path "./out/*")
  if [ -n "$rej_files" ]; then
    echo "!!! Found rejected hunks during [${stage}] !!!"
    for r in $rej_files; do
      echo "==================== $r ===================="
      cat "$r"
    done
    exit 1
  fi
}

apply_patch() {
  local stage="$1"
  local patch_file="$2"
  local rc=0
  if [ ! -f "$patch_file" ]; then
    echo "!!! Patch file not found for [${stage}]: ${patch_file} !!!"
    exit 1
  fi
  patch -p1 --batch --forward --fuzz=3 < "$patch_file" || rc=$?
  check_rejects "$stage"
  if [ "$rc" -ne 0 ]; then
    echo "!!! Patch failed (exit ${rc}) during [${stage}] without .rej files (e.g. missing target file or malformed patch) !!!"
    exit "$rc"
  fi
}

echo "=== [1/8] Integrating BakaSU (${BAKASU_REF}) ==="
curl -fLSs "https://raw.githubusercontent.com/Baka-SU/BakaSU/${BAKASU_REF}/kernel/setup.sh" | bash -s -- "$BAKASU_REF"

echo "=== [2/8] Applying SuSFS (${SUSFS_BRANCH}) ==="
cp -v "$SUSFS_DIR"/kernel_patches/fs/* ./fs/
cp -v "$SUSFS_DIR"/kernel_patches/include/linux/* ./include/linux/
apply_patch "SuSFS" "$SUSFS_DIR/kernel_patches/50_add_susfs_in_${SUSFS_BRANCH}.patch"

if [ "$ENABLE_BBG" = "true" ]; then
  echo "=== [3/8] Integrating Baseband Guard (BBG) ==="
  curl -fLSs "https://raw.githubusercontent.com/vc-teahouse/Baseband-guard/main/setup.sh" | bash
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
  grep -n "baseband_guard" security/Kconfig
fi

if [ "$ENABLE_DROIDSPACES" = "true" ]; then
  echo "=== [4/8] Applying Droidspaces SYSVIPC KABI patch (preserves MODVERSIONS CRCs) ==="
  DS_PATCH="$DROIDSPACES_DIR/Documentation/resources/kernel-patches/GKI/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch"
  apply_patch "Droidspaces SYSVIPC KABI" "$DS_PATCH"
fi

if [ "$ENABLE_NTSYNC" = "true" ]; then
  echo "=== [5/8] Applying NTSync backport (android15-6.6) ==="
  apply_patch "NTSync compat" "$KERNEL_PATCHES_DIR/common/ntsync/ntsync_compat_android15-6.6.patch"
  apply_patch "NTSync base" "$KERNEL_PATCHES_DIR/common/ntsync/ntsync_base.patch"
fi

if [ "$ENABLE_NOMOUNT" = "true" ]; then
  echo "=== [6/8] Integrating NoMount (mountless VFS redirection) ==="
  curl -fLSs "https://raw.githubusercontent.com/maxsteeel/nomount/refs/heads/dev/kernel/setup.sh" | bash -s dev
  test -L "fs/nomount" || { echo "ERROR: fs/nomount symlink missing!"; exit 1; }
  check_rejects "NoMount"
fi

echo "=== [7/8] Applying optimal Kconfig (4K + locked vermagic + KABI-safe feature set) ==="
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

# BakaSU built-in + SUSFS Inline Hook (minimal attack surface)
scripts/config --file out/.config --enable KSU
scripts/config --file out/.config --disable KSU_DEBUG
scripts/config --file out/.config --disable KSU_TOOLKIT_SUPPORT
scripts/config --file out/.config --enable KSU_MULTI_MANAGER_SUPPORT
scripts/config --file out/.config --disable KSU_TRACEPOINT_HOOK
scripts/config --file out/.config --disable KSU_MANUAL_HOOK
scripts/config --file out/.config --enable KSU_SUSFS

# Full SuSFS stealth suite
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

if [ "$ENABLE_BBG" = "true" ]; then
  scripts/config --file out/.config --enable BBG
  CUR_LSM=$(grep -m1 '^CONFIG_LSM=' out/.config | sed -E 's/^CONFIG_LSM="(.*)"$/\1/')
  case "$CUR_LSM" in
    *baseband_guard*) ;;
    *selinux*)
      NEW_LSM=$(echo "$CUR_LSM" | sed 's/selinux/selinux,baseband_guard/')
      scripts/config --file out/.config --set-str LSM "$NEW_LSM"
      ;;
    *)
      scripts/config --file out/.config --set-str LSM "${CUR_LSM},baseband_guard"
      ;;
  esac
fi

if [ "$ENABLE_DROIDSPACES" = "true" ]; then
  # KABI-safe Droidspaces / Linux container config set
  scripts/config --file out/.config --enable PID_NS
  scripts/config --file out/.config --enable USER_NS
  scripts/config --file out/.config --enable SYSVIPC
  scripts/config --file out/.config --enable POSIX_MQUEUE
  scripts/config --file out/.config --enable IPC_NS
  scripts/config --file out/.config --enable DEVTMPFS
  scripts/config --file out/.config --enable BINFMT_MISC
  scripts/config --file out/.config --enable BINFMT_SCRIPT
  scripts/config --file out/.config --enable BINFMT_ELF
  scripts/config --file out/.config --enable NETFILTER_XT_MATCH_ADDRTYPE
  scripts/config --file out/.config --enable IP6_NF_NAT
  scripts/config --file out/.config --enable IP6_NF_TARGET_MASQUERADE
  scripts/config --file out/.config --enable MACVLAN
  scripts/config --file out/.config --enable IP_NF_TARGET_REJECT
  scripts/config --file out/.config --enable IP6_NF_TARGET_REJECT
  scripts/config --file out/.config --enable NETFILTER_XT_TARGET_LOG
  scripts/config --file out/.config --enable NETFILTER_XT_MATCH_RECENT
  scripts/config --file out/.config --enable IP_SET
  scripts/config --file out/.config --enable IP_SET_HASH_IP
  scripts/config --file out/.config --enable IP_SET_HASH_NET
  scripts/config --file out/.config --enable NETFILTER_XT_SET
fi

if [ "$ENABLE_NTSYNC" = "true" ]; then
  scripts/config --file out/.config --enable NTSYNC
fi

if [ "$ENABLE_NOMOUNT" = "true" ]; then
  scripts/config --file out/.config --enable NOMOUNT
fi

if [ "$ENABLE_EXTRA_FS" = "true" ]; then
  # Zero-KABI-impact filesystem & network queue additions
  scripts/config --file out/.config --enable NTFS3_FS
  scripts/config --file out/.config --enable NTFS3_LZX_XPRESS
  scripts/config --file out/.config --enable SQUASHFS
  scripts/config --file out/.config --enable SQUASHFS_XZ
  scripts/config --file out/.config --enable SQUASHFS_ZSTD
  scripts/config --file out/.config --enable NET_SCH_CAKE
fi

if [ "$ENABLE_KPM" = "true" ]; then
  scripts/config --file out/.config --enable KPM
  scripts/config --file out/.config --enable KALLSYMS_ALL
else
  scripts/config --file out/.config --disable KPM || true
fi

echo "=== [8/8] Committing patched tree ==="
git config user.name "github-actions[bot]"
git config user.email "github-actions[bot]@users.noreply.github.com"
git add -A
git commit -q -m "Integrate BakaSU + SuSFS + BBG + NoMount + NTSync + Droidspaces" || true

echo "=== apply_susfs.sh completed cleanly ==="
