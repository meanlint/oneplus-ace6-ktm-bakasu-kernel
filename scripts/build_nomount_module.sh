#!/usr/bin/env bash
set -euo pipefail

# Build a matching arm64 NoMount metamodule ZIP from the exact same maxsteeel/nomount
# git checkout integrated into the kernel tree (ensuring 100% kernel/userspace ABI match).

NOMOUNT_DIR="${1:?Usage: build_nomount_module.sh <nomount_git_dir> <output_dir> <zig_bin> [lkmloader_dir]}"
OUT_DIR="${2:?}"
ZIG_BIN="${3:?}"
LKMLOADER_DIR="${4:-}"

if [ ! -d "$NOMOUNT_DIR/module" ] || [ ! -f "$NOMOUNT_DIR/userspace/src/nm.c" ]; then
  echo "::error::Invalid NoMount source directory: ${NOMOUNT_DIR}" >&2
  exit 1
fi

if [ ! -x "$ZIG_BIN" ]; then
  echo "::error::zig binary not executable: ${ZIG_BIN}" >&2
  exit 1
fi

STRIP_BIN="${STRIP_BIN:-llvm-strip}"
if ! command -v "$STRIP_BIN" >/dev/null 2>&1; then
  STRIP_BIN="strip"
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

export ZIG_GLOBAL_CACHE_DIR="${TMP_DIR}/zig-global-cache"
export ZIG_LOCAL_CACHE_DIR="${TMP_DIR}/zig-local-cache"
mkdir -p "$ZIG_GLOBAL_CACHE_DIR" "$ZIG_LOCAL_CACHE_DIR"

STAGE_DIR="${TMP_DIR}/module"
cp -a "$NOMOUNT_DIR/module" "$STAGE_DIR"
mkdir -p "$STAGE_DIR/bin" "$STAGE_DIR/lkm"
# Ensure $MODPATH/lkm exists under all Android unzip implementations before customize.sh runs
touch "$STAGE_DIR/lkm/.keep"

echo "=== Compiling NoMount nm-arm64 via zig cc ==="
"$ZIG_BIN" cc -target aarch64-linux -Oz -Xclang -Oz -mcmodel=tiny -static -ffreestanding -flto \
  -fno-ident -fno-unwind-tables -fno-asynchronous-unwind-tables \
  -Wl,--gc-sections,-z,norelro -mllvm -enable-machine-outliner=always \
  "$NOMOUNT_DIR/userspace/src/nm.c" -o "$STAGE_DIR/bin/nm-arm64"
"$STRIP_BIN" --strip-all "$STAGE_DIR/bin/nm-arm64" 2>/dev/null || true

if [ -z "$LKMLOADER_DIR" ] || [ ! -f "$LKMLOADER_DIR/src/lkmloader.c" ]; then
  LKMLOADER_DIR="${TMP_DIR}/lkmloader"
  git clone --depth 1 https://github.com/maxsteeel/lkmloader.git "$LKMLOADER_DIR"
fi

echo "=== Compiling lkmloader-arm64 via zig cc ==="
"$ZIG_BIN" cc -target aarch64-linux -Oz -Xclang -Oz -static -ffreestanding -flto \
  -fmerge-all-constants -fomit-frame-pointer -fno-unwind-tables \
  -fno-asynchronous-unwind-tables -fno-ident -Wl,--gc-sections,-z,norelro \
  -Wno-invalid-noreturn -mllvm -enable-machine-outliner=always \
  "$LKMLOADER_DIR/src/lkmloader.c" -o "$STAGE_DIR/bin/lkmloader-arm64"
"$STRIP_BIN" --strip-all "$STAGE_DIR/bin/lkmloader-arm64" 2>/dev/null || true

echo "=== Verifying built arm64 static binaries ==="
file "$STAGE_DIR/bin/nm-arm64" "$STAGE_DIR/bin/lkmloader-arm64"
file "$STAGE_DIR/bin/nm-arm64" | grep -q "ARM aarch64"
file "$STAGE_DIR/bin/nm-arm64" | grep -qi "statically linked"
file "$STAGE_DIR/bin/lkmloader-arm64" | grep -q "ARM aarch64"
file "$STAGE_DIR/bin/lkmloader-arm64" | grep -qi "statically linked"

# Compact locale JSONs losslessly (no external JS bundler needed)
if [ -d "$STAGE_DIR/webroot/locales" ]; then
  python3 - "$STAGE_DIR/webroot/locales" <<'PYEOF'
import glob, json, os, sys
for p in sorted(glob.glob(os.path.join(sys.argv[1], "*.json"))):
    with open(p, encoding="utf-8") as f:
        data = json.load(f)
    with open(p, "w", encoding="utf-8") as f:
        json.dump(data, f, separators=(",", ":"), ensure_ascii=False)
PYEOF
fi

SHORT_HASH=$(git -C "$NOMOUNT_DIR" rev-parse --short HEAD)
COMMIT_COUNT=$(git -C "$NOMOUNT_DIR" rev-list --count HEAD)
NAME=$(sed -n 's/^name=//p' "$STAGE_DIR/module.prop" | tr -d '\r ')
BASE_VERSION=$(sed -n 's/^version=//p' "$STAGE_DIR/module.prop" | tr -d '\r ')
NOMOUNT_BRANCH="${NOMOUNT_BRANCH:-dev}"

sed -i "s/^versionCode=.*/versionCode=${COMMIT_COUNT}/" "$STAGE_DIR/module.prop"
sed -i "s/^version=\(.*\)/version=\1 (${COMMIT_COUNT}-${SHORT_HASH}-${NOMOUNT_BRANCH})/" "$STAGE_DIR/module.prop"

echo "=== Generated module.prop ==="
cat "$STAGE_DIR/module.prop"

ZIP_NAME="${NAME}-${BASE_VERSION}-${NOMOUNT_BRANCH}-${SHORT_HASH}-${COMMIT_COUNT}-arm64.zip"
mkdir -p "$OUT_DIR"
OUT_ZIP="${OUT_DIR}/${ZIP_NAME}"
rm -f "$OUT_ZIP"

(cd "$STAGE_DIR" && zip -qr9 "$OUT_ZIP" .)

# Sanity-check ZIP layout
unzip -l "$OUT_ZIP" | grep -qE '[[:space:]]module\.prop$'
unzip -l "$OUT_ZIP" | grep -qE '[[:space:]]customize\.sh$'
unzip -l "$OUT_ZIP" | grep -qE '[[:space:]]bin/nm-arm64$'
unzip -l "$OUT_ZIP" | grep -qE '[[:space:]]bin/lkmloader-arm64$'
unzip -l "$OUT_ZIP" | grep -qE '[[:space:]]lkm/\.keep$'
unzip -l "$OUT_ZIP" | grep -qE '[[:space:]]webroot/index\.html$'

ls -lh "$OUT_ZIP"

if [ -n "${GITHUB_ENV:-}" ]; then
  {
    echo "NOMOUNT_ZIP_NAME=${ZIP_NAME}"
    echo "NOMOUNT_SHORT_SHA=${SHORT_HASH}"
    echo "NOMOUNT_COMMIT_COUNT=${COMMIT_COUNT}"
  } >> "$GITHUB_ENV"
fi

echo "=== Built matching NoMount metamodule: ${ZIP_NAME} ==="
