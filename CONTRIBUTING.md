# 贡献指南 (Contributing to WeSnap)

感谢你对 **WeSnap** 的关注！欢迎通过 Issue 反馈问题、提出功能建议，或直接提交 Pull Request。

## 开发环境

- macOS 14.0 Sonoma 或更高版本
- Xcode Command Line Tools（`xcode-select --install`）

## 本地开发与验证

```bash
# 编译本机架构快速调试
ARCH=$(uname -m) ./build.sh

# 编译 Universal Binary 并打包 DMG
./scripts/package-dmg.sh
```

## 提交规范

- 遵循 [Conventional Commits](https://www.conventionalcommits.org/)：`feat:`、`fix:`、`docs:`、`refactor:`、`chore:`
- 提交 PR 前请确保 `./build.sh` 无编译错误与警告
- 如修改了应用图标 `assets/icon.png`，脚本会自动重新生成 `Resources/AppIcon.icns`
