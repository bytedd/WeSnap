# 贡献指南 (Contributing to WeSnap)

感谢你对 **WeSnap** 的关注！欢迎通过 Issue 反馈问题、提出功能建议，或直接提交 Pull Request。

## 开发环境

- Apple Silicon Mac（arm64），macOS 14.0 Sonoma 或更高版本
- Xcode 或 Command Line Tools（`xcode-select --install`），目标兼容基线为 Swift 5.10 及以上

## 本地开发与验证

```bash
# 编译 Apple Silicon arm64
./build.sh

# 编译 arm64 并打包 DMG
./scripts/package-dmg.sh
```

## 提交规范

- 遵循 [Conventional Commits](https://www.conventionalcommits.org/)：`feat:`、`fix:`、`docs:`、`refactor:`、`chore:`
- 提交 PR 前请确保 `./build.sh` 无编译错误与警告
- 如修改了应用图标 `assets/icon.png`，脚本会自动重新生成 `Resources/AppIcon.icns`
