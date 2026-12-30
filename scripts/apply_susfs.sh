#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

KERNEL_DIR="${1:?Usage: apply_susfs.sh <kernel_dir> <base_defconfig|upstream> <susfs_dir> <patches_dir> <droidspaces_dir>}"
BASE_DEFCONFIG="${2:?}"
SUSFS_DIR="${3:?}"
KERNEL_PATCHES_DIR="${4:?}"
DROIDSPACES_DIR="${5:?}"

KMI_PREFIX="${KMI_PREFIX:--android15-8}"
LOCALVERSION_STR="${LOCALVERSION_STR:-}"
UPSTREAM_DEFCONFIGS="${UPSTREAM_DEFCONFIGS:-gki_defconfig vendor/sun_perf.config vendor/oplus/sun_perf.config}"
BAKASU_REF="${BAKASU_REF:-main}"
SUSFS_BRANCH="${SUSFS_BRANCH:-gki-android15-6.6}"
NOMOUNT_REF="${NOMOUNT_REF:-dev}"
ENABLE_KPM="${ENABLE_KPM:-false}"
ENABLE_BBG="${ENABLE_BBG:-true}"
ENABLE_DROIDSPACES="${ENABLE_DROIDSPACES:-true}"
ENABLE_NTSYNC="${ENABLE_NTSYNC:-true}"
ENABLE_NOMOUNT="${ENABLE_NOMOUNT:-true}"
ENABLE_EXTRA_FS="${ENABLE_EXTRA_FS:-true}"
ENABLE_STEALTH_HARDENING="${ENABLE_STEALTH_HARDENING:-true}"
ENABLE_PERF_TWEAKS="${ENABLE_PERF_TWEAKS:-true}"
ENABLE_AMNEZIAWG="${ENABLE_AMNEZIAWG:-true}"
ENABLE_ZSTD_157="${ENABLE_ZSTD_157:-true}"
ENABLE_BBR3="${ENABLE_BBR3:-true}"
ENABLE_ADIOS="${ENABLE_ADIOS:-true}"
ENABLE_BORE="${ENABLE_BORE:-true}"
ENABLE_AUTOFDO="${ENABLE_AUTOFDO:-true}"
ENABLE_THINLTO="${ENABLE_THINLTO:-true}"
AMNEZIAWG_DIR="${AMNEZIAWG_DIR:-}"
ZSTD_DIR="${ZSTD_DIR:-}"
BOUTEILLE_PATCHES_DIR="${BOUTEILLE_PATCHES_DIR:-}"

cd "$KERNEL_DIR"

if [ -z "$LOCALVERSION_STR" ] || [ "$LOCALVERSION_STR" = "auto" ]; then
  KERNEL_SHORT_SHA=$(git rev-parse --short=12 HEAD 2>/dev/null || echo "000000000000")
  LOCALVERSION_STR="${KMI_PREFIX}-g${KERNEL_SHORT_SHA}"
fi
echo "Resolved CONFIG_LOCALVERSION=${LOCALVERSION_STR}"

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

echo "=== [1/15] Integrating BakaSU (${BAKASU_REF}) ==="
curl -fLSs "https://raw.githubusercontent.com/Baka-SU/BakaSU/${BAKASU_REF}/kernel/setup.sh" | bash -s -- "$BAKASU_REF"

echo "=== [2/15] Applying SuSFS (${SUSFS_BRANCH}) ==="
cp -v "$SUSFS_DIR"/kernel_patches/fs/* ./fs/
cp -v "$SUSFS_DIR"/kernel_patches/include/linux/* ./include/linux/
apply_patch "SuSFS" "$SUSFS_DIR/kernel_patches/50_add_susfs_in_${SUSFS_BRANCH}.patch"

if [ "$ENABLE_STEALTH_HARDENING" = "true" ]; then
  echo "=== [3/15] Applying stealth & security hardening patches (Unicode, ADB/JDWP sockets, fake_config) ==="
  apply_patch "Unicode bypass fix" "$KERNEL_PATCHES_DIR/common/unicode_bypass_fix_6.1+.patch"
  apply_patch "Hide ADB/JDWP sockets" "$KERNEL_PATCHES_DIR/common/hide_adb_jdwp_sockets.patch"
  # SuSFS v2.4.0 changed the prologue of susfs_is_inode_sus_path(); patch --fuzz=3
  # can misplace the S_ISSOCK(adbd) block inside `if (!inode->i_mapping)` (dead code).
  # Relocate it cleanly to top-level before `if (!inode->i_mapping)` and assert placement.
  python3 - fs/susfs.c <<'PYEOF'
import re, sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").readlines()

def find_func_bounds(src_lines):
    start = None
    for i, line in enumerate(src_lines):
        if re.search(r'\bbool\s+susfs_is_inode_sus_path\s*\(\s*struct\s+inode\s*\*', line):
            start = i
            break
    if start is None:
        sys.exit("ERROR: susfs_is_inode_sus_path() not found in fs/susfs.c")
    depth = 0
    started = False
    for i in range(start, len(src_lines)):
        depth += src_lines[i].count("{") - src_lines[i].count("}")
        if "{" in src_lines[i]:
            started = True
        if started and depth == 0:
            return start, i
    sys.exit("ERROR: Failed to find closing brace of susfs_is_inode_sus_path()")

def analyze(src_lines):
    fstart, fend = find_func_bounds(src_lines)
    depth = 0
    sock_hits = []
    mapping_line = None
    for i in range(fstart, fend + 1):
        line = src_lines[i]
        if "S_ISSOCK(inode->i_mode)" in line and "susfs_is_current_app_uid()" in line:
            # Find matching closing brace of this if-block
            bdepth = 0
            bstarted = False
            bend = None
            for j in range(i, fend + 1):
                bdepth += src_lines[j].count("{") - src_lines[j].count("}")
                if "{" in src_lines[j]:
                    bstarted = True
                if bstarted and bdepth == 0:
                    bend = j
                    break
            if bend is None:
                sys.exit("ERROR: Unclosed S_ISSOCK block in susfs_is_inode_sus_path()")
            sock_hits.append((i, bend, depth))
        if mapping_line is None and re.search(r'if\s*\(\s*!inode->i_mapping\s*\)', line):
            mapping_line = i
        depth += line.count("{") - line.count("}")
    return fstart, fend, sock_hits, mapping_line

fstart, fend, sock_hits, mapping_line = analyze(lines)
if len(sock_hits) != 1:
    sys.exit(f"ERROR: Expected 1 S_ISSOCK(adbd) block in susfs_is_inode_sus_path(), found {len(sock_hits)}")

s_start, s_end, s_depth = sock_hits[0]
if s_depth != 1 or (mapping_line is not None and s_start > mapping_line):
    print(f"Fixing misplaced S_ISSOCK(adbd) block in fs/susfs.c (was lines {s_start+1}-{s_end+1}, brace depth={s_depth}, i_mapping check at line {mapping_line+1 if mapping_line is not None else 'N/A'})")
    block = lines[s_start:s_end + 1]
    del lines[s_start:s_end + 1]
    # Re-locate `if (!inode->i_mapping)` after deletion
    fstart, fend, _, mapping_line = analyze(lines)
    if mapping_line is None:
        sys.exit("ERROR: Cannot find `if (!inode->i_mapping)` anchor in susfs_is_inode_sus_path()")
    # Insert cleanly at top-level right before `if (!inode->i_mapping)`
    insert_lines = block + (["\n"] if not block[-1].endswith("\n\n") else [])
    lines[mapping_line:mapping_line] = insert_lines
    with open(path, "w", encoding="utf-8") as f:
        f.writelines(lines)

# Final strict verification after relocation
lines = open(path, encoding="utf-8").readlines()
fstart, fend, sock_hits, mapping_line = analyze(lines)
assert len(sock_hits) == 1, f"Expected 1 S_ISSOCK block after fix, got {len(sock_hits)}"
s_start, s_end, s_depth = sock_hits[0]
if s_depth != 1:
    sys.exit(f"ERROR: S_ISSOCK(adbd) block is NOT at top level of susfs_is_inode_sus_path() (depth={s_depth})!")
if mapping_line is not None and s_start >= mapping_line:
    sys.exit(f"ERROR: S_ISSOCK(adbd) block (line {s_start+1}) is NOT before `if (!inode->i_mapping)` (line {mapping_line+1})!")

print(f"Verified fs/susfs.c susfs_is_inode_sus_path(): S_ISSOCK(adbd) active at top-level lines {s_start+1}-{s_end+1} (before i_mapping check at line {mapping_line+1 if mapping_line is not None else 'N/A'}).")
for idx in range(fstart, min(fend + 1, (mapping_line or s_end) + 6)):
    print(f"  {idx+1}: {lines[idx]}", end="")
PYEOF
  apply_patch "Fake /proc/config.gz" "$KERNEL_PATCHES_DIR/common/fake_config.patch"
fi

if [ "$ENABLE_BBG" = "true" ]; then
  echo "=== [4/15] Integrating Baseband Guard (BBG) ==="
  curl -fLSs "https://raw.githubusercontent.com/vc-teahouse/Baseband-guard/main/setup.sh" | bash
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
  grep -n "baseband_guard" security/Kconfig
fi

if [ "$ENABLE_DROIDSPACES" = "true" ]; then
  echo "=== [5/15] Applying Droidspaces SYSVIPC KABI & USER_NS non-root guard ==="
  DS_PATCH="$DROIDSPACES_DIR/Documentation/resources/kernel-patches/GKI/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch"
  apply_patch "Droidspaces SYSVIPC KABI" "$DS_PATCH"
  apply_patch "Guard USER_NS for non-root" "$KERNEL_PATCHES_DIR/common/droidspaces/0001-Guard-USER_NS-for-non-root-users.patch"
fi

if [ "$ENABLE_NTSYNC" = "true" ]; then
  echo "=== [6/15] Applying NTSync backport (android15-6.6) ==="
  apply_patch "NTSync compat" "$KERNEL_PATCHES_DIR/common/ntsync/ntsync_compat_android15-6.6.patch"
  apply_patch "NTSync base" "$KERNEL_PATCHES_DIR/common/ntsync/ntsync_base.patch"
fi

if [ "$ENABLE_NOMOUNT" = "true" ]; then
  echo "=== [7/15] Integrating NoMount (${NOMOUNT_REF}, mountless VFS redirection) ==="
  curl -fLSs "https://raw.githubusercontent.com/maxsteeel/nomount/${NOMOUNT_REF}/kernel/setup.sh" | bash -s -- "$NOMOUNT_REF"
  test -L "fs/nomount" || { echo "ERROR: fs/nomount symlink missing!"; exit 1; }
  git -C "NoMount" log -1 --oneline
  check_rejects "NoMount"
fi

if [ "$ENABLE_PERF_TWEAKS" = "true" ]; then
  echo "=== [8/15] Applying audited ARM64 / power / s2idle / F2FS micro-optimizations ==="
  apply_patch "Avoid extra s2idle wake attempts" "$KERNEL_PATCHES_DIR/common/avoid_extra_s2idle_wake_attempts.patch"
  apply_patch "Alarmtimer minimize wakeup time" "$KERNEL_PATCHES_DIR/common/minimise_wakeup_time.patch"
  apply_patch "PM freezer 1s timeout" "$KERNEL_PATCHES_DIR/common/reduce_freeze_timeout.patch"
  apply_patch "Align clear_page to 16 bytes" "$KERNEL_PATCHES_DIR/common/clear_page_16bytes_align.patch"
  apply_patch "F2FS reduce congestion timeout" "$KERNEL_PATCHES_DIR/common/f2fs_reduce_congestion.patch"
  apply_patch "F2FS enlarge min_fsync_blocks" "$KERNEL_PATCHES_DIR/common/f2fs_enlarge_min_fsync_blocks.patch"
  apply_patch "F2FS reduce urgent GC sleep" "$KERNEL_PATCHES_DIR/common/reduce_gc_thread_sleep_time.patch"
fi

if [ "$ENABLE_AMNEZIAWG" = "true" ]; then
  echo "=== [9/15] Integrating AmneziaWG (in-tree built-in alongside WireGuard) ==="
  if [ -z "$AMNEZIAWG_DIR" ] || [ ! -d "$AMNEZIAWG_DIR" ]; then
    echo "ERROR: ENABLE_AMNEZIAWG=true requires AMNEZIAWG_DIR to be set!" >&2
    exit 1
  fi
  bash "${SCRIPT_DIR}/integrate_amneziawg.sh" "$KERNEL_DIR" "$AMNEZIAWG_DIR"
fi

if [ "$ENABLE_ZSTD_157" = "true" ]; then
  echo "=== [10/15] Upgrading in-tree lib/zstd to v1.5.7 ==="
  if [ -z "$ZSTD_DIR" ] || [ ! -d "$ZSTD_DIR/contrib/linux-kernel" ]; then
    echo "ERROR: ENABLE_ZSTD_157=true requires ZSTD_DIR to be set!" >&2
    exit 1
  fi
  make -C "$ZSTD_DIR/contrib/linux-kernel" import LINUX="$KERNEL_DIR"
  if [ ! -f "$KERNEL_DIR/include/linux/unaligned.h" ]; then
    find "$KERNEL_DIR/lib/zstd" "$KERNEL_DIR/include/linux" -maxdepth 3 -name '*.[ch]' \
      -exec sed -i 's|<linux/unaligned\.h>|<asm/unaligned.h>|g' {} +
  fi
  grep -m1 "ZSTD_VERSION_RELEASE" include/linux/zstd_lib.h || true
fi

if [ "$ENABLE_BBR3" = "true" ]; then
  echo "=== [11/15] Applying KMI-safe BBRv3 + per-socket ctx ownership hardening ==="
  if [ -z "$BOUTEILLE_PATCHES_DIR" ] || [ ! -d "$BOUTEILLE_PATCHES_DIR/common/bbrv3" ]; then
    echo "ERROR: ENABLE_BBR3=true requires BOUTEILLE_PATCHES_DIR to be set!" >&2
    exit 1
  fi
  apply_patch "BBRv3 android15-6.6" "$BOUTEILLE_PATCHES_DIR/common/bbrv3/0001-net-tcp-backport-BBRv3-to-android15-6.6.patch"
  apply_patch "BBRv3 per-socket ctx ownership" "$BOUTEILLE_PATCHES_DIR/common/bbrv3/0003-net-tcp-bbr3-own-the-private-ctx-per-socket-5.10-6.6.patch"
  test -f "net/ipv4/tcp_bbr3.c" || { echo "ERROR: net/ipv4/tcp_bbr3.c missing after BBRv3 patch!"; exit 1; }
fi

if [ "$ENABLE_ADIOS" = "true" ]; then
  echo "=== [12/15] Applying ADIOS adaptive deadline I/O scheduler (6.6) ==="
  if [ -z "$BOUTEILLE_PATCHES_DIR" ] || [ ! -f "$BOUTEILLE_PATCHES_DIR/experimental/adios_ioscheduler_6.6.patch" ]; then
    echo "ERROR: ENABLE_ADIOS=true requires BOUTEILLE_PATCHES_DIR/experimental/adios_ioscheduler_6.6.patch!" >&2
    exit 1
  fi
  apply_patch "ADIOS I/O scheduler" "$BOUTEILLE_PATCHES_DIR/experimental/adios_ioscheduler_6.6.patch"
  test -f "block/adios.c" || { echo "ERROR: block/adios.c missing after ADIOS patch!"; exit 1; }
fi

if [ "$ENABLE_BORE" = "true" ]; then
  echo "=== [13/15] Applying KMI-safe BORE 5.9.6 CPU scheduler (EEVDF, 6.6) ==="
  if [ -z "$BOUTEILLE_PATCHES_DIR" ] || [ ! -f "$BOUTEILLE_PATCHES_DIR/experimental/bore_6.6.patch" ]; then
    echo "ERROR: ENABLE_BORE=true requires BOUTEILLE_PATCHES_DIR/experimental/bore_6.6.patch!" >&2
    exit 1
  fi
  # Normalize OnePlus 750us base_slice to GKI canon 700us if present (no-op on LineageOS sm8750)
  sed -i 's/750000ULL/700000ULL/g; s/0\.75 msec/0.70 msec/g' kernel/sched/fair.c
  rc=0
  patch -p1 --batch --forward --ignore-whitespace --fuzz=3 < "$BOUTEILLE_PATCHES_DIR/experimental/bore_6.6.patch" || rc=$?
  check_rejects "BORE 5.9.6"
  if [ "$rc" -ne 0 ]; then
    echo "!!! Patch failed (exit ${rc}) during [BORE 5.9.6] !!!"
    exit "$rc"
  fi
  find . -name '*.orig' -not -path './.git/*' -delete

  # Track sysctl_sched_base_slice inside set_protect_slice() if present
  if grep -q 'u64 slice = normalized_sysctl_sched_base_slice;' kernel/sched/fair.c; then
    sed -i -E 's/^([[:space:]]*)u64 slice = normalized_sysctl_sched_base_slice;/\1u64 slice = sysctl_sched_base_slice;/' kernel/sched/fair.c
    grep -q 'u64 slice = sysctl_sched_base_slice;' kernel/sched/fair.c \
      || { echo "ERROR: BORE set_protect_slice transform failed!"; exit 1; }
    echo "Applied BORE set_protect_slice() transform in kernel/sched/fair.c"
  fi

  # Anchored insert #1: dequeue_task_fair BORE restart_burst block (pulled out of patch to prevent fuzz misplacement)
  DEQ_CNT=$(grep -c 'util_est_dequeue(&rq->cfs, p);' kernel/sched/fair.c)
  [ "$DEQ_CNT" = "1" ] || { echo "ERROR: BORE dequeue anchor not unique in fair.c (${DEQ_CNT} matches)"; exit 1; }
  if ! awk '/util_est_dequeue\(&rq->cfs, p\);/{getline; if ($0 ~ /^#ifdef CONFIG_SCHED_BORE/) f=1} END{exit !f}' kernel/sched/fair.c; then
    awk '
      /util_est_dequeue\(&rq->cfs, p\);/ && !ins {
        print
        print "#ifdef CONFIG_SCHED_BORE"
        print "\tif (task_sleep) {"
        print "\t\tcfs_rq = cfs_rq_of(se);"
        print "\t\tif (cfs_rq->curr == se)"
        print "\t\t\tupdate_curr(cfs_rq);"
        print "\t\trestart_burst(se);"
        print "\t}"
        print "#endif // CONFIG_SCHED_BORE"
        ins=1; next
      }
      {print}
    ' kernel/sched/fair.c > kernel/sched/fair.c.new && mv kernel/sched/fair.c.new kernel/sched/fair.c
  fi
  awk -v pat='restart_burst(se);' -v what='BORE dequeue_task_fair block' '
    { line=$0; sub(/\/\/.*/,"",line)
      if (!f && index($0,pat)>0) { f=1
        if (d<=0) { printf("ERROR: %s at brace depth %d (file scope), line %d\n",what,d,NR); bad=1 }
        else printf("Verified %s inside function at line %d (brace depth=%d)\n",what,NR,d) }
      o=gsub(/\{/,"{",line); c=gsub(/\}/,"}",line); d+=o-c }
    END{ if(!f){printf("ERROR: %s not found\n",what); exit 1} exit bad?1:0 }' kernel/sched/fair.c

  # Anchored insert #2: sched_bore_init() in kernel/sched/core.c
  WAIT_CNT=$(grep -c '^[[:space:]]*wait_bit_init();' kernel/sched/core.c)
  [ "$WAIT_CNT" = "1" ] || { echo "ERROR: BORE wait_bit_init() anchor not unique in core.c (${WAIT_CNT} matches)"; exit 1; }
  if ! grep -q 'sched_bore_init();' kernel/sched/core.c; then
    awk '
      /^[[:space:]]*wait_bit_init\(\);/ && !ins {
        print "#ifdef CONFIG_SCHED_BORE"
        print "\tsched_bore_init();"
        print "#endif // CONFIG_SCHED_BORE"
        print ""
        ins=1
      }
      {print}
    ' kernel/sched/core.c > kernel/sched/core.c.new && mv kernel/sched/core.c.new kernel/sched/core.c
  fi
  awk -v pat='sched_bore_init();' -v what='BORE sched_bore_init()' '
    { line=$0; sub(/\/\/.*/,"",line)
      if (!f && index($0,pat)>0 && $0 !~ /^[[:space:]]*(extern|void)/) { f=1
        if (d<=0) { printf("ERROR: %s at brace depth %d (file scope), line %d\n",what,d,NR); bad=1 }
        else printf("Verified %s inside sched_init() at line %d (brace depth=%d)\n",what,NR,d) }
      o=gsub(/\{/,"{",line); c=gsub(/\}/,"}",line); d+=o-c }
    END{ if(!f){printf("ERROR: %s not found\n",what); exit 1} exit bad?1:0 }' kernel/sched/core.c

  test -f "kernel/sched/bore.c" || { echo "ERROR: kernel/sched/bore.c missing after BORE patch!"; exit 1; }
  grep -qE 'ANDROID_KABI_USE\(1, (struct sched_burst \*bore|u64 bore_burst_time)\);' include/linux/sched.h \
    || { echo "ERROR: BORE KABI slot ANDROID_KABI_USE missing in include/linux/sched.h!"; exit 1; }
fi

if [ "$ENABLE_AUTOFDO" = "true" ]; then
  # Clang >= 20 emits .rel.llvm.call-graph-profile under AutoFDO, which KVM nVHE gen-hyprel rejects.
  NVHE_MK="arch/arm64/kvm/hyp/nvhe/Makefile.nvhe"
  if [ -f "$NVHE_MK" ] && ! grep -q '^AUTOFDO_PROFILE' "$NVHE_MK"; then
    echo 'AUTOFDO_PROFILE := n' >> "$NVHE_MK"
    echo "Disabled AutoFDO for KVM nVHE hyp in ${NVHE_MK} (Clang >= 20 gen-hyprel compatibility)"
  fi
fi

echo "=== [14/15] Committing patched source tree (keeps worktree clean, prevents -dirty) ==="
mkdir -p .git/info
grep -qxF '/out/' .git/info/exclude 2>/dev/null || echo '/out/' >> .git/info/exclude
git config user.name "github-actions[bot]"
git config user.email "github-actions[bot]@users.noreply.github.com"
git add -A
git commit -q -m "Integrate BakaSU + SuSFS + BBG + NoMount + NTSync + Droidspaces + AmneziaWG + zstd 1.5.7 + BBRv3 + ADIOS + BORE" || true

echo "=== [15/15] Generating base .config and applying KABI-safe feature Kconfig ==="
mkdir -p out
if [ "$BASE_DEFCONFIG" = "upstream" ] || [ -z "$BASE_DEFCONFIG" ]; then
  echo "Synthesizing base .config from upstream fragments: ${UPSTREAM_DEFCONFIGS}"
  MAKE_CFG_ARGS="O=out ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_COMPAT=arm-linux-gnueabi-"
  # shellcheck disable=SC2086
  make $MAKE_CFG_ARGS $UPSTREAM_DEFCONFIGS
else
  echo "Using explicit base defconfig file: ${BASE_DEFCONFIG}"
  cp "$BASE_DEFCONFIG" out/.config
fi

# Lock vermagic to standard Android 15 GKI KMI format (e.g. -android15-8-g<12-char-sha>)
scripts/config --file out/.config --disable LOCALVERSION_AUTO
scripts/config --file out/.config --set-str LOCALVERSION "$LOCALVERSION_STR"

# Avoid spurious compiler warning failures across Clang revisions & configure LTO mode
scripts/config --file out/.config --disable WERROR
if [ "$ENABLE_THINLTO" = "true" ]; then
  scripts/config --file out/.config --disable LTO_NONE
  scripts/config --file out/.config --disable LTO_CLANG_FULL
  scripts/config --file out/.config --enable LTO_CLANG_THIN
  # Keep all exported KMI symbols intact for external /vendor_dlkm/*.ko modules
  scripts/config --file out/.config --disable TRIM_UNUSED_KSYMS
else
  scripts/config --file out/.config --enable LTO_NONE
  scripts/config --file out/.config --disable LTO_CLANG_THIN
  scripts/config --file out/.config --disable LTO_CLANG_FULL
fi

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
  CUR_LSM=$(grep -m1 '^CONFIG_LSM=' out/.config | sed -E 's/^CONFIG_LSM="(.*)"$/\1/' || true)
  case "$CUR_LSM" in
    *baseband_guard*) ;;
    *selinux*)
      NEW_LSM=$(echo "$CUR_LSM" | sed 's/selinux/selinux,baseband_guard/')
      scripts/config --file out/.config --set-str LSM "$NEW_LSM"
      ;;
    "")
      echo "CONFIG_LSM not set yet in out/.config; relying on patched security/Kconfig default."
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
  # Zero-KABI-impact filesystem & network queue/protocol additions
  scripts/config --file out/.config --enable NTFS3_FS
  scripts/config --file out/.config --enable NTFS3_LZX_XPRESS
  scripts/config --file out/.config --enable SQUASHFS
  scripts/config --file out/.config --enable SQUASHFS_XZ
  scripts/config --file out/.config --enable SQUASHFS_ZSTD
  scripts/config --file out/.config --enable NET_SCH_CAKE
  scripts/config --file out/.config --enable NET_SCH_PIE
  scripts/config --file out/.config --enable NET_SCH_FQ_PIE
  scripts/config --file out/.config --enable NETFILTER_XT_TARGET_HL
  scripts/config --file out/.config --enable IP_NF_TARGET_TTL
  scripts/config --file out/.config --enable IP6_NF_TARGET_HL
  scripts/config --file out/.config --enable TLS
fi

if [ "$ENABLE_BBR3" = "true" ]; then
  scripts/config --file out/.config --enable TCP_CONG_BBR3
  scripts/config --file out/.config --disable DEFAULT_CUBIC
  scripts/config --file out/.config --disable DEFAULT_BBR
  scripts/config --file out/.config --disable DEFAULT_RENO
  scripts/config --file out/.config --enable DEFAULT_BBR3
  scripts/config --file out/.config --set-str DEFAULT_TCP_CONG "bbr3"
  # Default queuing discipline to Fair Queue (fq) for optimal BBRv3 pacing out-of-the-box
  scripts/config --file out/.config --enable NET_SCH_FQ
  scripts/config --file out/.config --enable NET_SCH_DEFAULT
  scripts/config --file out/.config --disable DEFAULT_PFIFO_FAST
  scripts/config --file out/.config --disable DEFAULT_FQ_CODEL
  scripts/config --file out/.config --disable DEFAULT_FQ_PIE
  scripts/config --file out/.config --enable DEFAULT_FQ
  scripts/config --file out/.config --set-str DEFAULT_NET_SCH "fq"
fi

if [ "$ENABLE_ADIOS" = "true" ]; then
  scripts/config --file out/.config --enable MQ_IOSCHED_ADIOS
  scripts/config --file out/.config --enable MQ_IOSCHED_DEFAULT_ADIOS
fi

if [ "$ENABLE_BORE" = "true" ]; then
  scripts/config --file out/.config --enable SCHED_BORE
fi

if [ "$ENABLE_AUTOFDO" = "true" ]; then
  scripts/config --file out/.config --enable AUTOFDO_CLANG
else
  scripts/config --file out/.config --disable AUTOFDO_CLANG || true
fi

if [ "$ENABLE_PERF_TWEAKS" = "true" ]; then
  # Zero-KABI-impact standby power & ARM64 Oryon crypto optimizations
  scripts/config --file out/.config --enable KFENCE_DEFERRABLE
  scripts/config --file out/.config --enable RCU_NOCB_CPU_DEFAULT_ALL
  scripts/config --file out/.config --enable RCU_LAZY
  scripts/config --file out/.config --disable RCU_LAZY_DEFAULT_OFF
  scripts/config --file out/.config --enable WQ_POWER_EFFICIENT_DEFAULT
  scripts/config --file out/.config --enable CRYPTO_AES_ARM64_CE_CCM
  scripts/config --file out/.config --enable CRYPTO_SHA3_ARM64
fi

if [ "$ENABLE_AMNEZIAWG" = "true" ]; then
  scripts/config --file out/.config --enable AMNEZIAWG
  scripts/config --file out/.config --disable AMNEZIAWG_DEBUG
fi

if [ "$ENABLE_KPM" = "true" ]; then
  scripts/config --file out/.config --enable KPM
  scripts/config --file out/.config --enable KALLSYMS_ALL
else
  scripts/config --file out/.config --disable KPM || true
fi

echo "=== apply_susfs.sh completed cleanly ==="
