<div align="center">
  <img src="assets/icon.png" width="112" height="112" alt="WeSnap Logo" />
  <h1>WeSnap</h1>
  <p><strong>轻量、原生、离线的 macOS 与 Windows 截图录屏工具</strong></p>
  <p>截图 · 标注 · 隐私遮罩 · GIF / MP4 录屏 · 离线 OCR · 水印</p>
  <p>
    <a href="https://github.com/bytedd/WeSnap/releases"><img src="https://img.shields.io/github/v/release/bytedd/WeSnap?display_name=tag&label=release&color=2ea44f" alt="Release" /></a>
    <a href="https://github.com/bytedd/WeSnap/actions/workflows/build-dmg.yml"><img src="https://img.shields.io/github/actions/workflow/status/bytedd/WeSnap/build-dmg.yml?branch=main&label=build" alt="Build" /></a>
    <img src="https://img.shields.io/badge/macOS-14%2B%20arm64-black?logo=apple" alt="macOS 14+ arm64" />
    <img src="https://img.shields.io/badge/Windows-10%2F11%20x64-0078D4?logo=windows" alt="Windows 10/11 x64" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2ea44f" alt="MIT License" /></a>
    <a href="https://github.com/bytedd/WeSnap/stargazers"><img src="https://img.shields.io/github/stars/bytedd/WeSnap?style=social" alt="GitHub Stars" /></a>
  </p>
</div>

WeSnap 是一款免费开源、致敬微信截图交互的桌面工具。macOS 使用 Swift、SwiftUI（主界面与菜单栏面板）、AppKit（截图及系统交互）、ScreenCaptureKit 和 Vision；Windows 使用 .NET 8、WPF、GDI+ 和 Windows 原生媒体/OCR API。截图、标注、录屏、OCR 与水印处理均在本机完成，不依赖云端识别服务或 Electron。

> **English:** WeSnap is a free, open-source, native screenshot and screen recording utility for Apple Silicon Macs (macOS 14+) and Windows 10/11 x64. It supports regional capture, privacy masks, GIF and MP4 recording, offline OCR, and customizable watermarks. macOS also supports advanced annotation, in-image text selection and pinned screenshots. WeSnap is not affiliated with Tencent or WeChat.

## 功能演示

以下画面由当前版本在原生 macOS / Windows 环境渲染，使用示例数据，不含真实个人信息。

### macOS

**区域截图 · 标注 · 隐私遮罩 · 水印**

<div align="center">
  <img src="assets/demo-macos-annotation-privacy.png" alt="macOS 区域截图、矩形和箭头标注、隐私遮罩、水印及 GIF/MP4 入口" width="900" />
</div>

选区可移动和缩放，工具栏集成注释、实心遮罩、马赛克、GIF / MP4 录制、离线 OCR 与贴图。

| 通用设置（SwiftUI） | 水印与录制（SwiftUI） |
| :---: | :---: |
| <img src="assets/demo-macos-general.png" alt="macOS 通用设置、快捷键与屏幕录制权限" width="340" /> | <img src="assets/demo-macos-watermark-recording.png" alt="macOS 水印实时预览、格式独立开关与录制设置" width="340" /> |

每种输出格式独立控制水印；GIF 最长 60 秒，MP4 无固定时长上限。

| 菜单栏面板 | 离线 OCR 提取文字（示例文本） |
| :---: | :---: |
| <img src="assets/demo-macos-menu.png" alt="macOS 原生菜单栏操作面板" width="254" /> | <img src="assets/demo-macos-ocr.png" alt="macOS OCR 文字提取面板与复制功能" width="340" /> |

### Windows

| 通用设置（WPF） | 水印与录制（WPF） |
| :---: | :---: |
| <img src="assets/demo-windows-general.png" alt="Windows 通用设置和快捷键" width="340" /> | <img src="assets/demo-windows-media.png" alt="Windows 水印配置、实时预览与录制隐私设置" width="340" /> |

### 录屏浮动控制条（macOS & Windows 统一设计）

<div align="center">
  <img src="assets/recording-hud-redesign.jpg" alt="WeSnap macOS 与 Windows 统一录屏浮动控制条设计规范（GIF 60秒进度条与 MP4 有声/静音模式）" width="900" />
</div>

## 下载与安装

前往 [GitHub Releases](https://github.com/bytedd/WeSnap/releases) 下载对应平台的安装包。开发版构建可在 [GitHub Actions](https://github.com/bytedd/WeSnap/actions/workflows/build-dmg.yml) 查看。

| 平台 | 系统要求 | 安装方式 |
| :--- | :--- | :--- |
| macOS | macOS 14.0 Sonoma 及以上，Apple Silicon（M 系列 / arm64） | 下载 `.dmg`，双击后将 `WeSnap.app` 拖入「应用程序」 |
| Windows | Windows 10 2004（Build 19041）及以上，或 Windows 11；x64 | 下载 `*-win-x64.zip`，完整解压后直接运行 `WeSnap.exe` |

- macOS 不再提供 Intel 版或 Universal Binary。
- Windows 使用独立发布的单文件程序，不需要额外安装 .NET 8 运行时。离线 OCR 需要系统内已安装可用的识别语言包。
- Releases 中旧版本的实际功能以对应版本为准。本 README 描述当前源码。
- 安装包附有 SHA-256 校验文件，可在安装前核对。

## 功能一览

| 功能 | macOS | Windows |
| :--- | :--- | :--- |
| 自由框选、PNG 保存、复制到剪贴板 | ✅ | ✅ |
| 智能窗口识别、8 方向调整选区、放大镜 / HEX 取色 | ✅ | — |
| 矩形、椭圆、箭头、画笔、文字标注 | ✅ | — |
| 标注移动、撤销 / 重做 | ✅ | — |
| 插入本地图片、移动、等比缩放 | ✅ | — |
| 像素马赛克、彩色实心遮罩 | ✅ 画笔涂抹 | ✅ 矩形遮罩 |
| 离线 OCR | ✅ Vision，支持排版及图片内划选 | ✅ Windows OCR，识别后复制文本 |
| 悬浮贴图置顶 | ✅ | — |
| GIF 区域录屏（静音） | ✅ 最长 60 秒 | ✅ 最长 60 秒 |
| MP4 区域录屏（静音） | ✅ 无固定时长上限 | ✅ 无固定时长上限 |
| MP4 系统音频 | ✅ 可选 | 暂不支持 |
| MP4 麦克风 | ✅ 可选，可与系统音频混录 | 暂不支持 |
| 文字 / Emoji / 图片水印 | ✅ | ✅ |
| 系统托盘 / 菜单栏、开机自启、后台运行 | ✅ | ✅ |

两端针对系统特点使用不同的原生实现，不要求功能完全一致。

## 使用指南

### 1. 截图与标注

1. 通过菜单栏 / 系统托盘、设置中的「立即截图」或全局快捷键唤起截图。
2. 拖动鼠标选择区域。macOS 也支持悬停高亮窗口、单击锁定窗口，选区可继续移动或缩放。
   - macOS 默认双击选区空白处或按回车键完成并复制截图；两项可在「通用设置 → 截图完成方式」或菜单栏独立关闭，关闭后仍可点击完成按钮。文字编辑、OCR 文本选择及连续折线结束操作不受影响。
3. 在工具栏选择标注、表情、马赛克、实心遮罩或其他功能。可按住工具栏左端的拖动手柄调整位置；选择表情后点击放置，拖动表情移动，拖动四角等比缩放。
4. 点击「完成」复制截图，或点击「保存」导出 PNG；取消保存可返回截图编辑。按 Esc 退出本次截图。

macOS 截图工具栏的「插入图片」可在选区中添加本地 PNG、JPEG、HEIC、TIFF、WebP、GIF（首帧）或 BMP。开启「拖动标注」后，可拖动图片、拖动四角等比缩放，或右键复制/删除；也支持撤销和重做。PNG 透明度保留，图片与截图一起导出，文件始终在本地处理。

macOS 支持 3 档粗细或字号、6 种配色、撤销和重做、已有标注拖动，以及截图后悬浮贴图（拖拽、滚轮缩放、透明度、复制、保存和 OCR）。

### 2. GIF 与 MP4 区域录屏

在截图界面框选区域后，点击「GIF」或「MP4」。录制时可通过浮动控制栏停止保存或取消。macOS 的「水印与录制」和菜单栏可修改两路音频的默认开关，麦克风默认关闭，可选择系统默认或指定输入。录制 MP4 前从视频菜单选择静音、系统声音、麦克风或混录，本次选择不更改默认值，录制中音源锁定。

| 配置 | GIF | MP4 |
| :--- | :--- | :--- |
| 最长时长 | 两端均为 **60 秒**，到达上限自动停止 | 两端均**无固定时长或帧数上限** |
| 目标采集帧率 | 12 fps | macOS 30 fps / Windows 24 fps |
| 音频 | 静音 | macOS 独立选择系统声音和麦克风（可同时录制）；Windows 静音 |
| 导出质量 | 原画 / 均衡 / 高压缩 | 原画 / 均衡 / 高压缩 |

- 实际采集帧率受屏幕变化、系统负载和编码能力影响；导出采用差异帧及时间戳处理，不代表固定播放帧率。
- MP4 长时间录制受可用磁盘空间、系统稳定性等实际资源限制，不代表无限存储。临时目录空间不足时会尝试安全停止并保存可恢复的内容。
- 原画、均衡和高压缩为质量档位，不是固定的文件体积百分比；尺寸、码率及帧数策略因格式而异。
- 导出失败时可重新选择目标路径；不要关闭程序或主动取消尚未保存的录制。异常断电、进程崩溃或写入失败时无法保证所有帧可恢复。
- 开始录制 GIF 或 MP4 时会直接保留截图中已添加的矩形、椭圆、箭头、画笔、文字、图片、马赛克、实心遮罩及水印，不会清空；录屏期间标注实时悬浮显示并同步合成到输出画面中。

### 3. 隐私遮罩和离线 OCR

- **像素马赛克**：采用像素化和随机色彩扰动降低视觉辨识度，不保证敏感内容绝对不可推断。
- **实心遮罩**：选择纯色彻底覆盖敏感区域；启用「高安全实心遮罩」可让录屏中的普通马赛克使用实心遮挡。处理密码、密钥、证件号码或个人信息时，建议使用实心遮罩。
- 预览中遮罩覆盖的敏感区域不应该被后续马赛克重新采样；导出前确认遮挡范围及最终文件。
- OCR 在本地执行。macOS 支持在未遮罩的图片内直接划选文字，也可打开提取文字面板；存在隐私遮罩时通过遮罩后的图像识别。Windows 则通过系统 OCR 提取并复制选区文字。

### 4. 水印

在「水印与录制」设置中分别为截图、GIF、MP4 开启水印，再选择一种内容类型：

- 文字：内容、字体、字号、颜色、描边；
- Emoji：表情和大小；
- 图片：本地图片文件及尺寸。

三类均可调整透明度和默认位置。截图工具栏中的「调整水印」仅影响本次位置和大小，不会修改默认配置，也不会绕过各格式的开启状态。未开启任何格式、内容为空或图片不可用时，调整按钮不可用，实际输出不会绘制占位符。菜单栏 / 托盘还提供总开关。

### 5. 快捷键与后台运行

| 场景 | macOS | Windows |
| :--- | :--- | :--- |
| 全局截图 | 默认未设置，可自定义或一键设为 `⌃⌘A` | `Ctrl + Alt + A` |
| 取消截图 | `Esc` | `Esc` |
| 撤销 / 重做标注 | `⌘Z` / `⇧⌘Z` | — |
| 退出应用 | `⌘Q` 或设置 / 菜单栏中的退出按钮 | 设置 / 托盘中的退出按钮 |

支持开机自启、是否在启动时显示设置窗口以及隐藏菜单栏 / 托盘图标。隐藏图标后重新打开应用可唤起设置，不需要重复启动进程。

## macOS 权限与签名

首次使用时，在「系统设置 → 隐私与安全性 → 录屏与系统录音」中允许 WeSnap 屏幕录制；不需要辅助功能权限。若需要录制系统音频，按系统提示授权。首次选择麦克风录制时需额外允许「麦克风」权限；未授权时保留截图选区并提示，不会自动改成静音录制。

当前构建使用本地或临时签名，不提供 Apple 付费公证。请确认下载来源和校验值，再按 macOS 的安全提示允许打开可信应用。

如果重新编译或升级后录屏权限失效，可在系统权限列表移除并重新添加 WeSnap，或重置该应用的屏幕录制授权后重新授权：

```bash
tccutil reset ScreenCapture com.wesnap.app
```

本地开发建议使用固定开发证书减少重复授权：

```bash
./scripts/setup-local-cert.sh
./scripts/package-dmg.sh
```

## 从源码构建

### macOS（Apple Silicon）

需要 Apple Silicon Mac、macOS 14+、Xcode 或 Command Line Tools。兼容基线为 Swift 5.10（Xcode 15.4）及以上；使用 Swift 5 语言模式、完整严格并发检查和 warnings-as-errors。

```bash
git clone https://github.com/bytedd/WeSnap.git
cd WeSnap

# 运行测试
./scripts/run-tests.sh

# 随机顺序重复运行及性能测试
./scripts/run-tests.sh --shuffle --repeat 2
./scripts/run-tests.sh --perf

# 构建 arm64 WeSnap.app
./build.sh

# 构建并生成 DMG / SHA-256
./scripts/package-dmg.sh
```

产物位于 `WeSnap.app` 和 `dist/`。

### Windows（x64）

需要 Windows 10/11 x64、.NET 8 SDK 和 PowerShell（推荐 PowerShell 7）。

```powershell
git clone https://github.com/bytedd/WeSnap.git
cd WeSnap

# 运行 Windows 自动化测试
dotnet test windows/Tests/WeSnap.Windows.Tests.csproj -c Release

# 构建独立 EXE
./scripts/build-windows.ps1 -Runtime win-x64

# 打包 ZIP / SHA-256
./scripts/package-windows.ps1 -Runtime win-x64
```

独立程序位于 `windows/publish/win-x64/WeSnap.exe`，压缩包位于 `dist/`。

## 自动化测试与发布

[CI 工作流](.github/workflows/build-dmg.yml) 分别在 macOS 和 Windows 原生 runner 上执行自动化测试及打包：

- macOS：模块化单元、集成、UI、系统服务及性能测试，验证 arm64 架构与应用签名。
- Windows：xUnit 测试覆盖配置、马赛克、水印、GIF 编码及 MP4 处理逻辑，生成独立 x64 ZIP。
- Pull Request：运行测试与打包，上传 Actions Artifacts，不发布 Release。
- `main` / `master` 推送：双平台构建成功后更新 `nightly` 预发布。
- `v*` 版本标签：双平台构建成功后创建正式 Release，附 DMG、ZIP 及各自 SHA-256。

自动化测试不等同于真实桌面验收；屏幕权限、多显示器 / 不同 DPI、休眠、系统音频、长时间录制及磁盘异常仍建议在原生设备上验证。

版本号由根目录 [VERSION](VERSION) 维护，具体发布变更见 [CHANGELOG.md](CHANGELOG.md)。

## 项目结构

```text
WeSnap/
├── Sources/                  # macOS SwiftUI / AppKit
│   ├── ScreenCaptureEngine.swift
│   ├── Recording/              # GIF / MP4、双音源混音、录制控制条
│   ├── Overlay/                # 截图选区、输入与交互
│   ├── Toolbar/                # 截图工具栏
│   ├── Annotations/            # 标注模型、图像导入与导出合成
│   ├── Watermark/              # 水印
│   ├── OCR/                    # 离线文字识别
│   ├── PreferencesWindow.swift   # SwiftUI 窗口桥接与生命周期
│   ├── PreferencesRootView.swift # SwiftUI 主设置界面
│   ├── MediaSettingsView.swift   # 水印与录制
│   └── MenuBarPanelView.swift    # SwiftUI 菜单栏面板
├── Tests/                    # macOS 测试与性能基准
├── windows/                  # Windows .NET 8 / WPF
│   ├── UI/                   # 截图、设置、录屏控制栏
│   ├── Services/             # OCR、录屏、马赛克、水印、快捷键
│   ├── Models/
│   └── Tests/                # xUnit 测试
├── scripts/                  # 两端构建、测试及打包脚本
├── Resources/                # macOS 应用资源
├── assets/                   # 应用图标与功能演示图
├── .github/workflows/        # 双平台 CI/CD
├── VERSION
└── LICENSE
```

## 贡献与开源协议

欢迎在 [Issues](https://github.com/bytedd/WeSnap/issues) 提交问题或功能建议，贡献指南见 [CONTRIBUTING.md](CONTRIBUTING.md)。

本项目使用 [MIT License](LICENSE)，与腾讯或微信官方没有关联。
