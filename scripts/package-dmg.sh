#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="WeSnap"
VERSION_STR="${VERSION:-$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")}"
ARCH_MODE="${ARCH:-universal}"
DIST_DIR="${PROJECT_DIR}/dist"
DMG_NAME="${APP_NAME}-v${VERSION_STR}-macOS14+-${ARCH_MODE}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"

# 先编译 .app（除非显式跳过）
if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  VERSION="${VERSION_STR}" ARCH="${ARCH_MODE}" bash "${PROJECT_DIR}/build.sh"
fi

APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "错误：找不到 ${APP_BUNDLE}" >&2
  exit 1
fi

mkdir -p "${DIST_DIR}"
rm -f "${DMG_PATH}" "${DMG_PATH}.sha256"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

cp -R "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

echo "==> 正在创建 DMG: ${DMG_PATH}"
# macOS CI runner 上 hdiutil 偶发资源忙，增加重试机制
for attempt in 1 2 3; do
  if hdiutil create \
    -volname "${APP_NAME} v${VERSION_STR}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}"; then
    break
  fi
  if [[ "${attempt}" -eq 3 ]]; then
    echo "错误：DMG 创建失败（已重试 3 次）" >&2
    exit 1
  fi
  echo "==> hdiutil 暂时繁忙，2 秒后重试 (${attempt}/3)..."
  sleep 2
done

shasum -a 256 "${DMG_PATH}" > "${DMG_PATH}.sha256"
echo "==> DMG 打包完成: ${DMG_PATH}"
cat "${DMG_PATH}.sha256"
