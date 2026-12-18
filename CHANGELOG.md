# Changelog

All notable changes to **WeSnap** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-18

### Added
- 原生 Swift + AppKit 菜单栏常驻应用，支持 macOS 14.0+ (Universal Binary: Apple Silicon + Intel)
- 可录制的全局截图快捷键，默认不占用；支持一键设为微信同款 `⌃⌘A`
- 悬停窗口自动识别、自由框选、8 方向缩放、像素放大镜与 HEX 取色（按 `C` 复制）
- 微信风格标注工具栏：矩形、椭圆、箭头、画笔、马赛克、文字，3 档粗细/字号、6 种颜色、撤销与重做
- 基于 macOS 原生 Vision 框架的纯离线 OCR 文字提取面板，自动换行并保留段落与缩进
- 悬浮贴图置顶窗口（拖拽、滚轮缩放、透明度调节、复制 / 保存 / 提取文字）
- 设置面板：开机自启、启动时静默驻留、菜单栏图标显隐、快捷键录制
- 现代简约风格 macOS 应用图标（`assets/icon.png` + `AppIcon.icns`）
- 自动化构建与 DMG 打包脚本及 GitHub Actions CI/CD 流水线
- 自动化测试套件：标注渲染、马赛克、ImageIO 导出、取色器、OCR 排版、快捷键策略与 UI 布局校验
