#!/usr/bin/env bash
set -euo pipefail

# Fetch the officially signed arm64-v8a BakaSU Manager APK matching BAKASU_REF
# from Baka-SU/BakaSU's official CI build-manager workflow (falling back to the
# latest official GitHub Release), and cryptographically verify its APK Signature
# Scheme v2 digest, signature, and signing certificate against manager_sign.h.

OUT_DIR="${1:?Usage: fetch_bakasu_manager.sh <output_dir> [manager_sign_h]}"
MANAGER_SIGN_H="${2:-}"

BAKASU_REPO="${BAKASU_REPO:-Baka-SU/BakaSU}"
BAKASU_REF="${BAKASU_REF:-main}"
BAKASU_MANAGER_RUN_ID="${BAKASU_MANAGER_RUN_ID:-}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

gh_json() {
  local endpoint="$1"
  if [ -n "${GH_TOKEN:-${GITHUB_TOKEN:-}}" ] && command -v gh >/dev/null 2>&1; then
    gh api "$endpoint" 2>/dev/null
  else
    curl -fsSL --retry 2 "https://api.github.com/${endpoint}" 2>/dev/null
  fi
}

# Parse expected official BakaSU certificate size & SHA-256 directly from kernel source
EXPECTED_SIZE="0x377"
EXPECTED_HASH="d3469712b6214462764a1d8d3e5cbe1d6819a0b629791b9f4101867821f1df64"
if [ -n "$MANAGER_SIGN_H" ] && [ -f "$MANAGER_SIGN_H" ]; then
  PARSED_SIZE=$(awk '/#define[[:space:]]+EXPECTED_SIZE_BAKASU[[:space:]]+/{print $3; exit}' "$MANAGER_SIGN_H" || true)
  PARSED_HASH=$(awk -F'"' '/#define[[:space:]]+EXPECTED_HASH_BAKASU[[:space:]]+/{print $2; exit}' "$MANAGER_SIGN_H" || true)
  [ -n "$PARSED_SIZE" ] && EXPECTED_SIZE="$PARSED_SIZE"
  [ -n "$PARSED_HASH" ] && EXPECTED_HASH="$PARSED_HASH"
fi
echo "Expected BakaSU official cert: size=${EXPECTED_SIZE}, sha256=${EXPECTED_HASH}"

APK_SRC=""
APK_NAME=""
MANAGER_SOURCE=""
MANAGER_SHA=""

# 1) Primary: latest successful official build-manager.yml artifact for BAKASU_REF
if [ -z "$BAKASU_MANAGER_RUN_ID" ]; then
  RUNS_JSON=$(gh_json "repos/${BAKASU_REPO}/actions/workflows/build-manager.yml/runs?branch=${BAKASU_REF}&status=success&per_page=10" || true)
  if [ -n "$RUNS_JSON" ]; then
    read -r BAKASU_MANAGER_RUN_ID MANAGER_SHA < <(printf '%s' "$RUNS_JSON" | python3 -c '
import json, sys
runs = json.load(sys.stdin).get("workflow_runs", [])
for r in runs:
    if r.get("conclusion") == "success":
        print(r["id"], r.get("head_sha", ""))
        break
' || true)
  fi
fi

if [ -n "$BAKASU_MANAGER_RUN_ID" ]; then
  if [ -z "$MANAGER_SHA" ]; then
    MANAGER_SHA=$(gh_json "repos/${BAKASU_REPO}/actions/runs/${BAKASU_MANAGER_RUN_ID}" \
      | python3 -c 'import json, sys; print(json.load(sys.stdin).get("head_sha", ""))' 2>/dev/null || true)
  fi
  echo "=== Fetching official BakaSU Manager-release from CI run ${BAKASU_MANAGER_RUN_ID} (${MANAGER_SHA:0:10}) ==="
  MGR_ZIP="${TMP_DIR}/Manager-release.zip"
  if curl -fLSs --retry 3 --connect-timeout 20 --max-time 180 \
      "https://nightly.link/${BAKASU_REPO}/actions/runs/${BAKASU_MANAGER_RUN_ID}/Manager-release.zip" \
      -o "$MGR_ZIP"; then
    ENTRY=$(unzip -Z1 "$MGR_ZIP" 2>/dev/null | grep -E 'arm64-v8a-release\.apk$' | head -n1 || true)
    if [ -n "$ENTRY" ]; then
      unzip -q "$MGR_ZIP" "$ENTRY" -d "$TMP_DIR"
      APK_SRC="${TMP_DIR}/${ENTRY}"
      APK_NAME="$(basename "$ENTRY")"
      MANAGER_SOURCE="CI run ${BAKASU_MANAGER_RUN_ID} (${BAKASU_REF}${MANAGER_SHA:+ @ ${MANAGER_SHA:0:8}})"
    else
      echo "::warning::Manager-release.zip from run ${BAKASU_MANAGER_RUN_ID} did not contain an arm64-v8a-release.apk; trying Release fallback."
    fi
  else
    echo "::warning::Failed to download Manager-release.zip via nightly.link for run ${BAKASU_MANAGER_RUN_ID}; trying Release fallback."
  fi
fi

# 2) Fallback: official GitHub Releases
if [ -z "$APK_SRC" ] || [ ! -f "$APK_SRC" ]; then
  echo "=== Falling back to official ${BAKASU_REPO} GitHub Releases ==="
  REL_JSON=$(gh_json "repos/${BAKASU_REPO}/releases?per_page=10")
  read -r REL_TAG REL_NAME REL_URL < <(printf '%s' "$REL_JSON" | python3 - "$BAKASU_REF" <<'PYEOF'
import json, sys
ref = sys.argv[1]
rels = json.load(sys.stdin)
def pick(candidates):
    for r in candidates:
        if r.get("draft"):
            continue
        for a in r.get("assets", []):
            name = a.get("name", "")
            if name.endswith("arm64-v8a-release.apk"):
                print(r["tag_name"], name, a["browser_download_url"])
                sys.exit(0)
pick([r for r in rels if r.get("tag_name") == ref])
pick([r for r in rels if r.get("target_commitish") == ref])
pick(rels)
sys.exit(1)
PYEOF
)
  APK_NAME="$REL_NAME"
  APK_SRC="${TMP_DIR}/${APK_NAME}"
  curl -fLSs --retry 3 "$REL_URL" -o "$APK_SRC"
  MANAGER_SOURCE="GitHub Release ${REL_TAG}"
fi

echo "=== Cryptographically verifying APK Signature Scheme v2 for ${APK_NAME} ==="
python3 - "$APK_SRC" "$EXPECTED_SIZE" "$EXPECTED_HASH" <<'PYEOF'
import hashlib, os, struct, subprocess, sys, tempfile

apk_path = sys.argv[1]
expected_size = int(sys.argv[2], 0)
expected_hash = sys.argv[3].lower()

data = open(apk_path, "rb").read()

# 1. Locate ZIP End of Central Directory (EOCD)
eocd = -1
search_start = max(0, len(data) - 65557)
for off in range(len(data) - 22, search_start - 1, -1):
    if data[off:off + 4] == b"PK\x05\x06":
        comment_len = struct.unpack_from("<H", data, off + 20)[0]
        if off + 22 + comment_len == len(data):
            eocd = off
            break
if eocd < 0:
    sys.exit("ERROR: Valid ZIP EOCD not found in APK")

cd_size, cd_offset = struct.unpack_from("<II", data, eocd + 12)
if cd_offset + cd_size != eocd:
    sys.exit(f"ERROR: ZIP central directory mismatch (cd_offset={cd_offset}, cd_size={cd_size}, eocd={eocd})")

# 2. Parse APK Signing Block immediately preceding Central Directory
if cd_offset < 32 or data[cd_offset - 16:cd_offset] != b"APK Sig Block 42":
    sys.exit("ERROR: APK Signing Block v2/v3 magic not found")

blk_size_bottom = struct.unpack_from("<Q", data, cd_offset - 24)[0]
blk_start = cd_offset - blk_size_bottom - 8
if blk_start < 0:
    sys.exit("ERROR: Invalid APK Signing Block size")
blk_size_top = struct.unpack_from("<Q", data, blk_start)[0]
if blk_size_top != blk_size_bottom:
    sys.exit(f"ERROR: APK Signing Block top/bottom size mismatch ({blk_size_top} != {blk_size_bottom})")

# Find v2 block (0x7109871a)
v2_val = None
pos = blk_start + 8
end = cd_offset - 24
while pos < end:
    pair_len = struct.unpack_from("<Q", data, pos)[0]
    pair_id = struct.unpack_from("<I", data, pos + 8)[0]
    if pair_id == 0x7109871a:
        v2_val = data[pos + 12:pos + 8 + pair_len]
        break
    pos += 8 + pair_len

if v2_val is None:
    sys.exit("ERROR: APK Signature Scheme v2 block (0x7109871a) not found")

def read_len_prefixed(buf, off):
    n = struct.unpack_from("<I", buf, off)[0]
    return buf[off + 4:off + 4 + n], off + 4 + n

signers_buf, _ = read_len_prefixed(v2_val, 0)
signer_buf, _ = read_len_prefixed(signers_buf, 0)

signed_data, off = read_len_prefixed(signer_buf, 0)
signatures_buf, off = read_len_prefixed(signer_buf, off)
pubkey_der, off = read_len_prefixed(signer_buf, off)

# Parse signed_data: digests, certificates, additional attributes
digests_buf, sd_off = read_len_prefixed(signed_data, 0)
certs_buf, sd_off = read_len_prefixed(signed_data, sd_off)
cert_der, _ = read_len_prefixed(certs_buf, 0)

cert_size = len(cert_der)
cert_sha256 = hashlib.sha256(cert_der).hexdigest()
print(f"APK v2 cert: size=0x{cert_size:x} ({cert_size} bytes), sha256={cert_sha256}")

if cert_size != expected_size or cert_sha256 != expected_hash:
    sys.exit(
        f"ERROR: APK certificate does NOT match official BakaSU key! "
        f"Expected (0x{expected_size:x}, {expected_hash}), got (0x{cert_size:x}, {cert_sha256})"
    )

# Parse digests map: alg_id -> digest_bytes
digests = {}
d_off = 0
while d_off < len(digests_buf):
    item, d_off = read_len_prefixed(digests_buf, d_off)
    alg_id = struct.unpack_from("<I", item, 0)[0]
    dgst, _ = read_len_prefixed(item, 4)
    digests[alg_id] = dgst

# Parse signatures list: [(alg_id, sig_bytes)]
sigs = []
s_off = 0
while s_off < len(signatures_buf):
    item, s_off = read_len_prefixed(signatures_buf, s_off)
    alg_id = struct.unpack_from("<I", item, 0)[0]
    sig, _ = read_len_prefixed(item, 4)
    sigs.append((alg_id, sig))

# 3. Verify cryptographic signature over signed_data using cert_der's public key
ALG_MAP = {
    0x0101: ("sha256", "rsa-pss"),
    0x0102: ("sha512", "rsa-pss"),
    0x0103: ("sha256", "rsa-pkcs1"),
    0x0104: ("sha512", "rsa-pkcs1"),
    0x0201: ("sha256", "ecdsa"),
    0x0202: ("sha512", "ecdsa"),
}

verified_alg = None
with tempfile.TemporaryDirectory() as td:
    cert_path = os.path.join(td, "cert.der")
    pub_path = os.path.join(td, "pub.pem")
    sd_path = os.path.join(td, "signed_data.bin")
    sig_path = os.path.join(td, "sig.bin")
    open(cert_path, "wb").write(cert_der)
    open(sd_path, "wb").write(signed_data)
    subprocess.run(
        ["openssl", "x509", "-inform", "DER", "-in", cert_path, "-pubkey", "-noout", "-out", pub_path],
        check=True,
    )
    for alg_id, sig_bytes in sigs:
        if alg_id not in ALG_MAP or alg_id not in digests:
            continue
        hash_name, mode = ALG_MAP[alg_id]
        open(sig_path, "wb").write(sig_bytes)
        cmd = ["openssl", "dgst", f"-{hash_name}", "-verify", pub_path, "-signature", sig_path]
        if mode == "rsa-pss":
            saltlen = "32" if hash_name == "sha256" else "64"
            cmd += ["-sigopt", "rsa_padding_mode:pss", "-sigopt", f"rsa_pss_saltlen:{saltlen}"]
        cmd.append(sd_path)
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            sys.exit(f"ERROR: APK v2 signature verification FAILED for alg 0x{alg_id:04x}: {res.stderr.strip()}")
        verified_alg = (alg_id, hash_name, mode)
        break

if verified_alg is None:
    sys.exit("ERROR: No supported APK v2 signature algorithm found")

# 4. Verify 1MB-chunked content digest across Section 1 (entries), Section 3 (CD), Section 4 (patched EOCD)
alg_id, hash_name, mode = verified_alg
hash_fn = hashlib.sha256 if hash_name == "sha256" else hashlib.sha512

eocd_patched = bytearray(data[eocd:])
struct.pack_into("<I", eocd_patched, 16, blk_start)

sections = [
    memoryview(data)[0:blk_start],
    memoryview(data)[cd_offset:eocd],
    memoryview(eocd_patched),
]
chunk_size = 1024 * 1024
chunk_digests = []
for sec in sections:
    sec_len = len(sec)
    if sec_len == 0:
        continue
    for off in range(0, sec_len, chunk_size):
        chunk = sec[off:min(off + chunk_size, sec_len)]
        h = hash_fn()
        h.update(b"\xa5")
        h.update(struct.pack("<I", len(chunk)))
        h.update(chunk)
        chunk_digests.append(h.digest())

top = hash_fn()
top.update(b"\x5a")
top.update(struct.pack("<I", len(chunk_digests)))
for cd in chunk_digests:
    top.update(cd)
computed_digest = top.digest()

if computed_digest != digests[alg_id]:
    sys.exit(
        f"ERROR: APK v2 content digest MISMATCH! "
        f"computed={computed_digest.hex()}, signed={digests[alg_id].hex()}"
    )

print(
    f"Verified APK Signature Scheme v2 ({mode}/{hash_name}, {len(chunk_digests)} chunks): "
    f"cryptographic signature & full-file digest PASSED against official BakaSU key!"
)
PYEOF

mkdir -p "$OUT_DIR"
cp -f "$APK_SRC" "${OUT_DIR}/${APK_NAME}"
ls -lh "${OUT_DIR}/${APK_NAME}"

if [ -n "${GITHUB_ENV:-}" ]; then
  {
    echo "BAKASU_MANAGER_APK=${APK_NAME}"
    echo "BAKASU_MANAGER_SOURCE=${MANAGER_SOURCE}"
  } >> "$GITHUB_ENV"
fi

echo "=== Bundled official BakaSU Manager: ${APK_NAME} (${MANAGER_SOURCE}) ==="
