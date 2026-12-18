#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

# 多文件编译时将测试入口命名为 main.swift
cp "${PROJECT_DIR}/Tests/WeSnapTests.swift" "${TMP_DIR}/main.swift"

echo "==> 编译全模块自动化测试套件（含 UI 布局与快捷键策略校验）..."
swiftc \
  -swift-version 5 \
  -warnings-as-errors \
  -target "$(uname -m)-apple-macosx14.0" \
  -framework Cocoa \
  -framework Carbon \
  -framework ScreenCaptureKit \
  -framework Vision \
  -framework CoreML \
  -framework ServiceManagement \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  "${PROJECT_DIR}/Sources/WeSnapTheme.swift" \
  "${PROJECT_DIR}/Sources/HotKeyManager.swift" \
  "${PROJECT_DIR}/Sources/ScreenCaptureEngine.swift" \
  "${PROJECT_DIR}/Sources/AnnotationModels.swift" \
  "${PROJECT_DIR}/Sources/ToolbarView.swift" \
  "${PROJECT_DIR}/Sources/OverlayWindow.swift" \
  "${PROJECT_DIR}/Sources/OCREngine.swift" \
  "${PROJECT_DIR}/Sources/PinnedWindow.swift" \
  "${PROJECT_DIR}/Sources/PreferencesWindow.swift" \
  "${PROJECT_DIR}/Sources/AppDelegate.swift" \
  "${TMP_DIR}/main.swift" \
  -o "${TMP_DIR}/wesnap_tests"

echo "==> 运行自动化测试..."
"${TMP_DIR}/wesnap_tests"
