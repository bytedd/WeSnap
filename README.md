<div align="center">
  <img src="assets/icon.png" width="128" height="128" alt="WeSnap Logo" />
  <h1>WeSnap</h1>
  <p><strong>轻量、纯粹、完全离线的 macOS 微信风格原生截图工具</strong></p>
  <p>截屏 · 标注 · 马赛克 · 离线 OCR · 悬浮贴图</p>
  <p>
    <a href="https://github.com/bytedd/WeSnap/releases"><img src="https://img.shields.io/github/v/release/bytedd/WeSnap?display_name=tag&label=release&color=2ea44f" alt="Release" /></a>
    <a href="https://github.com/bytedd/WeSnap/actions/workflows/build-dmg.yml"><img src="https://img.shields.io/github/actions/workflow/status/bytedd/WeSnap/build-dmg.yml?branch=main&label=build" alt="Build" /></a>
    <a href="https://github.com/bytedd/WeSnap/blob/main/LICENSE"><img src="https://img.shields.io/github/license/bytedd/WeSnap?color=blue" alt="MIT License" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-black?logo=apple" alt="macOS 14.0+" />
    <a href="https://github.com/bytedd/WeSnap/stargazers"><img src="https://img.shields.io/github/stars/bytedd/WeSnap?style=social" alt="GitHub Stars" /></a>
  </p>
</div>

---

WeSnap 是一款使用 **纯原生 Swift + AppKit** 开发的 macOS 系统级截图工具，复刻了微信截图的核心交互体验，并内置**离线 OCR 提取文字（自动换行且保留原排版）**、**悬浮贴图置顶**与**现代化设置控制面板**。无需联网、不依赖云端 AI、仅需单一「屏幕录制」权限，无第三方框架臃肿体积，开箱即用。

> **English:** WeSnap is a lightweight, fully offline screenshot, annotation, and OCR utility for Apple Silicon Macs running macOS 14+, built with native Swift and AppKit. No cloud, no Electron, no third-party frameworks. If you find it useful, a ⭐ helps others discover it.
>
> **WeSnap** 是一款开源免费、纯原生、完全离线的 macOS 截图与标注工具：支持微信风格框选截图、马赛克、箭头与文字标注、离线 OCR 文字识别、贴图置顶，适合注重隐私与效率的 macOS 用户。与腾讯 / 微信官方无关，仅致敬其交互体验。

## 为什么选择 WeSnap

- **原生轻量**：纯 Swift + AppKit，仅面向 Apple Silicon 的原生 arm64 二进制，无 Electron、无第三方运行时。
- **隐私优先**：截屏、马赛克、OCR 全部在本机完成，不上传截图、不调用云端 AI，断网也能用。
- **顺手高效**：微信风格选区与标注、放大镜取色、离线 OCR 自动换行、贴图置顶对照，截图后的每一步都不用切换应用。
- **开源免费**：MIT License，源码完整开放，一行命令即可自行编译，欢迎 Issue 与 PR。

## 系统要求

| 项目 | 要求 |
| :--- | :--- |
| **最低系统版本** | **macOS 14.0 (Sonoma) 及以上**（基于苹果原生 `ScreenCaptureKit` 截屏接口与 `Vision` 离线文字识别框架） |
| **支持芯片架构** | **Apple Silicon（arm64，M 系列）**，不支持 Intel Mac |
| **系统权限** | **仅需「屏幕录制」权限**（无需辅助功能权限） |
| **网络要求** | **完全离线运行**（所有截屏、马赛克与 OCR 均在本机完成） |

## 核心功能

- **智能选区与零开销像素取色**：鼠标悬停自动识别窗口高亮，单击选中或拖拽自由框选；支持 8 方向精准缩放与拖拽移动；自带 O(1) 像素放大镜实时显示光标处 HEX 色值。
- **微信风格纯白浅色标注工具栏**：矩形、椭圆、箭头、画笔、按需渲染马赛克（纯 CoreGraphics 像素化）、文字输入；支持 3 档粗细/字号、6 种经典配色与无限步撤销/重做；鼠标悬停按钮 **1 秒**自动弹出中文功能说明气泡。
- **图片文字直接划选复制（Live Text 风格）+ 离线提取文字面板**：选区完成后自动在后台离线调用 macOS Vision 框架识别中英文文字位置；鼠标移到截图文字上自动切换为编辑光标（I-beam），可直接在图片上拖动高亮划选（支持单行、跨多行、反向拖选及双击选中整行）并点击浮动 **「复制文字」** 一键复制；点击工具栏「提取文字」可瞬间复用结果展开右侧完整面板，**完整自动换行不截断**并保留原段落与缩进。
- **悬浮贴图置顶**：将截图钉在桌面最上层方便对照，支持拖拽、滚轮缩放（25%–400%）、右键调整透明度/复制/保存/提取文字。
- **系统级设置面板与无感后台模式**：
  - **开机自动启动**：基于原生 `SMAppService.mainApp` 注册登录项。
  - **开机启动时是否展示主界面**：关闭后开机静默驻留后台。
  - **是否在菜单栏显示图标**：关闭后隐藏菜单栏图标，作为系统级隐形截图工具运行；随时在「应用程序」或 Spotlight 点开 WeSnap 即可唤起设置面板。
  - **现代 macOS 快捷键录制器**：默认未设置快捷键，点击录制框直接按下任意组合键即可生效；旁边提供 **`设为 ⌃⌘A`** 一键按钮快速设为微信同款快捷键。

## 快捷键一览

为避免与系统或其他应用产生快捷键冲突，WeSnap 全软件仅保留两项快捷键：

| 场景 | 快捷键 | 说明 |
| :--- | :--- | :--- |
| 全局截图 | 自定义（可一键设为 `⌃⌘A`） | 唤起截图（在设置面板中点击录制，默认未设置） |
| 主界面 | `⌘Q` | 标准 macOS 退出快捷键，彻底退出 WeSnap |

## 安装与使用

### 方式一：下载 DMG 安装包（推荐）

1. 前往本仓库右侧的 **Releases** 页面，或进入 **Actions → Build & Package DMG** 下载最新构建的 `WeSnap-v*.dmg`。
2. 双击打开 `.dmg`，将 **WeSnap.app** 拖入 **Applications（应用程序）** 文件夹。
3. 首次打开若遇到 macOS 提示“无法验证开发者”（开源项目未购买 Apple 付费公证签名），在终端执行一次以下命令即可正常打开：

```bash
xattr -cr /Applications/WeSnap.app
```

### 方式二：本地源码编译与打包 DMG

需要 Apple Silicon Mac，并安装 Xcode 或 Xcode Command Line Tools（`xcode-select --install`）。目标兼容基线为 Swift 5.10（Xcode 15.4）及以上。安装 DMG 无需安装开发工具。

```bash
git clone https://github.com/bytedd/WeSnap.git
cd WeSnap

# 运行自动化单元测试
./scripts/run-tests.sh

# 仅编译 WeSnap.app（Apple Silicon arm64）
./build.sh

# 编译并打包为可分发的 .dmg（输出至 dist/ 目录）
./scripts/package-dmg.sh
```

> 仅构建 arm64，已不再生成 Intel 或 Universal Binary。

## 首次使用权限配置

只需开启一项权限：打开「系统设置 → 隐私与安全性 → 录屏与系统录音」，勾选 **WeSnap** 即可。

### 升级或重新编译后仍提示无权限怎么办？

macOS 会将权限绑定到应用签名指纹。使用临时签名（`-`）重新编译覆盖安装后，系统设置里开关虽仍亮着但指向旧版本，可任选以下方式处理：

- **一次性刷新**：在「录屏与系统录音」中选中 WeSnap 点左下角 **`-`** 删除后再点 **`+`** 重新添加，或在终端执行：
  ```bash
  tccutil reset ScreenCapture com.wesnap.app
  ```
- **本地开发一劳永逸（推荐）**：执行一次本地证书初始化脚本创建 `WeSnap Dev` 代码签名证书，之后每次运行 `./build.sh` 或 `./scripts/package-dmg.sh` 都会自动使用同一证书签名，**重编译覆盖安装永不丢权限**：
  ```bash
  ./scripts/setup-local-cert.sh
  ./scripts/package-dmg.sh
  ```

## 自动化打包与版本管理（CI/CD）

本仓库内置 [`.github/workflows/build-dmg.yml`](.github/workflows/build-dmg.yml)，所有版本号统一由根目录 [`VERSION`](VERSION) 文件维护：

- **每次推送到 `main` 分支**：GitHub Actions 自动在 macOS arm64 runner 上编译 Apple Silicon 二进制、运行测试、打包 `.dmg` 与 `.sha256` 校验文件，既上传为 **Actions Artifact**，也自动更新 `nightly` 预发布版本中的最新 DMG。
- **推送版本标签（如 `v1.0.0`）**：自动创建正式 **GitHub Release** 并附上对应版本号的 `.dmg` 安装包与 SHA-256 校验值。

发布新版本只需三步：

```bash
echo "1.1.0" > VERSION
git commit -am "chore: bump version to 1.1.0"
git tag v1.1.0 && git push origin main --tags
```

## 项目结构

```text
WeSnap/
├── Sources/                      # 纯 Swift + AppKit 源码
│   ├── main.swift                # 应用入口
│   ├── AppDelegate.swift         # 菜单栏、权限检测、设置项与生命周期管理
│   ├── WeSnapTheme.swift         # 统一微信浅色设计系统、共享色彩空间与 O(1) 像素取色器
│   ├── PreferencesWindow.swift   # 现代化设置控制面板与快捷键录制器
│   ├── HotKeyManager.swift       # Carbon 全局快捷键管理与持久化
│   ├── ScreenCaptureEngine.swift # ScreenCaptureKit 截屏、窗口检测与 ToastHUD
│   ├── OverlayWindow.swift       # 全屏选区、Live Text 直接划选、放大镜取色与标注交互
│   ├── ToolbarView.swift         # 微信风格浮动工具栏、样式子栏与 1 秒悬停提示气泡
│   ├── AnnotationModels.swift    # 标注模型、O(1) 零拷贝裁剪、紧凑马赛克与 ImageIO 导出
│   ├── OCREngine.swift           # Vision 离线字符级 OCR（串行防竞态）与自动换行侧边栏
│   └── PinnedWindow.swift        # 悬浮置顶贴图窗口
├── Tests/                        # 自动化单元测试套件
│   └── WeSnapTests.swift         # 渲染、马赛克、ImageIO、取色器、OCR 排版与快捷键测试
├── Resources/                    # Info.plist 与生成的 AppIcon.icns
├── assets/                       # 高清透明源图标 icon.png
├── scripts/                      # 图标生成、本地证书初始化、测试与 DMG 打包脚本
├── .github/workflows/            # GitHub Actions 自动编译打包 DMG
├── VERSION                       # 统一版本号来源
├── build.sh                      # 一键编译打包 .app
└── LICENSE                       # MIT License
```

## 参与贡献与开源协议

欢迎提交 Issue 或 Pull Request，详情请参阅 [CONTRIBUTING.md](CONTRIBUTING.md)。  
本项目基于 [MIT License](LICENSE) 开源。

## 关键词 / Keywords

`macOS 截图工具` · `微信截图` · `截屏软件` · `离线 OCR` · `文字识别` · `屏幕标注` · `马赛克` · `贴图置顶` · `Swift` · `AppKit` · `ScreenCaptureKit` · `Vision` · `Apple Silicon` · `开源免费` · `隐私安全` · `macOS screenshot tool` · `offline OCR` · `annotation` · `open source`
