#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="WeSnap"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RES_DIR="${CONTENTS}/Resources"

VERSION_STR="${VERSION:-$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")}"
PLIST_SHORT_VERSION="${VERSION_STR%%-*}"
BUILD_NUM="${BUILD_NUMBER:-1}"
ARCH_MODE="${ARCH:-arm64}"
if [[ "${ARCH_MODE}" != "arm64" ]]; then
  echo "错误：WeSnap macOS 仅支持 Apple Silicon (arm64)，不再支持 ARCH=${ARCH_MODE}" >&2
  exit 1
fi
MIN_MACOS="14.0"

# Keep Clang module cache in a per-user writable location so sandboxed / CI builds never fail on system cache permissions.
MODULE_CACHE_DIR="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/wesnap-clang-module-cache-$(id -u)}"
mkdir -p "${MODULE_CACHE_DIR}"
export CLANG_MODULE_CACHE_PATH="${MODULE_CACHE_DIR}"

echo "==> 构建 ${APP_NAME} v${VERSION_STR} (build ${BUILD_NUM}, arch=${ARCH_MODE}, macOS ${MIN_MACOS}+)"

# 生成 .icns（仅在缺失或显式 FORCE_REGEN_ICON=1 时生成，避免 git checkout mtime 触发无谓重生成）
if [[ -f "${PROJECT_DIR}/assets/icon.png" ]]; then
  if [[ ! -f "${PROJECT_DIR}/Resources/AppIcon.icns" || "${FORCE_REGEN_ICON:-0}" == "1" ]]; then
    bash "${PROJECT_DIR}/scripts/generate-icon.sh"
  fi
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RES_DIR}"

FRAMEWORKS=(
  -framework Cocoa
  -framework SwiftUI
  -framework Carbon
  -framework ScreenCaptureKit
  -framework Vision
  -framework CoreML
  -framework ServiceManagement
  -framework ImageIO
  -framework UniformTypeIdentifiers
  -framework AVFoundation
  -framework CoreImage
  -framework CoreMedia
  -framework CoreVideo
)

SWIFT_SOURCES=()
while IFS= read -r src_file; do
  SWIFT_SOURCES+=("${src_file}")
done < <(find "${PROJECT_DIR}/Sources" -name '*.swift' | sort)

if [[ ${#SWIFT_SOURCES[@]} -eq 0 ]]; then
  echo "错误：未在 ${PROJECT_DIR}/Sources 下找到任何 Swift 源文件" >&2
  exit 1
fi

compile_arch() {
  local target_arch="$1"
  local out_bin="$2"
  echo "==> 编译 ${target_arch} 二进制 (${#SWIFT_SOURCES[@]} 个源文件)..."
  swiftc \
    -swift-version 5 \
    -strict-concurrency=complete \
    -O \
    -warnings-as-errors \
    -target "${target_arch}-apple-macosx${MIN_MACOS}" \
    "${FRAMEWORKS[@]}" \
    "${SWIFT_SOURCES[@]}" \
    -o "${out_bin}"
}

compile_arch "arm64" "${MACOS_DIR}/${APP_NAME}"

echo "==> 写入 Info.plist 与图标资源..."
cp "${PROJECT_DIR}/Resources/Info.plist" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${PLIST_SHORT_VERSION}" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUM}" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion ${MIN_MACOS}" "${CONTENTS}/Info.plist"

if [[ -f "${PROJECT_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${RES_DIR}/AppIcon.icns"
fi

echo "==> 执行签名..."
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="${CODESIGN_IDENTITY}"
else
  # Resolve exact SHA-1 hash for "WeSnap Dev" so duplicate certs never trigger ambiguous identity errors.
  DEV_HASH="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"WeSnap Dev"/ { print $2; exit }')"
  if [[ -n "${DEV_HASH}" ]]; then
    SIGN_IDENTITY="${DEV_HASH}"
  else
    SIGN_IDENTITY="-"
  fi
fi
echo "==> 使用签名身份: ${SIGN_IDENTITY}"
codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"

echo "==> 构建完成: ${APP_BUNDLE}"
