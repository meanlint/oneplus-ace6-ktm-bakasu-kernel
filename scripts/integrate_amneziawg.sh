#!/usr/bin/env bash
set -euo pipefail

# Integrate AmneziaWG in-tree alongside built-in WireGuard (CONFIG_WIREGUARD=y)
# without linker symbol collisions or SLUB sysfs slab/workqueue name conflicts.

KERNEL_DIR="${1:?Usage: integrate_amneziawg.sh <kernel_dir> <amneziawg_repo_dir>}"
AWG_DIR="${2:?}"

SRC_DIR="${AWG_DIR}/src"
DEST_DIR="${KERNEL_DIR}/drivers/net/amneziawg"

if [ ! -d "$SRC_DIR" ]; then
  echo "ERROR: AmneziaWG src directory not found: ${SRC_DIR}" >&2
  exit 1
fi

rm -rf "$DEST_DIR"
mkdir -p "$DEST_DIR"
cp -a "$SRC_DIR"/. "$DEST_DIR"/
rm -rf "$DEST_DIR/tests" "$DEST_DIR/dkms.conf" "$DEST_DIR/Makefile"

# Clean arm32-only Kconfig dependency and set default n (explicitly enabled via scripts/config)
sed -i '/^[[:space:]]*select VFP$/d' "$DEST_DIR/Kconfig"
sed -i 's/^[[:space:]]*default m$/\tdefault n/' "$DEST_DIR/Kconfig"

# Ensure O=out in-tree builds resolve $(kbuild-dir) relative to $(srctree)
sed -i 's|^[[:space:]]*kbuild-dir := \$(src)$|\tkbuild-dir := $(if $(filter /%,$(src)),$(src),$(srctree)/$(src))|' "$DEST_DIR/Kbuild"

# Namespace internal C symbols, slab cache structs, and workqueue names so
# CONFIG_AMNEZIAWG=y coexists cleanly with CONFIG_WIREGUARD=y in vmlinux.
python3 - "$DEST_DIR" <<'PYEOF'
import os, re, sys

dest = sys.argv[1]
target_files = []
for root, dirs, files in os.walk(dest):
    for fn in files:
        if fn.endswith((".c", ".h")):
            target_files.append(os.path.join(root, fn))

replacements = [
    (re.compile(r'\bwg_'), 'awg_'),
    (re.compile(r'\ballowedips_node\b'), 'awg_allowedips_node'),
    (re.compile(r'\bratelimiter_entry\b'), 'awg_ratelimiter_entry'),
    (re.compile(r'"wg-kex-%s"'), '"awg-kex-%s"'),
    (re.compile(r'"wg-crypt-%s"'), '"awg-crypt-%s"'),
]

for path in sorted(target_files):
    with open(path, 'r', encoding='utf-8') as f:
        orig = f.read()
    updated = orig
    for pat, repl in replacements:
        updated = pat.sub(repl, updated)
    if updated != orig:
        with open(path, 'w', encoding='utf-8') as f:
            f.write(updated)

print(f"Namespaced AmneziaWG symbols across {len(target_files)} source/header files.")
PYEOF

# Wire into drivers/net/Kconfig and drivers/net/Makefile
if ! grep -q 'drivers/net/amneziawg/Kconfig' "${KERNEL_DIR}/drivers/net/Kconfig"; then
  sed -i 's|^source "drivers/net/wireguard/Kconfig"|source "drivers/net/wireguard/Kconfig"\nsource "drivers/net/amneziawg/Kconfig"|' "${KERNEL_DIR}/drivers/net/Kconfig"
  if ! grep -q 'drivers/net/amneziawg/Kconfig' "${KERNEL_DIR}/drivers/net/Kconfig"; then
    sed -i '$i source "drivers/net/amneziawg/Kconfig"' "${KERNEL_DIR}/drivers/net/Kconfig"
  fi
fi

if ! grep -q 'CONFIG_AMNEZIAWG' "${KERNEL_DIR}/drivers/net/Makefile"; then
  printf '\nobj-$(CONFIG_AMNEZIAWG) += amneziawg/\n' >> "${KERNEL_DIR}/drivers/net/Makefile"
fi

echo "=== Integrated AmneziaWG in-tree at drivers/net/amneziawg ==="
