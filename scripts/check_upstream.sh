#!/usr/bin/env bash
set -euo pipefail

KERNEL_COMMIT_INPUT="${KERNEL_COMMIT:-}"
KERNEL_BRANCH="${KERNEL_BRANCH:-lineage-24.0}"
BAKASU_REF="${BAKASU_REF:-main}"
SUSFS_BRANCH="${SUSFS_BRANCH:-gki-android15-6.6}"
NOMOUNT_BRANCH="${NOMOUNT_BRANCH:-dev}"
EVENT_NAME="${EVENT_NAME:-manual}"
OUT_STATE_FILE="${OUT_STATE_FILE:-upstream-state.env}"
OUT_CHANGES_FILE="${OUT_CHANGES_FILE:-upstream-changes.md}"

assert_sha() {
  local name="$1"
  local sha="$2"
  if [[ ! "$sha" =~ ^[0-9a-f]{40}$ ]]; then
    echo "ERROR: Invalid commit SHA for ${name}: '${sha}'" >&2
    exit 1
  fi
}

git_ref_sha() {
  local url="$1"
  local ref="$2"
  local sha=""
  local attempt
  for attempt in 1 2 3; do
    sha=$(git ls-remote "$url" "$ref" 2>/dev/null | awk 'NR==1{print $1}' || true)
    if [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
      echo "$sha"
      return 0
    fi
    sleep 3
  done
  echo "ERROR: Failed to resolve ${url} (${ref})" >&2
  return 1
}

github_path_sha() {
  local repo="$1"
  local path="$2"
  local sha_ref="${3:-}"
  local query="path=${path}&per_page=1"
  if [ -n "$sha_ref" ]; then
    query="sha=${sha_ref}&${query}"
  fi

  local sha=""
  local attempt
  for attempt in 1 2 3; do
    if [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] && command -v gh >/dev/null 2>&1; then
      sha=$(gh api "repos/${repo}/commits?${query}" --jq '.[0].sha // empty' 2>/dev/null || true)
    else
      sha=$(curl -fsSL --retry 2 "https://api.github.com/repos/${repo}/commits?${query}" 2>/dev/null \
        | python3 -c "import sys, json; data = json.load(sys.stdin); print(data[0]['sha'] if data else '')" 2>/dev/null || true)
    fi
    if [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
      echo "$sha"
      return 0
    fi
    sleep 3
  done
  echo "ERROR: Failed to query GitHub commit SHA for ${repo} (path=${path}, ref=${sha_ref:-default})" >&2
  return 1
}

read_state_val() {
  local file="$1"
  local key="$2"
  if [ -f "$file" ]; then
    grep -E "^${key}=[0-9a-f]{40}$" "$file" | head -n1 | cut -d= -f2 || true
  fi
}

fetch_repo_tree() {
  local repo="$1"
  local out_file="$2"
  local attempt
  for attempt in 1 2 3; do
    if [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] && command -v gh >/dev/null 2>&1; then
      if gh api "repos/${repo}/git/trees/main?recursive=1" > "$out_file" 2>/dev/null && [ -s "$out_file" ]; then
        return 0
      fi
    else
      if curl -fsSL --retry 2 "https://api.github.com/repos/${repo}/git/trees/main?recursive=1" > "$out_file" 2>/dev/null && [ -s "$out_file" ]; then
        return 0
      fi
    fi
    sleep 3
  done
  echo "ERROR: Failed to fetch ${repo} git tree" >&2
  return 1
}

wild_blob_sha() {
  local tree_json="$1"
  local path="$2"
  python3 - "$tree_json" "$path" <<'PYEOF'
import json, sys
tree = json.load(open(sys.argv[1])).get("tree", [])
target = sys.argv[2]
for item in tree:
    if item.get("type") == "blob" and item.get("path") == target:
        print(item["sha"])
        sys.exit(0)
sys.exit(1)
PYEOF
}

echo "=== Resolving upstream kernel and component commits ==="
if [ -z "$KERNEL_COMMIT_INPUT" ] || [ "$KERNEL_COMMIT_INPUT" = "auto" ] || [ "$KERNEL_COMMIT_INPUT" = "latest" ]; then
  KERNEL_COMMIT=$(git_ref_sha "https://github.com/LineageOS/android_kernel_oneplus_sm8750.git" "refs/heads/${KERNEL_BRANCH}")
else
  KERNEL_COMMIT="$KERNEL_COMMIT_INPUT"
fi
assert_sha "LineageOS sm8750 (${KERNEL_BRANCH})" "$KERNEL_COMMIT"

BAKASU_KERNEL_SHA=$(github_path_sha "Baka-SU/BakaSU" "kernel" "$BAKASU_REF")
assert_sha "BakaSU (kernel/)" "$BAKASU_KERNEL_SHA"

BAKASU_MANAGER_RUN_ID=""
BAKASU_MANAGER_SHA=""
BAKASU_RUNS_JSON=""
if [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] && command -v gh >/dev/null 2>&1; then
  BAKASU_RUNS_JSON=$(gh api "repos/Baka-SU/BakaSU/actions/workflows/build-manager.yml/runs?branch=${BAKASU_REF}&status=success&per_page=10" 2>/dev/null || true)
else
  BAKASU_RUNS_JSON=$(curl -fsSL --retry 2 "https://api.github.com/repos/Baka-SU/BakaSU/actions/workflows/build-manager.yml/runs?branch=${BAKASU_REF}&status=success&per_page=10" 2>/dev/null || true)
fi
if [ -n "$BAKASU_RUNS_JSON" ]; then
  read -r BAKASU_MANAGER_RUN_ID BAKASU_MANAGER_SHA < <(printf '%s' "$BAKASU_RUNS_JSON" | python3 -c '
import json, sys
for r in json.load(sys.stdin).get("workflow_runs", []):
    if r.get("conclusion") == "success":
        print(r["id"], r.get("head_sha", ""))
        break
' 2>/dev/null || true)
fi
if [[ ! "$BAKASU_MANAGER_SHA" =~ ^[0-9a-f]{40}$ ]]; then
  BAKASU_MANAGER_SHA=$(github_path_sha "Baka-SU/BakaSU" "manager" "$BAKASU_REF")
fi
assert_sha "BakaSU Manager" "$BAKASU_MANAGER_SHA"

SUSFS_SHA=$(git_ref_sha "https://gitlab.com/simonpunk/susfs4ksu.git" "refs/heads/${SUSFS_BRANCH}")
assert_sha "SuSFS (${SUSFS_BRANCH})" "$SUSFS_SHA"

NOMOUNT_COMMIT=$(git_ref_sha "https://github.com/maxsteeel/nomount.git" "refs/heads/${NOMOUNT_BRANCH}")
assert_sha "NoMount (${NOMOUNT_BRANCH})" "$NOMOUNT_COMMIT"

NOMOUNT_KERNEL_SHA=$(github_path_sha "maxsteeel/nomount" "kernel" "$NOMOUNT_BRANCH")
assert_sha "NoMount (kernel/)" "$NOMOUNT_KERNEL_SHA"

NOMOUNT_USERSPACE_SHA=$(github_path_sha "maxsteeel/nomount" "userspace" "$NOMOUNT_BRANCH")
assert_sha "NoMount (userspace/)" "$NOMOUNT_USERSPACE_SHA"

NOMOUNT_MODULE_SHA=$(github_path_sha "maxsteeel/nomount" "module" "$NOMOUNT_BRANCH")
assert_sha "NoMount (module/)" "$NOMOUNT_MODULE_SHA"

BBG_SHA=$(git_ref_sha "https://github.com/vc-teahouse/Baseband-guard.git" "HEAD")
assert_sha "Baseband Guard" "$BBG_SHA"

NTSYNC_SHA=$(github_path_sha "WildKernels/kernel_patches" "common/ntsync")
assert_sha "NTSync (WildKernels/kernel_patches)" "$NTSYNC_SHA"

DROIDSPACES_KABI_SHA=$(github_path_sha "ravindu644/Droidspaces-OSS" "Documentation/resources/kernel-patches/GKI/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch")
assert_sha "Droidspaces SYSVIPC KABI patch" "$DROIDSPACES_KABI_SHA"

AMNEZIAWG_SHA=$(github_path_sha "amnezia-vpn/amneziawg-linux-kernel-module" "src")
assert_sha "AmneziaWG (src/)" "$AMNEZIAWG_SHA"

WILD_TREE_JSON=$(mktemp)
BOUTEILLE_TREE_JSON=$(mktemp)
PREV_STATE_FILE=$(mktemp)
trap 'rm -f "$PREV_STATE_FILE" "$WILD_TREE_JSON" "$BOUTEILLE_TREE_JSON"' EXIT

fetch_repo_tree "WildKernels/kernel_patches" "$WILD_TREE_JSON"
fetch_repo_tree "Bouteillepleine/kernel_patches" "$BOUTEILLE_TREE_JSON"
WILD_UNICODE_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/unicode_bypass_fix_6.1+.patch")
assert_sha "WildKernels unicode_bypass_fix_6.1+.patch" "$WILD_UNICODE_BLOB"

WILD_HIDE_ADB_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/hide_adb_jdwp_sockets.patch")
assert_sha "WildKernels hide_adb_jdwp_sockets.patch" "$WILD_HIDE_ADB_BLOB"

WILD_FAKE_CONFIG_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/fake_config.patch")
assert_sha "WildKernels fake_config.patch" "$WILD_FAKE_CONFIG_BLOB"

WILD_USERNS_GUARD_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/droidspaces/0001-Guard-USER_NS-for-non-root-users.patch")
assert_sha "WildKernels 0001-Guard-USER_NS-for-non-root-users.patch" "$WILD_USERNS_GUARD_BLOB"

WILD_S2IDLE_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/avoid_extra_s2idle_wake_attempts.patch")
assert_sha "WildKernels avoid_extra_s2idle_wake_attempts.patch" "$WILD_S2IDLE_BLOB"

WILD_ALARMTIMER_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/minimise_wakeup_time.patch")
assert_sha "WildKernels minimise_wakeup_time.patch" "$WILD_ALARMTIMER_BLOB"

WILD_FREEZER_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/reduce_freeze_timeout.patch")
assert_sha "WildKernels reduce_freeze_timeout.patch" "$WILD_FREEZER_BLOB"

WILD_CLEAR_PAGE_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/clear_page_16bytes_align.patch")
assert_sha "WildKernels clear_page_16bytes_align.patch" "$WILD_CLEAR_PAGE_BLOB"

WILD_F2FS_CONG_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/f2fs_reduce_congestion.patch")
assert_sha "WildKernels f2fs_reduce_congestion.patch" "$WILD_F2FS_CONG_BLOB"

WILD_F2FS_FSYNC_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/f2fs_enlarge_min_fsync_blocks.patch")
assert_sha "WildKernels f2fs_enlarge_min_fsync_blocks.patch" "$WILD_F2FS_FSYNC_BLOB"

WILD_F2FS_GC_BLOB=$(wild_blob_sha "$WILD_TREE_JSON" "common/reduce_gc_thread_sleep_time.patch")
assert_sha "WildKernels reduce_gc_thread_sleep_time.patch" "$WILD_F2FS_GC_BLOB"

BOUTEILLE_BBR3_BLOB=$(wild_blob_sha "$BOUTEILLE_TREE_JSON" "common/bbrv3/0001-net-tcp-backport-BBRv3-to-android15-6.6.patch")
assert_sha "Bouteillepleine BBRv3 6.6 patch" "$BOUTEILLE_BBR3_BLOB"

BOUTEILLE_BBR3_CTX_BLOB=$(wild_blob_sha "$BOUTEILLE_TREE_JSON" "common/bbrv3/0003-net-tcp-bbr3-own-the-private-ctx-per-socket-5.10-6.6.patch")
assert_sha "Bouteillepleine BBRv3 ctx ownership patch" "$BOUTEILLE_BBR3_CTX_BLOB"

BOUTEILLE_ADIOS_BLOB=$(wild_blob_sha "$BOUTEILLE_TREE_JSON" "experimental/adios_ioscheduler_6.6.patch")
assert_sha "Bouteillepleine ADIOS 6.6 patch" "$BOUTEILLE_ADIOS_BLOB"

BOUTEILLE_BORE_BLOB=$(wild_blob_sha "$BOUTEILLE_TREE_JSON" "experimental/bore_6.6.patch")
assert_sha "Bouteillepleine BORE 6.6 patch" "$BOUTEILLE_BORE_BLOB"

cat > "$OUT_STATE_FILE" <<EOF
KERNEL_COMMIT=${KERNEL_COMMIT}
BAKASU_KERNEL_SHA=${BAKASU_KERNEL_SHA}
BAKASU_MANAGER_SHA=${BAKASU_MANAGER_SHA}
SUSFS_SHA=${SUSFS_SHA}
NOMOUNT_KERNEL_SHA=${NOMOUNT_KERNEL_SHA}
NOMOUNT_USERSPACE_SHA=${NOMOUNT_USERSPACE_SHA}
NOMOUNT_MODULE_SHA=${NOMOUNT_MODULE_SHA}
BBG_SHA=${BBG_SHA}
NTSYNC_SHA=${NTSYNC_SHA}
DROIDSPACES_KABI_SHA=${DROIDSPACES_KABI_SHA}
AMNEZIAWG_SHA=${AMNEZIAWG_SHA}
WILD_UNICODE_BLOB=${WILD_UNICODE_BLOB}
WILD_HIDE_ADB_BLOB=${WILD_HIDE_ADB_BLOB}
WILD_FAKE_CONFIG_BLOB=${WILD_FAKE_CONFIG_BLOB}
WILD_USERNS_GUARD_BLOB=${WILD_USERNS_GUARD_BLOB}
WILD_S2IDLE_BLOB=${WILD_S2IDLE_BLOB}
WILD_ALARMTIMER_BLOB=${WILD_ALARMTIMER_BLOB}
WILD_FREEZER_BLOB=${WILD_FREEZER_BLOB}
WILD_CLEAR_PAGE_BLOB=${WILD_CLEAR_PAGE_BLOB}
WILD_F2FS_CONG_BLOB=${WILD_F2FS_CONG_BLOB}
WILD_F2FS_FSYNC_BLOB=${WILD_F2FS_FSYNC_BLOB}
WILD_F2FS_GC_BLOB=${WILD_F2FS_GC_BLOB}
BOUTEILLE_BBR3_BLOB=${BOUTEILLE_BBR3_BLOB}
BOUTEILLE_BBR3_CTX_BLOB=${BOUTEILLE_BBR3_CTX_BLOB}
BOUTEILLE_ADIOS_BLOB=${BOUTEILLE_ADIOS_BLOB}
BOUTEILLE_BORE_BLOB=${BOUTEILLE_BORE_BLOB}
EOF

echo "--- Current upstream state ---"
cat "$OUT_STATE_FILE"

HAS_PREV="false"
PREV_RELEASE_TAG=""

if [ -n "${GITHUB_REPOSITORY:-}" ] && command -v gh >/dev/null 2>&1; then
  ASSET_INFO=$(gh api "repos/${GITHUB_REPOSITORY}/releases?per_page=20" \
    --jq '[.[] | select(.draft == false) | {tag: .tag_name, asset_id: (.assets[] | select(.name == "upstream-state.env") | .id)}][0] | if . then "\(.tag)\t\(.asset_id)" else "" end' 2>/dev/null || true)
  if [ -n "$ASSET_INFO" ]; then
    PREV_RELEASE_TAG=$(printf '%s' "$ASSET_INFO" | cut -f1)
    ASSET_ID=$(printf '%s' "$ASSET_INFO" | cut -f2)
    echo "=== Found previous upstream-state.env in release ${PREV_RELEASE_TAG} (asset ${ASSET_ID}) ==="
    if gh api -H "Accept: application/octet-stream" "repos/${GITHUB_REPOSITORY}/releases/assets/${ASSET_ID}" > "$PREV_STATE_FILE" 2>/dev/null; then
      HAS_PREV="true"
    fi
  else
    echo "=== No previous upstream-state.env found in recent releases ==="
  fi
fi

: > "$OUT_CHANGES_FILE"
HAS_CHANGES="false"

compare_component() {
  local key="$1"
  local label="$2"
  local cur="$3"
  local compare_prefix="$4"
  local prev
  prev=$(read_state_val "$PREV_STATE_FILE" "$key")
  if [ "$prev" != "$cur" ]; then
    HAS_CHANGES="true"
    if [ -n "$prev" ]; then
      echo "- **${label}**: \`${prev:0:7}\` → \`${cur:0:7}\` ([diff](${compare_prefix}/${prev:0:12}...${cur:0:12}))" >> "$OUT_CHANGES_FILE"
    else
      echo "- **${label}**: \`${cur:0:7}\`" >> "$OUT_CHANGES_FILE"
    fi
  fi
}

compare_blob() {
  local key="$1"
  local label="$2"
  local cur="$3"
  local history_url="$4"
  local prev
  prev=$(read_state_val "$PREV_STATE_FILE" "$key")
  if [ "$prev" != "$cur" ]; then
    HAS_CHANGES="true"
    if [ -n "$prev" ]; then
      echo "- **${label}**: \`${prev:0:7}\` → \`${cur:0:7}\` ([history](${history_url}))" >> "$OUT_CHANGES_FILE"
    else
      echo "- **${label}**: \`${cur:0:7}\` ([history](${history_url}))" >> "$OUT_CHANGES_FILE"
    fi
  fi
}

if [ "$HAS_PREV" = "false" ]; then
  HAS_CHANGES="true"
  echo "- Initial upstream tracking baseline recorded" >> "$OUT_CHANGES_FILE"
else
  compare_component "KERNEL_COMMIT" "LineageOS Kernel" "$KERNEL_COMMIT" "https://github.com/LineageOS/android_kernel_oneplus_sm8750/compare"
  compare_component "BAKASU_KERNEL_SHA" "BakaSU (\`kernel/\`)" "$BAKASU_KERNEL_SHA" "https://github.com/Baka-SU/BakaSU/compare"
  compare_component "BAKASU_MANAGER_SHA" "BakaSU Manager" "$BAKASU_MANAGER_SHA" "https://github.com/Baka-SU/BakaSU/compare"
  compare_component "SUSFS_SHA" "SuSFS (\`${SUSFS_BRANCH}\`)" "$SUSFS_SHA" "https://gitlab.com/simonpunk/susfs4ksu/-/compare"
  compare_component "NOMOUNT_KERNEL_SHA" "NoMount (\`kernel/\`)" "$NOMOUNT_KERNEL_SHA" "https://github.com/maxsteeel/nomount/compare"
  compare_component "NOMOUNT_USERSPACE_SHA" "NoMount (\`userspace/\`)" "$NOMOUNT_USERSPACE_SHA" "https://github.com/maxsteeel/nomount/compare"
  compare_component "NOMOUNT_MODULE_SHA" "NoMount (\`module/\`)" "$NOMOUNT_MODULE_SHA" "https://github.com/maxsteeel/nomount/compare"
  compare_component "BBG_SHA" "Baseband Guard" "$BBG_SHA" "https://github.com/vc-teahouse/Baseband-guard/compare"
  compare_component "NTSYNC_SHA" "NTSync (\`common/ntsync\`)" "$NTSYNC_SHA" "https://github.com/WildKernels/kernel_patches/compare"
  compare_component "DROIDSPACES_KABI_SHA" "Droidspaces SYSVIPC KABI" "$DROIDSPACES_KABI_SHA" "https://github.com/ravindu644/Droidspaces-OSS/compare"
  compare_component "AMNEZIAWG_SHA" "AmneziaWG (\`src/\`)" "$AMNEZIAWG_SHA" "https://github.com/amnezia-vpn/amneziawg-linux-kernel-module/compare"
  compare_blob "WILD_UNICODE_BLOB" "WildKernels \`unicode_bypass_fix_6.1+.patch\`" "$WILD_UNICODE_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/unicode_bypass_fix_6.1+.patch"
  compare_blob "WILD_HIDE_ADB_BLOB" "WildKernels \`hide_adb_jdwp_sockets.patch\`" "$WILD_HIDE_ADB_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/hide_adb_jdwp_sockets.patch"
  compare_blob "WILD_FAKE_CONFIG_BLOB" "WildKernels \`fake_config.patch\`" "$WILD_FAKE_CONFIG_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/fake_config.patch"
  compare_blob "WILD_USERNS_GUARD_BLOB" "WildKernels \`0001-Guard-USER_NS-for-non-root-users.patch\`" "$WILD_USERNS_GUARD_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/droidspaces/0001-Guard-USER_NS-for-non-root-users.patch"
  compare_blob "WILD_S2IDLE_BLOB" "WildKernels \`avoid_extra_s2idle_wake_attempts.patch\`" "$WILD_S2IDLE_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/avoid_extra_s2idle_wake_attempts.patch"
  compare_blob "WILD_ALARMTIMER_BLOB" "WildKernels \`minimise_wakeup_time.patch\`" "$WILD_ALARMTIMER_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/minimise_wakeup_time.patch"
  compare_blob "WILD_FREEZER_BLOB" "WildKernels \`reduce_freeze_timeout.patch\`" "$WILD_FREEZER_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/reduce_freeze_timeout.patch"
  compare_blob "WILD_CLEAR_PAGE_BLOB" "WildKernels \`clear_page_16bytes_align.patch\`" "$WILD_CLEAR_PAGE_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/clear_page_16bytes_align.patch"
  compare_blob "WILD_F2FS_CONG_BLOB" "WildKernels \`f2fs_reduce_congestion.patch\`" "$WILD_F2FS_CONG_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/f2fs_reduce_congestion.patch"
  compare_blob "WILD_F2FS_FSYNC_BLOB" "WildKernels \`f2fs_enlarge_min_fsync_blocks.patch\`" "$WILD_F2FS_FSYNC_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/f2fs_enlarge_min_fsync_blocks.patch"
  compare_blob "WILD_F2FS_GC_BLOB" "WildKernels \`reduce_gc_thread_sleep_time.patch\`" "$WILD_F2FS_GC_BLOB" "https://github.com/WildKernels/kernel_patches/commits/main/common/reduce_gc_thread_sleep_time.patch"
  compare_blob "BOUTEILLE_BBR3_BLOB" "BBRv3 \`android15-6.6\` patch" "$BOUTEILLE_BBR3_BLOB" "https://github.com/Bouteillepleine/kernel_patches/commits/main/common/bbrv3/0001-net-tcp-backport-BBRv3-to-android15-6.6.patch"
  compare_blob "BOUTEILLE_BBR3_CTX_BLOB" "BBRv3 per-socket ctx ownership patch" "$BOUTEILLE_BBR3_CTX_BLOB" "https://github.com/Bouteillepleine/kernel_patches/commits/main/common/bbrv3/0003-net-tcp-bbr3-own-the-private-ctx-per-socket-5.10-6.6.patch"
  compare_blob "BOUTEILLE_ADIOS_BLOB" "ADIOS I/O scheduler \`6.6\` patch" "$BOUTEILLE_ADIOS_BLOB" "https://github.com/Bouteillepleine/kernel_patches/commits/main/experimental/adios_ioscheduler_6.6.patch"
  compare_blob "BOUTEILLE_BORE_BLOB" "BORE 5.9.6 \`6.6\` patch" "$BOUTEILLE_BORE_BLOB" "https://github.com/Bouteillepleine/kernel_patches/commits/main/experimental/bore_6.6.patch"
fi

if [ "$EVENT_NAME" = "schedule" ]; then
  SHOULD_BUILD="$HAS_CHANGES"
else
  SHOULD_BUILD="true"
fi

echo "=== Summary: event=${EVENT_NAME}, has_changes=${HAS_CHANGES}, should_build=${SHOULD_BUILD} ==="
if [ -s "$OUT_CHANGES_FILE" ]; then
  echo "--- Upstream changes ---"
  cat "$OUT_CHANGES_FILE"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  STATE_B64=$(base64 -w0 "$OUT_STATE_FILE")
  CHANGES_B64=$(base64 -w0 "$OUT_CHANGES_FILE")
  {
    echo "should_build=${SHOULD_BUILD}"
    echo "has_changes=${HAS_CHANGES}"
    echo "resolved_kernel_commit=${KERNEL_COMMIT}"
    echo "resolved_nomount_commit=${NOMOUNT_COMMIT}"
    echo "resolved_bakasu_manager_run_id=${BAKASU_MANAGER_RUN_ID}"
    echo "prev_release_tag=${PREV_RELEASE_TAG}"
    echo "upstream_state_b64=${STATE_B64}"
    echo "changes_md_b64=${CHANGES_B64}"
  } >> "$GITHUB_OUTPUT"
fi
