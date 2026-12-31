# Changelog

All notable changes to **WeSnap** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.3.1] - 2027-01-01

### Changed
- **全工程模块化重构**：将 macOS `OverlayWindow`、`ScreenRecordingEngine`、`AnnotationModels`、`GIFRecordingEncoder`、`ToolbarView`、`WatermarkEngine`、`OCREngine` 及 Windows `FastGif89aEncoder`、`RecordingService` 按高内聚职责拆分为独立模块（零外部接口破坏）。
- **性能优化**：`AnnotationStore` 缓存 Z-order 与边界包围盒使 1000 次标注命中测试提速 2.3×；水印与录屏标注叠层改用紧致 ROI 暂存缓冲（约 64 KB 替代 33 MB 4K 全画布分配）；双端 GIF 调色板改用闭式 5-5-5 LUT 与面积平均 RGB 缩放。
- **构建与 CI 加固**：`build.sh` 与测试脚本内置按用户隔离的 Clang Module Cache 兜底，DMG 打包改用 `ditto` 保留签名元数据，GitHub Actions 收紧最小权限、增加 `concurrency` 防冗余并发并固定 Nightly 资产名防堆积。

### Fixed
- **macOS**：修复 `⌘Q` 菜单绑定、全局热键回调签名校验、工具栏透明区域事件死区、双击空白完成被 OCR 自毁打断、微拖拽丢失悬停窗口、重编辑文字改色覆盖自定义字号、文字编辑态重做误清画布栈、异步剪贴板复制取消竞态、Retina 2× PNG/TIFF DPI 元数据缺失、Display P3 取色与预乘 Alpha 偏差、录屏 `SCStream` 状态机竞态及 `DispatchQueue.main.sync` 潜在死锁；录屏抗 Depix 马赛克升级为单会话随机种子 + SplitMix64 确定性抖动。
- **Windows**：修复 `MediaStreamSource` 并发读取/重置/帧时长重叠与 `StorageFolder` 路径兼容性、Compact GIF 偶数帧丢末帧及静止帧哑块膨胀、抓屏 Alpha 噪声破坏 MP4 去重、托盘/热键同步调度潜在死锁、设置并发锁与写入防抖，新增水印图片 mtime/EXIF 缓存与 14 组双端回归用例。

## [1.3.0] - 2027-01-01

### Added
- macOS 截图编辑器新增 12 个常用 Emoji，支持点击放置、整体拖动、四角等比缩放、右键复制与删除、撤销重做，以及截图导出和录屏叠层。
- 截图工具栏新增拖动手柄，按住手柄或空白区域即可移动工具栏，切换标注工具时保留位置。

### Changed
- 自由画笔采用弯曲线条图标，与直线工具清晰区分。

### Fixed
- 截图像素马赛克始终使用像素化效果，实心遮罩独立使用；高安全实心遮罩设置作用于录屏。
- 修复马赛克位图缓存内存管理与行步长处理问题，扩大涂抹范围以清晰展示像素格，并验证 1x、2x 分辨率下的渲染效果。

## [1.2.0] - 2026-12-30

### Added
- macOS 截图标注新增「直线 / 折线」工具：点击主工具栏单按钮后，可在二级样式栏切换 **水平直线**、**垂直直线**、**自由斜线**（按住 `Shift` 吸附 45° / 水平 / 垂直）及 **连续折线**（逐点点击绘制连续线段，双击、回车、右键或 `Esc` 结束，绘制中 `⌘Z` 回退上一顶点）。
- 直线与连续折线完整支持交互式编辑：悬停线段显示手型光标整体平移，悬停两端或任意顶点小圆圈高亮并切换十字光标独立拖拽（水平/垂直直线拖端点保持轴向锁定），完整接入 `⌘Z` / `⇧⌘Z` 撤销重做、右键复制/删除，以及 PNG 导出与 GIF/MP4 录屏叠层。

## [1.1.1] - 2026-12-30

### Changed (UI)
- 双端（macOS AppKit & Windows WPF）统一重设计 GIF / MP4 录屏底部浮动控制条：升级为 58pt/DIP 大圆角卡片，新增 6 点拖拽手柄、呼吸光晕红点、`GIF`/`MP4` 胶囊徽章、MP4 有声/静音状态图标、大号等宽计时器、GIF 60 秒底部动态进度条，以及微信绿「■ 停止保存」与浅灰「取消」圆角按钮；设计规范图同步归档至 README。

### Fixed
- 修复截图添加文字、矩形、椭圆、箭头、画笔等标注后，点击开始 GIF / MP4 录屏时标注被清空的问题：录屏期间标注通过鼠标穿透层实时保留显示，并预渲染为紧致 BGRA 叠层逐帧合成到导出的 GIF / MP4 画面中（Windows 同步支持叠层合成）。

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
