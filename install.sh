#!/usr/bin/env bash
set -euo pipefail

# SnapLens One-Line Installer / Updater (Zero Gatekeeper Quarantine)
# Usage: curl -fsSL https://raw.githubusercontent.com/16655355004/snaplens/main/install.sh | bash

REPO="16655355004/snaplens"
APP_NAME="SnapLens.app"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: SnapLens only supports macOS 14.0+." >&2
    exit 1
fi

echo "==> 正在查询 SnapLens 最新版本..."
RELEASE_JSON="$(curl -fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: SnapLens-Installer" "${API_URL}")"

read -r TAG_NAME ZIP_URL SHA_URL < <(
    python3 -c '
import json, sys
data = json.loads(sys.stdin.read())
tag = data.get("tag_name", "")
zip_url = ""
sha_url = ""
for asset in data.get("assets", []):
    name = asset.get("name", "")
    url = asset.get("browser_download_url", "")
    if name.endswith(".zip") and "snaplens" in name.lower():
        zip_url = url
    elif name.endswith(".zip.sha256") and "snaplens" in name.lower():
        sha_url = url
print(tag, zip_url, sha_url)
' <<< "${RELEASE_JSON}"
)

if [[ -z "${ZIP_URL}" || -z "${SHA_URL}" ]]; then
    echo "Error: 未在最新 Release 中找到完整的 SnapLens ZIP 安装包或 SHA-256 校验文件。" >&2
    exit 1
fi

validate_github_url() {
    local url="$1"
    local lower_url
    lower_url="$(printf '%s' "${url}" | tr '[:upper:]' '[:lower:]')"
    if [[ "${lower_url}" == *".."* ]] || [[ ! "${lower_url}" =~ ^https://(github\.com/16655355004/snaplens/releases/|objects\.githubusercontent\.com/|release-assets\.githubusercontent\.com/) ]]; then
        echo "Error: 拒绝不受信的下载链接：${url}" >&2
        exit 1
    fi
}
validate_github_url "${ZIP_URL}"
validate_github_url "${SHA_URL}"

TMP_DIR="$(mktemp -d -t snaplens-install)"
chmod 700 "${TMP_DIR}"
cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

ZIP_FILE="${TMP_DIR}/SnapLens-${TAG_NAME}.zip"
echo "==> 正在下载 SnapLens ${TAG_NAME}..."
curl -fL --progress-bar "${ZIP_URL}" -o "${ZIP_FILE}"

echo "==> 正在校验 SHA-256..."
EXPECTED_SHA="$(curl -fsSL "${SHA_URL}" | awk '{print $1}')"
if [[ ! "${EXPECTED_SHA}" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "Error: 无效的 SHA-256 校验值，已中止安装。" >&2
    exit 1
fi
EXPECTED_SHA_LOWER="$(printf '%s' "${EXPECTED_SHA}" | tr '[:upper:]' '[:lower:]')"
ACTUAL_SHA="$(/usr/bin/shasum -a 256 "${ZIP_FILE}" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')"
if [[ "${EXPECTED_SHA_LOWER}" != "${ACTUAL_SHA}" ]]; then
    echo "Error: SHA-256 校验失败（期望 ${EXPECTED_SHA_LOWER}，实际 ${ACTUAL_SHA}）。" >&2
    exit 1
fi
echo "    SHA-256 校验通过 ✓"

echo "==> 正在解压安装包..."
EXTRACT_DIR="${TMP_DIR}/extracted"
mkdir -p "${EXTRACT_DIR}"
/usr/bin/ditto -x -k "${ZIP_FILE}" "${EXTRACT_DIR}"

FOUND_APP="$(find "${EXTRACT_DIR}" -maxdepth 3 -name "${APP_NAME}" -type d | head -n 1)"
if [[ -z "${FOUND_APP}" || ! -d "${FOUND_APP}" ]]; then
    echo "Error: 解压包内未找到 ${APP_NAME}。" >&2
    exit 1
fi

echo "==> 正在验证应用代码签名..."
if ! /usr/bin/codesign --verify --deep --strict "${FOUND_APP}" >/dev/null 2>&1; then
    echo "Error: 应用代码签名验证失败，已中止安装。" >&2
    exit 1
fi
echo "    代码签名验证通过 ✓"

if [[ -w "/Applications" ]]; then
    TARGET_DIR="/Applications"
else
    TARGET_DIR="${HOME}/Applications"
    mkdir -p "${TARGET_DIR}"
fi
TARGET_APP="${TARGET_DIR}/${APP_NAME}"

if pgrep -x "SnapLens" >/dev/null 2>&1; then
    echo "==> 正在关闭旧版 SnapLens..."
    pkill -x "SnapLens" || true
    sleep 0.5
fi

echo "==> 正在安装到 ${TARGET_APP}..."
BACKUP_APP="${TMP_DIR}/SnapLens-backup.app"
if [[ -d "${TARGET_APP}" ]]; then
    mv "${TARGET_APP}" "${BACKUP_APP}"
fi

if mv "${FOUND_APP}" "${TARGET_APP}"; then
    /usr/bin/xattr -dr com.apple.quarantine "${TARGET_APP}" 2>/dev/null || true
    echo "==> 安装完成！正在启动 SnapLens ${TAG_NAME}..."
    /usr/bin/open -a "${TARGET_APP}"
    echo "✅ SnapLens ${TAG_NAME} 已启动（后续可在应用内一键自动更新）。"
else
    if [[ -d "${BACKUP_APP}" ]]; then
        mv "${BACKUP_APP}" "${TARGET_APP}" || true
    fi
    echo "Error: 安装失败，已自动恢复旧版本。" >&2
    exit 1
fi
