#!/usr/bin/env bash
set -euo pipefail

# Extract exported vmlinux symbol CRCs (MODVERSIONS / KABI) and compare against
# the last known-good baseline (repo file or latest GitHub Release asset).
# Fails if any baseline symbol CRC changed or was removed (unless ALLOW_KABI_DRIFT=true).

OUT_DIR="${1:?Usage: check_kabi.sh <kernel_out_dir> <output_crcs_gz>}"
OUT_GZ="${2:?}"

KERNEL_COMMIT="${KERNEL_COMMIT:-unknown}"
KERNEL_VER="${KERNEL_VER:-unknown}"
ALLOW_KABI_DRIFT="${ALLOW_KABI_DRIFT:-false}"
KABI_BASELINE_FILE="${KABI_BASELINE_FILE:-}"
NM_BIN="${NM_BIN:-llvm-nm}"
if ! command -v "$NM_BIN" >/dev/null 2>&1; then
  NM_BIN="nm"
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

CUR_SORTED="${TMP_DIR}/current.symvers"
BASE_RAW="${TMP_DIR}/baseline.raw"
BASE_SORTED="${TMP_DIR}/baseline.symvers"

echo "=== Extracting KABI symbol CRCs from ${OUT_DIR} ==="
python3 - "$OUT_DIR" "$NM_BIN" "$CUR_SORTED" <<'PYEOF'
import os, subprocess, sys

out_dir, nm_bin, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
syms = {}

def parse_symvers(path):
    with open(path) as f:
        for line in f:
            parts = line.strip().split()
            if len(parts) >= 3 and parts[2] == "vmlinux":
                crc = int(parts[0], 16) & 0xFFFFFFFF
                syms[parts[1]] = f"0x{crc:08x}"

vmlinux_symvers = os.path.join(out_dir, "vmlinux.symvers")
module_symvers = os.path.join(out_dir, "Module.symvers")
vmlinux = os.path.join(out_dir, "vmlinux")

if os.path.isfile(vmlinux_symvers) and os.path.getsize(vmlinux_symvers) > 0:
    print(f"Source: {vmlinux_symvers}")
    parse_symvers(vmlinux_symvers)
elif os.path.isfile(module_symvers) and os.path.getsize(module_symvers) > 0:
    print(f"Source: {module_symvers}")
    parse_symvers(module_symvers)
elif os.path.isfile(vmlinux) and os.path.getsize(vmlinux) > 0:
    print(f"Source: {nm_bin} {vmlinux} (__crc_*)")
    proc = subprocess.run([nm_bin, vmlinux], check=True, capture_output=True, text=True)
    for line in proc.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[1] == "A" and parts[2].startswith("__crc_"):
            crc = int(parts[0], 16) & 0xFFFFFFFF
            syms[parts[2][6:]] = f"0x{crc:08x}"
else:
    print(f"::error::Cannot find vmlinux.symvers, Module.symvers, or vmlinux in {out_dir}")
    sys.exit(1)

with open(out_path, "w") as f:
    for sym in sorted(syms):
        f.write(f"{sym} {syms[sym]}\n")
PYEOF

CUR_COUNT=$(wc -l < "$CUR_SORTED")
echo "Extracted ${CUR_COUNT} exported vmlinux symbol CRCs."

if [ "$CUR_COUNT" -lt 3000 ]; then
  echo "::error::Expected >= 3000 exported symbols with MODVERSIONS CRCs, found only ${CUR_COUNT}!"
  exit 1
fi

mkdir -p "$(dirname "$OUT_GZ")"
{
  echo "# KERNEL_COMMIT=${KERNEL_COMMIT}"
  echo "# KERNEL_VER=${KERNEL_VER}"
  cat "$CUR_SORTED"
} | gzip -9c > "$OUT_GZ"
echo "Saved KABI snapshot to ${OUT_GZ} ($(du -h "$OUT_GZ" | cut -f1))."

# Locate baseline KABI snapshot
HAS_BASELINE="false"
BASELINE_SOURCE=""

if [ -n "$KABI_BASELINE_FILE" ] && [ -f "$KABI_BASELINE_FILE" ]; then
  gzip -dc "$KABI_BASELINE_FILE" > "$BASE_RAW"
  HAS_BASELINE="true"
  BASELINE_SOURCE="$KABI_BASELINE_FILE"
elif [ -n "${GITHUB_REPOSITORY:-}" ] && command -v gh >/dev/null 2>&1; then
  ASSET_INFO=$(gh api "repos/${GITHUB_REPOSITORY}/releases?per_page=20" \
    --jq '[.[] | select(.draft == false) | {tag: .tag_name, asset_id: (.assets[] | select(.name == "kabi-crcs.txt.gz") | .id)}][0] | if . then "\(.tag)\t\(.asset_id)" else "" end' 2>/dev/null || true)
  if [ -n "$ASSET_INFO" ]; then
    BASE_TAG=$(printf '%s' "$ASSET_INFO" | cut -f1)
    BASE_ASSET_ID=$(printf '%s' "$ASSET_INFO" | cut -f2)
    echo "Downloading baseline kabi-crcs.txt.gz from release ${BASE_TAG} (asset ${BASE_ASSET_ID})..."
    if gh api -H "Accept: application/octet-stream" "repos/${GITHUB_REPOSITORY}/releases/assets/${BASE_ASSET_ID}" \
      | gzip -dc > "$BASE_RAW" 2>/dev/null; then
      HAS_BASELINE="true"
      BASELINE_SOURCE="release:${BASE_TAG}"
    fi
  fi
fi

if [ "$HAS_BASELINE" != "true" ]; then
  echo "=== No previous KABI baseline found; this build will establish the initial KABI CRC snapshot (${CUR_COUNT} symbols) ==="
  exit 0
fi

BASE_COMMIT=$(grep -m1 '^# KERNEL_COMMIT=' "$BASE_RAW" | cut -d= -f2 || true)
BASE_VER=$(grep -m1 '^# KERNEL_VER=' "$BASE_RAW" | cut -d= -f2 || true)
grep -v '^#' "$BASE_RAW" | LC_ALL=C sort -u > "$BASE_SORTED"

echo "=== Comparing against KABI baseline (${BASELINE_SOURCE}, commit=${BASE_COMMIT:-unknown}, ver=${BASE_VER:-unknown}) ==="

if [ -n "$BASE_COMMIT" ] && [ "$KERNEL_COMMIT" != "unknown" ] && [ "$BASE_COMMIT" != "$KERNEL_COMMIT" ]; then
  echo "::warning::Base kernel commit changed (${BASE_COMMIT:0:12} -> ${KERNEL_COMMIT:0:12}); skipping strict KABI failure against old ROM commit."
  ALLOW_KABI_DRIFT="true"
fi

python3 - "$BASE_SORTED" "$CUR_SORTED" "$ALLOW_KABI_DRIFT" <<'PYEOF'
import sys

base_path, cur_path, allow_drift = sys.argv[1], sys.argv[2], sys.argv[3] == "true"

def load(path):
    d = {}
    with open(path) as f:
        for line in f:
            parts = line.strip().split()
            if len(parts) == 2:
                d[parts[0]] = parts[1]
    return d

base = load(base_path)
cur = load(cur_path)

removed = sorted(k for k in base if k not in cur)
added = sorted(k for k in cur if k not in base)
changed = sorted((k, base[k], cur[k]) for k in base if k in cur and base[k] != cur[k])
unchanged = len(base) - len(removed) - len(changed)

print(f"KABI CRC Summary: baseline={len(base)}, unchanged={unchanged}, added={len(added)}, changed={len(changed)}, removed={len(removed)}")

level = "::warning::" if allow_drift else "::error::"

if changed:
    print(f"{level}KABI CRC CHANGED for exported symbols (breaks /vendor_dlkm MODVERSIONS!):")
    for sym, old_crc, new_crc in changed[:50]:
        print(f"  CHANGED: {sym}: {old_crc} -> {new_crc}")
    if len(changed) > 50:
        print(f"  ... and {len(changed) - 50} more changed symbols")

if removed:
    print(f"{level}KABI SYMBOLS REMOVED (breaks /vendor_dlkm MODVERSIONS!):")
    for sym in removed[:50]:
        print(f"  REMOVED: {sym}")
    if len(removed) > 50:
        print(f"  ... and {len(removed) - 50} more removed symbols")

if (changed or removed) and not allow_drift:
    print("::error::KABI gate FAILED! Set allow_kabi_drift=true only if you intentionally changed KABI and verified /vendor_dlkm.")
    sys.exit(1)

if changed or removed:
    print("::warning::KABI drift detected but allowed (allow_kabi_drift=true or kernel_commit changed).")
else:
    print("KABI gate PASSED: 100% of baseline exported symbol CRCs preserved!")
PYEOF
