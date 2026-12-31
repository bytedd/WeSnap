#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$(uname -m)" != "arm64" ]]; then
  echo "错误：WeSnap 实机 E2E 须在 Apple Silicon 原生环境运行。" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d /tmp/wesnap-undo-e2e.XXXXXX)"
trap 'rm -rf "${TMP_DIR}"' EXIT

MODULE_CACHE_DIR="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/wesnap-clang-module-cache-$(id -u)}"
mkdir -p "${MODULE_CACHE_DIR}"
export CLANG_MODULE_CACHE_PATH="${MODULE_CACHE_DIR}"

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
done < <(find "${PROJECT_DIR}/Sources" -name '*.swift' ! -name 'main.swift' | sort)
# Driver uses top-level NSApplication startup code, so compile it as main.swift.
cp "${PROJECT_DIR}/scripts/e2e-undo-driver.swift" "${TMP_DIR}/main.swift"
SWIFT_SOURCES+=("${TMP_DIR}/main.swift")

echo "==> 编译 CGEvent 实机撤销快捷键 E2E 驱动..."
swiftc \
  -swift-version 5 \
  -strict-concurrency=complete \
  -O \
  -warnings-as-errors \
  -target arm64-apple-macosx14.0 \
  "${FRAMEWORKS[@]}" \
  "${SWIFT_SOURCES[@]}" \
  -o "${TMP_DIR}/undo-e2e"

echo "==> 运行实机 CGEvent E2E（将短暂弹出置顶标注窗口并注入真实键鼠事件，约 10 秒）..."
"${TMP_DIR}/undo-e2e"
