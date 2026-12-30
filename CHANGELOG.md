# Changelog

All notable changes to **WeSnap** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.1.0] - 2026-12-30

### Added
- macOS 截图标注支持控制点直接拖拽编辑：悬停主体显示手形光标整体移动，移至控制点自动切换十字光标并高亮圆点——支持拖拽矩形四角调整宽高、拖拽圆形/椭圆四边中点拉伸宽高、拖拽箭头头尾调整方向与长度、拖拽文字四角自由缩放字号（`10pt ~ 144pt`）。
- macOS 文字标注支持双击原地重新编辑内容（保留自定义字号与颜色，清空内容自动删除）；悬停任意标注元素右键弹出「复制 / 删除」上下文菜单，全部操作完整接入 `⌘Z` / `⇧⌘Z` 撤销重做栈。
- macOS 截图标注支持 `⌘Z` 撤销与 `⇧⌘Z` 重做快捷键（文字编辑期间优先撤销文本输入），并补充 CGEvent 实机快捷键端到端测试脚本（`scripts/run-undo-e2e.sh`）。

### Changed (UI)
- macOS 选区确定后禁用空白处右键清空/退出，避免标注过程中误触丢失编辑内容（统一使用 `Esc` 或工具栏取消按钮退出）。
- macOS 设置主界面与菜单栏弹出面板使用 SwiftUI，保留 AppKit 截图、录屏、快捷键捕获等底层交互；水印采用双栏配置和实时位置预览。

### Fixed
- 修复隐私遮罩边界采样、放大镜绕过遮罩、文本/OCR/水印裁切、录制失败静默丢失、GIF/MP4 帧时间偏差，以及设置与导出错误处理等边界问题。
- 两端 GIF 最长 60 秒，MP4 无固定帧数或时长上限；磁盘不足时安全停止，并加强异常停止、时间戳、保存失败重试和临时文件生命周期。
- 水印调整只改变本次位置和大小，不绕过各格式启用开关；无效内容禁止调整和输出。
- 纯色隐私遮罩优先于像素马赛克，OCR 不读取遮罩后的原始文字。
- 修正取消保存、重新框选、剪贴板反馈及 Windows 后台入口。

### Changed
- macOS 构建与安装包仅支持 Apple Silicon（arm64），不再提供 Intel/Universal Binary；Windows x64 支持不变。

## [1.0.0] - 2026-12-18

### Added
- 原生 Swift + AppKit 菜单栏常驻应用，支持 macOS 14.0+ (Universal Binary: Apple Silicon + Intel)
- 可录制的全局截图快捷键，默认不占用；支持一键设为微信同款 `⌃⌘A`
- 悬停窗口自动识别、自由框选、8 方向缩放、O(1) 像素放大镜与实时 HEX 色值预览
- 微信风格标注工具栏：矩形、椭圆、箭头、画笔、马赛克、文字，3 档粗细/字号、6 种颜色、撤销与重做，以及 1 秒悬停中文功能说明气泡
- 基于 macOS 原生 Vision 框架的纯离线 OCR：支持截图画面 Live Text 风格直接划选复制（悬停自动变编辑光标、单行/多行/反向拖选、双击整行），以及右侧自动换行全文提取面板（零耗时复用后台识别结果）
- 菜单栏支持「立即截图」「展开主界面」「权限设置」与「退出」，全软件严格仅保留主界面 `⌘Q` 与自定义全局截图快捷键
- 悬浮贴图置顶窗口（拖拽、滚轮缩放、透明度调节、复制 / 保存 / 提取文字）
- 设置面板：开机自启、启动时静默驻留、菜单栏图标显隐、快捷键录制与权限状态自动刷新
- 现代简约风格 macOS 应用图标（`assets/icon.png` + `AppIcon.icns`）
- 自动化构建、DMG 打包脚本（含相对路径 SHA-256 校验）及 GitHub Actions CI/CD 流水线
- 生产级自动化测试套件：零拷贝裁剪、渲染、马赛克、ImageIO 导出、取色器、Live-Text 划选、OCR 排版、ARC 零泄漏、4K 压力测试与 UI 布局校验
