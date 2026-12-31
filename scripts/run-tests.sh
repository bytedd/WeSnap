#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$(uname -m)" != "arm64" ]]; then
  echo "错误：WeSnap macOS 测试须在 Apple Silicon 原生环境运行（不要使用 Rosetta）。" >&2
  exit 1
fi
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

# Keep Clang module cache in a writable location so sandboxed / CI runs never fail on system cache permissions.
MODULE_CACHE_DIR="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/wesnap-clang-module-cache-$(id -u)}"
mkdir -p "${MODULE_CACHE_DIR}"
export CLANG_MODULE_CACHE_PATH="${MODULE_CACHE_DIR}"

OPT_FLAGS=()
for arg in "$@"; do
  if [[ "${arg}" == "--perf" || "${arg}" == "perf" ]]; then
    OPT_FLAGS=(-O)
  fi
done

# Auto-discover all production Swift sources except app entry point main.swift.
SWIFT_SOURCES=()
while IFS= read -r src_file; do
  SWIFT_SOURCES+=("${src_file}")
done < <(find "${PROJECT_DIR}/Sources" -name '*.swift' ! -name 'main.swift' | sort)

# Auto-discover modular test sources under Tests/ (Tests/main.swift is the entry point).
TEST_SOURCES=()
while IFS= read -r test_file; do
  TEST_SOURCES+=("${test_file}")
done < <(find "${PROJECT_DIR}/Tests" -name '*.swift' | sort)

if [[ ${#SWIFT_SOURCES[@]} -eq 0 ]]; then
  echo "错误：未在 ${PROJECT_DIR}/Sources 下找到任何 Swift 源文件" >&2
  exit 1
fi

if [[ ${#TEST_SOURCES[@]} -eq 0 ]]; then
  echo "错误：未在 ${PROJECT_DIR}/Tests 下找到任何测试源文件" >&2
  exit 1
fi

echo "==> 编译模块化测试套件（${#SWIFT_SOURCES[@]} 个业务源文件 + ${#TEST_SOURCES[@]} 个测试文件${OPT_FLAGS[*]:+，优化模式 ${OPT_FLAGS[*]}}）..."
swiftc \
  -swift-version 5 \
  -strict-concurrency=complete \
  -warnings-as-errors \
  ${OPT_FLAGS[@]+"${OPT_FLAGS[@]}"} \
  -target "arm64-apple-macosx14.0" \
  -framework Cocoa \
  -framework SwiftUI \
  -framework Carbon \
  -framework ScreenCaptureKit \
  -framework Vision \
  -framework CoreML \
  -framework ServiceManagement \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  -framework AVFoundation \
  -framework CoreImage \
  -framework CoreMedia \
  -framework CoreVideo \
  "${SWIFT_SOURCES[@]}" \
  "${TEST_SOURCES[@]}" \
  -o "${TMP_DIR}/wesnap_tests"

echo "==> 运行自动化测试..."
"${TMP_DIR}/wesnap_tests" "$@"
