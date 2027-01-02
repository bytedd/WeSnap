<div align="center">
  <img src="assets/icon.png" width="112" height="112" alt="WeSnap Logo" />
  <h1>WeSnap</h1>
  <p><strong>轻量、原生、离线的 macOS 与 Windows 截图录屏工具</strong></p>
  <p>截图 · 图文标注 · 隐私遮罩 · GIF / MP4 录屏 · 双音源 · 离线 OCR · 水印</p>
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

> **English:** WeSnap is a free, open-source, native screenshot and screen recording utility for Apple Silicon Macs (macOS 14+) and Windows 10/11 x64. It supports regional capture, privacy masks, GIF and MP4 recording, offline OCR, and customizable watermarks. macOS also supports editable line/polyline, emoji and image annotations, microphone and system audio recording, in-image text selection, and pinned screenshots. WeSnap is not affiliated with Tencent or WeChat.

## 功能演示

这些是由 [原生截图工作流](https://github.com/bytedd/WeSnap/actions/runs/53124434978) 在 Mac / Windows 上运行当前源码的真实控件、使用虚构样例生成的界面，不读取个人文件，也不真正录制麦克风。测试壳标题栏可能显示资源模板中的版本号，正式安装包以 Release 为准。设计原稿另外列出。

### macOS 截图与编辑

**区域截图、箭头与矩形标注、隐私遮罩、水印**

<div align="center"><img src="assets/demo-macos-annotation-privacy.png" alt="原生 macOS 截图选区、箭头、矩形、马赛克与实心遮罩，含实际工具栏" width="850" /></div>

**图片标注与控制点编辑**：选择本地图片后可移动、四角等比缩放、右键复制/删除、撤销重做，保存时一起合成。

<div align="center"><img src="assets/demo-macos-annotation-image.png" alt="原生图片标注，图像右上角有缩放控制点，显示真实选区和工具栏" width="850" /></div>

| 直线 / 连续折线、自由画笔 | Emoji 选择与放置 |
| :---: | :---: |
| <img src="assets/demo-macos-annotation-line.png" alt="水平、垂直、斜线、连续折线工具及样式栏" width="480" /> | <img src="assets/demo-macos-annotation-emoji.png" alt="原生 Emoji 工具栏，例图中含表情与标注" width="480" /> |

| 选择截图完成方式、快捷键及权限 | 水印实时预览与 MP4 双音源设置 |
| :---: | :---: |
| <img src="assets/demo-macos-general.png" alt="SwiftUI 通用设置，独立双击和回车完成开关" width="350" /> | <img src="assets/demo-macos-watermark-recording.png" alt="SwiftUI 水印预览、三种格式开关、独立系统声音和麦克风设置、音频输入" width="350" /> |

| 菜单栏：水印、完成方式、音源快捷开关 | 离线 OCR：全文提取与复制 |
| :---: | :---: |
| <img src="assets/demo-macos-menu.png" alt="原生菜单栏面板，显示双击和回车完成截图，水印及系统声音和麦克风" width="254" /> | <img src="assets/demo-macos-ocr.png" alt="Vision OCR 原生提取文字面板" width="340" /> |

**悬浮贴图置顶**：标注和水印一起保留，可拖动、缩放、调整透明度并复制保存。

<div align="center"><img src="assets/demo-macos-pinned.png" alt="原生置顶贴图窗口及合成后的标注" width="490" /></div>

### macOS 录屏控制条

| GIF 60 秒进度条 | MP4 静音 |
| :---: | :---: |
| <img src="assets/demo-macos-hud-gif.png" alt="原生 GIF 录制浮动控制条与 60 秒进度" width="446" /> | <img src="assets/demo-macos-hud-mp4-silent.png" alt="原生 MP4 录制系统和麦克风均关闭" width="474" /> |
| **MP4 仅系统声音** | **MP4 仅麦克风** |
| <img src="assets/demo-macos-hud-mp4-system.png" alt="扬声器开启，麦克风关闭" width="474" /> | <img src="assets/demo-macos-hud-mp4-microphone.png" alt="扬声器关闭，麦克风开启" width="474" /> |
| **MP4 双音源混录** | |
| <img src="assets/demo-macos-hud-mp4-mixed.png" alt="系统声音和麦克风均开启" width="474" /> | |

### Windows 原生界面与录屏

| 通用设置（WPF） | 水印与录制（WPF） |
| :---: | :---: |
| <img src="assets/demo-windows-general.png" alt="Windows 通用设置和全局截图快捷键" width="340" /> | <img src="assets/demo-windows-media.png" alt="Windows 水印实时预览、格式开关和录制隐私设置" width="340" /> |
| **GIF 录屏控制条** | **MP4 静音控制条** |
| <img src="assets/demo-windows-hud-gif.png" alt="Windows 原生 GIF HUD" width="474" /> | <img src="assets/demo-windows-hud-mp4-silent.png" alt="Windows 原生 MP4 静音 HUD" width="474" /> |

<details>
<summary>查看设计原稿（非运行截图）</summary>

**MP4 双音源与录制交互原稿**

<div align="center"><img src="assets/design-macos-audio-interaction.png" alt="双音源：设置面板、菜单栏快捷切换与本次录制音源状态的交互设计稿" width="850" /></div>

设计稿表达默认设置、单次录制和录制状态的关系；正式实现通过「录制选区」菜单选择四种 MP4 音源，录制浮动条显示锁定的两个音源状态。

**水印设置原始设计**

<div align="center"><img src="assets/design-macos-watermark-settings.png" alt="水印设置原始设计稿：三个格式、实时预览、内容、位置与透明度" width="550" /></div>

**双平台录屏浮动控制条早期设计规范**

<div align="center"><img src="assets/recording-hud-redesign.jpg" alt="WeSnap 双平台录屏浮动控制条早期设计规范" width="850" /></div>

</details>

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

两个平台均使用原生实现；下表明确区分 Mac 的完整编辑器及 Windows 的轻量截屏与隐私遮罩。

| 功能 | macOS (Apple Silicon) | Windows (x64) |
| :--- | :--- | :--- |
| 自由框选、PNG 保存、复制到剪贴板 | ✅ | ✅ |
| 智能窗口识别、移动/八方向缩放选区 | ✅ | 自由框选、可重新框选 |
| 放大镜与实时 HEX 取色 | ✅ | — |
| 矩形、椭圆、箭头、画笔、文字标注 | ✅ | — |
| 水平/垂直/自由直线、连续折线 | ✅ 可编辑端点与顶点 | — |
| Emoji 标注 | ✅ 点击放置或拖拽定尺寸 | — |
| 本地图片标注 | ✅ 导入、拖动、四角等比缩放 | — |
| 标注移动、控制点编辑、右键复制/删除、撤销/重做 | ✅ | — |
| 可移动截图工具栏 | ✅ 拖拽抓手 | — |
| 双击/回车完成截图 | ✅ 独立开关，默认开启 | 工具栏完成按钮 |
| 像素马赛克、彩色实心遮罩 | ✅ 画笔涂抹 | ✅ 矩形遮罩 |
| 离线 OCR | ✅ Vision，图片内直接划选、全文面板 | ✅ Windows OCR，识别选区并复制文本 |
| 悬浮贴图置顶 | ✅ | — |
| GIF 区域录屏（静音） | ✅ 最长 60 秒 | ✅ 最长 60 秒 |
| MP4 区域录屏（静音） | ✅ 无固定时长上限 | ✅ 无固定时长上限 |
| MP4 系统音频 | ✅ 可选 | 暂不支持 |
| MP4 麦克风 | ✅ 可选输入设备，可与系统声音混录 | 暂不支持 |
| 可拖动录屏控制条、录制状态和安全停止 | ✅ | ✅ |
| 录屏叠层 | ✅ 普通标注、隐私遮罩、水印 | ✅ 矩形遮罩、水印 |
| 文字 / Emoji / 图片水印，分格式启用、实时预览 | ✅ | ✅ |
| 系统托盘 / 菜单栏、开机自启、后台运行 | ✅ | ✅ |
| 全局截图快捷键 | ✅ 自定义 | 固定 Ctrl + Alt + A |

录屏、离线 OCR 与水印是双平台共用能力；高级绘图、贴图置顶和双音源录制目前仅在 macOS 提供。

## 使用指南

### 1. 截图与标注

1. 通过菜单栏 / 系统托盘、设置中的「立即截图」或全局快捷键唤起截图。
2. 拖动鼠标选择区域。macOS 也支持悬停高亮窗口、单击锁定窗口，选区可继续移动或缩放。
   - macOS 默认双击选区空白处或按回车键完成并复制截图；两项可在「通用设置 → 截图完成方式」或菜单栏独立关闭，关闭后仍可点击完成按钮。文字编辑、OCR 文本选择及连续折线结束操作不受影响。
3. 使用工具栏绘制标注、处理敏感内容、提取文字或开始录屏。Mac 可按住工具栏左侧六点抓手调整位置；Windows 重新框选时会清空本次遮罩与水印位置覆盖。
4. 点击「复制」（Windows 为「完成」）复制截图，或点击「保存」导出 PNG；取消保存可返回截图编辑。macOS 的 Esc 优先收起当前工具面板，再退出截图。

#### macOS 完整截图编辑器

| 工具 | 操作方式 |
| :--- | :--- |
| 矩形、椭圆、箭头 | 绘制后悬停主体可移动；拖动矩形四角、椭圆边缘中点、箭头端点进行调整 |
| 直线 / 折线 | 水平、垂直、自由斜线（Shift 吸附水平/垂直/45°）；连续折线逐点点击，双击、Return 或右键结束，Esc 放弃未提交折线，⌘Z 回退顶点；端点和顶点均可拖动 |
| 画笔、文字 | 绘制自由线条；文字可双击原地重新编辑，拖动四角可调整字号（10–144 pt）；编辑中撤销优先作用于文字 |
| Emoji | 点击「插入内容」选择 60 个常用表情之一；点击放置或按住拖拽定尺寸，完成后返回普通编辑状态；移动和等比缩放 |
| 插入图片 | 「插入内容」→「插入本地图片…」导入 PNG/JPEG/HEIC/TIFF/WebP/GIF 首帧/BMP，居中放置并保留透明度；可拖动、四角等比缩放、右键复制/删除；最长边大于 4096 像素时会降采样。图片数据留在本地，不是水印 |
| 标注编辑 | 在「编辑选项」中开启或关闭「允许拖动标注」；悬停控制点可直接拖拽；右键复制/删除，⌘Z / ⇧⌘Z 撤销重做；也可从「编辑选项」打开主界面，存在未保存编辑时会先确认 |
| 截图完成 | 双击选区空白处、Return/小键盘 Enter 各自可独立关闭（默认开启）；右键空白不销毁已建立的选区；始终可点击「复制」或「保存」 |
| 贴图置顶 | 将截图钉到桌面，拖动位置、滚轮缩放、右键调整透明度、复制、保存或离线 OCR |

标注支持三档线宽/字号和六种颜色。插入的图片、Emoji 和线条均通过正常标注合成路径导出，非仅预览占位。

### 2. GIF 与 MP4 区域录屏

在截图界面框选区域后，macOS 点击「录制选区」选择 GIF 或 MP4，Windows 点击「录 GIF」或「录 MP4」。浮动控制条可拖拽，实时显示格式、计时和 GIF 的 60 秒进度，并提供「停止保存」与「取消」。

**macOS MP4 音频**：在「水印与录制」和菜单栏分别设置系统声音、麦克风的默认开关（首次使用均关闭）。启用麦克风后可选系统默认输入设备或指定设备；录制前点击视频按钮，可从四种模式临时选择，本次不修改默认值，录制开始后锁定音源，并用扬声器/麦克风图标显示状态。

| 模式 | 系统声音 | 麦克风 |
| :--- | :---: | :---: |
| 静音 | 关 | 关 |
| 系统声音 | 开 | 关 |
| 麦克风 | 关 | 开 |
| 双音源混录 | 开 | 开 |

双音源统一时间戳并同步混合为一条 AAC 音轨。授权被拒绝会提示；录制中发生设备断开或异常会尝试停止并保留已录内容。Windows MP4 与两端 GIF 始终静音。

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
- 录屏保留截图中的标注、隐私遮罩及本次水印位置：Mac 支持矩形、椭圆、箭头、直线/折线、画笔、文字、Emoji、图片；Windows 支持矩形遮罩和水印。录屏时将叠层同步合成到输出画面。

### 3. 隐私遮罩和离线 OCR

- **像素马赛克**：采用像素化和随机色彩扰动降低视觉辨识度，不保证敏感内容绝对不可推断。
- **实心遮罩**：选择纯色彻底覆盖敏感区域；启用「高安全实心遮罩」可将普通马赛克改为实心遮挡（Mac 作用于录屏，Windows 作用于截图与录屏）。处理密码、密钥、证件号码或个人信息时，建议使用实心遮罩。
- 预览中遮罩覆盖的敏感区域不应该被后续马赛克重新采样；导出前确认遮挡范围及最终文件。
- OCR 在本地执行。Mac 悬停文字时可直接拖选单行或多行、双击选中整行，也可打开全文提取面板；隐私遮罩区域先按实心遮挡再识别。OCR 针对冻结截图，而非额外插入的图片、普通标注或水印。Windows 识别选区、不包含水印且对遮罩使用实心遮挡，识别成功后自动复制文本；需要安装 Windows OCR 语言包。

### 4. 水印

在「水印与录制」设置中分别为截图、GIF、MP4 开启水印，再选择一种内容类型：

- 文字：内容、字体、字号、颜色、描边；
- Emoji：表情和大小；
- 图片：本地图片文件及尺寸。

三类均可调整透明度和默认位置。截图工具栏中的「调整水印」（macOS 位于「编辑选项」中）仅影响本次位置和大小，不会修改默认配置，也不会绕过各格式的开启状态。未开启任何格式、内容为空或图片不可用时，调整操作不可用，实际输出不会绘制占位符。菜单栏 / 托盘还提供总开关。

### 5. 快捷键与后台运行

| 场景 | macOS | Windows |
| :--- | :--- | :--- |
| 全局截图 | 默认未设置，可自定义或一键设为 `⌃⌘A` | `Ctrl + Alt + A` |
| 双击/回车完成截图 | 默认开启，可在菜单栏/设置中分别关闭 | 「完成」按钮 |
| 取消截图 | `Esc`（优先取消折线草稿、关闭工具面板） | `Esc` |
| 撤销 / 重做标注 | `⌘Z` / `⇧⌘Z` | — |
| 退出应用 | `⌘Q` 或设置 / 菜单栏中的退出按钮 | 设置 / 托盘中的退出按钮 |

支持开机自启、启动时是否显示主界面、菜单栏/托盘显隐。隐藏图标后重新打开应用可唤起设置，不需要重复启动进程。Mac 菜单栏提供立即截图、展开主界面、双击/回车完成开关、水印总开关、系统声音/麦克风默认开关、权限设置及退出。Windows 托盘提供立即截图、设置、水印总开关与退出；固定热键为 Ctrl + Alt + A。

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

自动化测试不等同于真实桌面验收；屏幕与麦克风权限、多显示器/不同 DPI、休眠、系统音频和麦克风、长时间录制音画同步及磁盘异常仍建议在原生设备上验证。Mac 可运行 `./scripts/run-undo-e2e.sh` 检查真实键盘输入。原生界面演示由 [README 截图工作流](.github/workflows/native-demo.yml) 使用真实控件和虚构样例生成。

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
