#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="SnapLens"
APP_VERSION="$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
RELEASES_DIR="${PROJECT_DIR}/releases"
DMG_PATH="${RELEASES_DIR}/${APP_NAME}-v${APP_VERSION}.dmg"

"${PROJECT_DIR}/build_app.sh"

mkdir -p "${RELEASES_DIR}"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/snaplens-dmg.XXXXXX")"
trap 'rm -rf "${STAGING_DIR}"' EXIT

echo "Staging ${APP_NAME}.app for DMG..."
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

rm -f "${DMG_PATH}"
echo "Creating ${DMG_PATH}..."
hdiutil create \
    -volname "${APP_NAME} ${APP_VERSION}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

ls -lh "${DMG_PATH}"
echo "Done! Installer DMG ready at: ${DMG_PATH}"
