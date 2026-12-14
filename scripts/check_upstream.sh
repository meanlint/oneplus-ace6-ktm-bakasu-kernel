#!/usr/bin/env bash
set -euo pipefail

KERNEL_COMMIT="${KERNEL_COMMIT:-2d6daf0b052473a3967e57b2ac3de170656fefe9}"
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

fetch_wildkernels_tree() {
  local out_file="$1"
  local attempt
  for attempt in 1 2 3; do
    if [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] && command -v gh >/dev/null 2>&1; then
      if gh api "repos/WildKernels/kernel_patches/git/trees/main?recursive=1" > "$out_file" 2>/dev/null && [ -s "$out_file" ]; then
        return 0
      fi
    else
      if curl -fsSL --retry 2 "https://api.github.com/repos/WildKernels/kernel_patches/git/trees/main?recursive=1" > "$out_file" 2>/dev/null && [ -s "$out_file" ]; then
        return 0
      fi
    fi
    sleep 3
  done
  echo "ERROR: Failed to fetch WildKernels/kernel_patches git tree" >&2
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

echo "=== Resolving upstream component commits ==="
BAKASU_KERNEL_SHA=$(github_path_sha "Baka-SU/BakaSU" "kernel" "$BAKASU_REF")
assert_sha "BakaSU (kernel/)" "$BAKASU_KERNEL_SHA"

SUSFS_SHA=$(git_ref_sha "https://gitlab.com/simonpunk/susfs4ksu.git" "refs/heads/${SUSFS_BRANCH}")
assert_sha "SuSFS (${SUSFS_BRANCH})" "$SUSFS_SHA"

NOMOUNT_KERNEL_SHA=$(github_path_sha "maxsteeel/nomount" "kernel" "$NOMOUNT_BRANCH")
assert_sha "NoMount (kernel/)" "$NOMOUNT_KERNEL_SHA"

BBG_SHA=$(git_ref_sha "https://github.com/vc-teahouse/Baseband-guard.git" "HEAD")
assert_sha "Baseband Guard" "$BBG_SHA"

NTSYNC_SHA=$(github_path_sha "WildKernels/kernel_patches" "common/ntsync")
assert_sha "NTSync (WildKernels/kernel_patches)" "$NTSYNC_SHA"

DROIDSPACES_KABI_SHA=$(github_path_sha "ravindu644/Droidspaces-OSS" "Documentation/resources/kernel-patches/GKI/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch")
assert_sha "Droidspaces SYSVIPC KABI patch" "$DROIDSPACES_KABI_SHA"

AMNEZIAWG_SHA=$(github_path_sha "amnezia-vpn/amneziawg-linux-kernel-module" "src")
assert_sha "AmneziaWG (src/)" "$AMNEZIAWG_SHA"

WILD_TREE_JSON=$(mktemp)
PREV_STATE_FILE=$(mktemp)
trap 'rm -f "$PREV_STATE_FILE" "$WILD_TREE_JSON"' EXIT

fetch_wildkernels_tree "$WILD_TREE_JSON"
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

cat > "$OUT_STATE_FILE" <<EOF
KERNEL_COMMIT=${KERNEL_COMMIT}
BAKASU_KERNEL_SHA=${BAKASU_KERNEL_SHA}
SUSFS_SHA=${SUSFS_SHA}
NOMOUNT_KERNEL_SHA=${NOMOUNT_KERNEL_SHA}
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
  compare_component "SUSFS_SHA" "SuSFS (\`${SUSFS_BRANCH}\`)" "$SUSFS_SHA" "https://gitlab.com/simonpunk/susfs4ksu/-/compare"
  compare_component "NOMOUNT_KERNEL_SHA" "NoMount (\`kernel/\`)" "$NOMOUNT_KERNEL_SHA" "https://github.com/maxsteeel/nomount/compare"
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

# On scheduled runs, also check if LineageOS kernel tree has new commits (notify via Issue only, never auto-bump base commit)
if [ "$EVENT_NAME" = "schedule" ] && [ -n "${GITHUB_REPOSITORY:-}" ] && command -v gh >/dev/null 2>&1; then
  {
    UPSTREAM_KERNEL_SHA=$(git_ref_sha "https://github.com/LineageOS/android_kernel_oneplus_sm8750.git" "refs/heads/lineage-24.0")
    if [ "$UPSTREAM_KERNEL_SHA" != "$KERNEL_COMMIT" ]; then
      echo "=== LineageOS sm8750 has newer commit: ${UPSTREAM_KERNEL_SHA} (pinned: ${KERNEL_COMMIT}) ==="
      ISSUE_TITLE="[Upstream] LineageOS sm8750 (lineage-24.0) 内核源码有新提交"
      ISSUE_BODY=$(cat <<EOF
检测到上游 \`LineageOS/android_kernel_oneplus_sm8750\`（\`lineage-24.0\`）已有新提交，为避免破坏当前手机 \`/vendor_dlkm\` 的 \`vermagic\` 与 KABI 兼容，**自动编译不会擅自切换内核基线**。

- **当前锁定基线**：\`${KERNEL_COMMIT}\`
- **上游最新提交**：\`${UPSTREAM_KERNEL_SHA}\`
- **变更对比**：https://github.com/LineageOS/android_kernel_oneplus_sm8750/compare/${KERNEL_COMMIT:0:12}...${UPSTREAM_KERNEL_SHA:0:12}

### 手机升级对应 ROM 后的同步步骤
1. 在新 ROM 上导出配置与版本：
   \`\`\`sh
   su -c 'zcat /proc/config.gz > /sdcard/Download/new_defconfig'
   uname -r
   \`\`\`
2. 更新 \`configs/ktm_6.6.144_base_defconfig\`（如有需要）；
3. 更新 \`.github/workflows/build.yml\` 中的默认 \`kernel_commit\`（\`localversion\` 留空将自动生成规范 GKI 版本串 \`-android15-8-g<12位commit>\`，如需兼容旧 ROM 可手动覆盖）。
EOF
)
      EXISTING_JSON=$(gh issue list --repo "$GITHUB_REPOSITORY" --state open --search "in:title \"${ISSUE_TITLE}\"" --json number,title,body --limit 5)
      EXISTING_NUM=$(printf '%s' "$EXISTING_JSON" | python3 -c "import sys, json; title=sys.argv[1]; items=[x for x in json.load(sys.stdin) if x['title']==title]; print(items[0]['number'] if items else '')" "$ISSUE_TITLE")
      EXISTING_BODY=$(printf '%s' "$EXISTING_JSON" | python3 -c "import sys, json; title=sys.argv[1]; items=[x for x in json.load(sys.stdin) if x['title']==title]; print(items[0]['body'] if items else '')" "$ISSUE_TITLE")
      if [ -n "$EXISTING_NUM" ]; then
        if ! printf '%s' "$EXISTING_BODY" | grep -qF "$UPSTREAM_KERNEL_SHA"; then
          gh issue edit "$EXISTING_NUM" --repo "$GITHUB_REPOSITORY" --body "$ISSUE_BODY"
          echo "Updated tracking issue #${EXISTING_NUM}"
        else
          echo "Tracking issue #${EXISTING_NUM} already up-to-date for ${UPSTREAM_KERNEL_SHA}"
        fi
      else
        gh issue create --repo "$GITHUB_REPOSITORY" --title "$ISSUE_TITLE" --body "$ISSUE_BODY"
        echo "Created LineageOS upstream tracking issue"
      fi
    else
      echo "=== LineageOS sm8750 is still at pinned commit ${KERNEL_COMMIT} ==="
    fi
  } || echo "::warning::Failed to check or update LineageOS upstream tracking issue (non-fatal)"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  STATE_B64=$(base64 -w0 "$OUT_STATE_FILE")
  CHANGES_B64=$(base64 -w0 "$OUT_CHANGES_FILE")
  {
    echo "should_build=${SHOULD_BUILD}"
    echo "has_changes=${HAS_CHANGES}"
    echo "prev_release_tag=${PREV_RELEASE_TAG}"
    echo "upstream_state_b64=${STATE_B64}"
    echo "changes_md_b64=${CHANGES_B64}"
  } >> "$GITHUB_OUTPUT"
fi
