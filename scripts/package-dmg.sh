#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="WeSnap"
VERSION_STR="${VERSION:-$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")}"
ARCH_MODE="${ARCH:-arm64}"
if [[ "${ARCH_MODE}" != "arm64" ]]; then
  echo "错误：WeSnap macOS 仅支持 Apple Silicon (arm64)，不再支持 ARCH=${ARCH_MODE}" >&2
  exit 1
fi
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

# 防止 SKIP_BUILD=1 时把旧的 Universal/Intel 或旧版本 .app 误打包。
APP_BINARY="${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
if [[ ! -f "${APP_BINARY}" ]] || [[ "$(lipo -archs "${APP_BINARY}")" != "arm64" ]]; then
  echo "错误：WeSnap.app 必须是纯 arm64 二进制，请重新编译后打包。" >&2
  exit 1
fi
EXPECTED_PLIST_VER="${VERSION_STR%%-*}"
ACTUAL_PLIST_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist" 2>/dev/null || true)"
if [[ "${SKIP_BUILD:-0}" == "1" && "${ACTUAL_PLIST_VER}" != "${EXPECTED_PLIST_VER}" ]]; then
  echo "错误：SKIP_BUILD=1 时检测到 WeSnap.app 版本 (${ACTUAL_PLIST_VER:-未知}) 与目标版本 (${EXPECTED_PLIST_VER}) 不一致，请重新编译。" >&2
  exit 1
fi

# 仅精确推出与本次目标卷名一致（含 macOS 自动追加数字后缀）的旧挂载卷
TARGET_VOL="/Volumes/${APP_NAME} v${VERSION_STR}"
for vol in "${TARGET_VOL}" "${TARGET_VOL}"\ [0-9]*; do
  if [[ -d "${vol}" ]]; then
    echo "==> 检测到已挂载同名旧卷 ${vol}，正在安全推出..."
    hdiutil detach "${vol}" >/dev/null 2>&1 || hdiutil detach "${vol}" -force >/dev/null 2>&1 || true
  fi
done

mkdir -p "${DIST_DIR}"

# 源目录与临时输出目录严格分离，避免 hdiutil 写入 -srcfolder 自身导致失败
STAGE_DIR="$(mktemp -d)"
TMP_OUT_DIR="$(mktemp -d)"
TMP_DMG="${TMP_OUT_DIR}/${DMG_NAME}"
trap 'rm -rf "${STAGE_DIR}" "${TMP_OUT_DIR}"' EXIT

# Use ditto to preserve code signature extended attributes, symlinks, and bundle metadata.
ditto "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

echo "==> 正在创建 DMG: ${DMG_PATH}"
# macOS 上 hdiutil 偶发资源忙，增加重试机制；先写入独立临时目录，成功后再原子移动到 dist/
for attempt in 1 2 3; do
  rm -f "${TMP_DMG}"
  if hdiutil create \
    -volname "${APP_NAME} v${VERSION_STR}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${TMP_DMG}"; then
    break
  fi
  if [[ "${attempt}" -eq 3 ]]; then
    echo "错误：DMG 创建失败（已重试 3 次）。可先在访达中推出旧的 WeSnap 磁盘映像，或直接将根目录 WeSnap.app 拖入应用程序。" >&2
    exit 1
  fi
  echo "==> hdiutil 暂时繁忙，2 秒后重试 (${attempt}/3)..."
  sleep 2
done

if [[ ! -s "${TMP_DMG}" ]]; then
  echo "错误：生成的 DMG 文件为空或不存在：${TMP_DMG}" >&2
  exit 1
fi

mv -f "${TMP_DMG}" "${DMG_PATH}"
(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256")
echo "==> DMG 打包完成: ${DMG_PATH}"
ls -lh "${DMG_PATH}"
cat "${DMG_PATH}.sha256"
