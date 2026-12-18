#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="WeSnap"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RES_DIR="${CONTENTS}/Resources"

VERSION_STR="${VERSION:-$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")}"
BUILD_NUM="${BUILD_NUMBER:-1}"
ARCH_MODE="${ARCH:-universal}" # universal | arm64 | x86_64
MIN_MACOS="14.0"

echo "==> 构建 ${APP_NAME} v${VERSION_STR} (build ${BUILD_NUM}, arch=${ARCH_MODE}, macOS ${MIN_MACOS}+)"

# 生成 .icns（如果尚未生成或源图更新）
if [[ -f "${PROJECT_DIR}/assets/icon.png" ]]; then
  if [[ ! -f "${PROJECT_DIR}/Resources/AppIcon.icns" || "${PROJECT_DIR}/assets/icon.png" -nt "${PROJECT_DIR}/Resources/AppIcon.icns" ]]; then
    bash "${PROJECT_DIR}/scripts/generate-icon.sh"
  fi
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RES_DIR}"

FRAMEWORKS=(
  -framework Cocoa
  -framework Carbon
  -framework ScreenCaptureKit
  -framework Vision
  -framework CoreML
  -framework ServiceManagement
  -framework UniformTypeIdentifiers
)

compile_arch() {
  local target_arch="$1"
  local out_bin="$2"
  echo "==> 编译 ${target_arch} 二进制..."
  swiftc \
    -swift-version 5 \
    -O \
    -warnings-as-errors \
    -target "${target_arch}-apple-macosx${MIN_MACOS}" \
    "${FRAMEWORKS[@]}" \
    "${PROJECT_DIR}/Sources/"*.swift \
    -o "${out_bin}"
}

if [[ "${ARCH_MODE}" == "universal" ]]; then
  TMP_BIN_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_BIN_DIR}"' EXIT
  compile_arch "arm64" "${TMP_BIN_DIR}/${APP_NAME}-arm64"
  compile_arch "x86_64" "${TMP_BIN_DIR}/${APP_NAME}-x86_64"
  echo "==> 合并 Universal Binary (arm64 + x86_64)..."
  lipo -create \
    "${TMP_BIN_DIR}/${APP_NAME}-arm64" \
    "${TMP_BIN_DIR}/${APP_NAME}-x86_64" \
    -output "${MACOS_DIR}/${APP_NAME}"
else
  compile_arch "${ARCH_MODE}" "${MACOS_DIR}/${APP_NAME}"
fi

echo "==> 写入 Info.plist 与图标资源..."
cp "${PROJECT_DIR}/Resources/Info.plist" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION_STR}" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUM}" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion ${MIN_MACOS}" "${CONTENTS}/Info.plist"

if [[ -f "${PROJECT_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${RES_DIR}/AppIcon.icns"
fi

echo "==> 执行签名..."
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="${CODESIGN_IDENTITY}"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"WeSnap Dev"'; then
  SIGN_IDENTITY="WeSnap Dev"
else
  SIGN_IDENTITY="-"
fi
echo "==> 使用签名身份: ${SIGN_IDENTITY}"
codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"

echo "==> 构建完成: ${APP_BUNDLE}"
