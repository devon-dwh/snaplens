#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="SnapLens"
APP_VERSION="$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICON_ICNS="${PROJECT_DIR}/Assets/AppIcon.icns"

if [[ ! -f "${ICON_ICNS}" ]]; then
    echo "Generating AppIcon.icns..."
    swift "${PROJECT_DIR}/scripts/generate_icon.swift"
fi

echo "Building ${APP_NAME} (release)..."
cd "${PROJECT_DIR}"
swift build -c release

BIN_PATH="${PROJECT_DIR}/.build/release/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: compiled binary not found at ${BIN_PATH}" >&2
    exit 1
fi

echo "Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

if [[ -f "${ICON_ICNS}" ]]; then
    cp "${ICON_ICNS}" "${RESOURCES_DIR}/AppIcon.icns"
fi

cat > "${CONTENTS_DIR}/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>SnapLens</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.dwh.SnapLens</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SnapLens</string>
    <key>CFBundleDisplayName</key>
    <string>SnapLens</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SnapLens 需要屏幕录制权限以截取高分辨率屏幕画面并进行标注与多模态 AI 分析。</string>
</dict>
</plist>
EOF

resolve_signing_identity() {
    if [[ -n "${SNAPLENS_CODESIGN_IDENTITY:-}" ]]; then
        echo "${SNAPLENS_CODESIGN_IDENTITY}"
        return
    fi

    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"

    local hash=""
    hash="$(echo "${identities}" | awk '/"Developer ID Application:/ {print $2; exit}')"
    if [[ -n "${hash}" ]]; then
        echo "${hash}"
        return
    fi

    hash="$(echo "${identities}" | awk '/"Apple Development:/ {print $2; exit}')"
    if [[ -n "${hash}" ]]; then
        echo "${hash}"
        return
    fi

    echo "-"
}

SIGN_IDENTITY="$(resolve_signing_identity)"
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "Signing ${APP_BUNDLE} with ad-hoc signature..."
    codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true
else
    echo "Signing ${APP_BUNDLE} with certificate (${SIGN_IDENTITY})..."
    codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}" || codesign --force --deep --sign - "${APP_BUNDLE}"
fi

touch "${APP_BUNDLE}"
echo "Done! App bundle ready at: ${APP_BUNDLE}"
