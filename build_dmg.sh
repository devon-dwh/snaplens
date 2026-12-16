#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="SnapLens"
APP_VERSION="$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
RELEASES_DIR="${PROJECT_DIR}/releases"
DMG_PATH="${RELEASES_DIR}/${APP_NAME}-v${APP_VERSION}.dmg"
ZIP_PATH="${RELEASES_DIR}/${APP_NAME}-v${APP_VERSION}.zip"
SHA256_PATH="${ZIP_PATH}.sha256"

"${PROJECT_DIR}/build_app.sh"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: ${APP_BUNDLE} not found" >&2
    exit 1
fi

mkdir -p "${RELEASES_DIR}"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/snaplens-dmg.XXXXXX")"
ZIP_STAGE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/snaplens-zip.XXXXXX")"
ZIP_STAGE_FOLDER="${ZIP_STAGE_ROOT}/${APP_NAME}-v${APP_VERSION}"
trap 'rm -rf "${STAGING_DIR}" "${ZIP_STAGE_ROOT}"' EXIT

mkdir -p "${ZIP_STAGE_FOLDER}"

echo "Staging ${APP_NAME}.app for DMG & ZIP..."
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

cp -R "${APP_BUNDLE}" "${ZIP_STAGE_FOLDER}/${APP_NAME}.app"
ln -s /Applications "${ZIP_STAGE_FOLDER}/Applications"

rm -f "${DMG_PATH}" "${ZIP_PATH}" "${SHA256_PATH}"

echo "Creating ${ZIP_PATH} (for in-app auto-updater & one-line installer)..."
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "${ZIP_STAGE_FOLDER}" "${ZIP_PATH}"
(cd "${RELEASES_DIR}" && /usr/bin/shasum -a 256 "$(basename "${ZIP_PATH}")" > "${SHA256_PATH}")

echo "Creating ${DMG_PATH}..."
hdiutil create \
    -volname "${APP_NAME} ${APP_VERSION}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}" >/dev/null

echo "Verifying DMG integrity..."
hdiutil verify "${DMG_PATH}" >/dev/null

echo "Release packages ready:"
ls -lh "${DMG_PATH}" "${ZIP_PATH}" "${SHA256_PATH}"
echo "SHA-256: $(cat "${SHA256_PATH}")"
