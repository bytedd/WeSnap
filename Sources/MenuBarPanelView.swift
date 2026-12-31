import AppKit
import SwiftUI

/// Holds the visible SwiftUI menu's state. The existing global watermark
/// policy remains shared with persistent settings and is never reset on close.
@MainActor
final class MenuBarPanelModel: ObservableObject {
    @Published private(set) var shortcutLabel = "未设置"
    @Published private(set) var watermarkEnabled = false
    @Published private(set) var enabledFormatCount = 0
    private var watermarkPolicy = WatermarkTogglePolicy()

    init() {
        if let saved = AppSettings.shared.rememberedWatermarkFormatMask {
            watermarkPolicy = WatermarkTogglePolicy(
                savedFormatMask: (saved.screenshot, saved.gif, saved.video)
            )
        }
    }

    var onCapture: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onOpenPermissions: (() -> Void)?
    var onQuit: (() -> Void)?

    func refresh() {
        shortcutLabel = HotKeyManager.shared.currentCombo?.displayString ?? "未设置"
        let config = AppSettings.shared.watermarkConfig
        if let saved = AppSettings.shared.rememberedWatermarkFormatMask {
            watermarkPolicy = WatermarkTogglePolicy(
                savedFormatMask: (saved.screenshot, saved.gif, saved.video)
            )
        } else {
            watermarkPolicy = WatermarkTogglePolicy()
        }
        watermarkEnabled = config.isAnyEnabled
        enabledFormatCount = [config.enabledForScreenshot, config.enabledForGIF, config.enabledForVideo].filter { $0 }.count
    }

    func setWatermarkEnabled(_ enabled: Bool) {
        var config = AppSettings.shared.watermarkConfig
        if !enabled, config.isAnyEnabled {
            AppSettings.shared.rememberedWatermarkFormatMask = WatermarkFormatMask(
                screenshot: config.enabledForScreenshot,
                gif: config.enabledForGIF,
                video: config.enabledForVideo
            )
        }
        watermarkPolicy.applyToggle(enabled: enabled, to: &config)
        AppSettings.shared.watermarkConfig = config
        refresh()
    }
}

@MainActor
struct MenuBarPanelView: View {
    @ObservedObject var model: MenuBarPanelModel
    private let primary = Color(nsColor: WeSnapTheme.textPrimary)
    private let secondary = Color(nsColor: WeSnapTheme.textSecondary)
    private let green = Color(nsColor: WeSnapTheme.green)

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "scissors")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(green)
                    .frame(width: 29, height: 29)
                    .background(green.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("WeSnap").font(.system(size: 13, weight: .semibold))
                    Text("截图与录屏工具").font(.system(size: 10.5)).foregroundStyle(secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)

            Divider().padding(.horizontal, 5)

            MenuPanelAction(title: "立即截图", symbol: "viewfinder", detail: model.shortcutLabel,
                            action: { model.onCapture?() })
                .accessibilityIdentifier("menu.capture")
            MenuPanelAction(title: "展开主界面", symbol: "gearshape",
                            action: { model.onOpenPreferences?() })
                .accessibilityIdentifier("menu.preferences")
            MenuPanelAction(title: "截图快捷键", symbol: "command", detail: model.shortcutLabel,
                            action: { model.onOpenPreferences?() })
                .accessibilityIdentifier("menu.shortcut")

            Divider().padding(.horizontal, 5)

            HStack(spacing: 9) {
                Image(systemName: "seal")
                    .foregroundStyle(model.watermarkEnabled ? green : secondary)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 19)
                VStack(alignment: .leading, spacing: 3) {
                    Text("水印").font(.system(size: 12, weight: .medium))
                    Text(model.watermarkEnabled ? "已启用 \(model.enabledFormatCount) 个格式" : "全部关闭")
                        .foregroundStyle(secondary).font(.system(size: 10.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Toggle("开启水印", isOn: Binding(get: { model.watermarkEnabled }, set: { model.setWatermarkEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityIdentifier("menu.watermark")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)

            Divider().padding(.horizontal, 5)
            MenuPanelAction(title: "屏幕录制权限设置", symbol: "checkmark.shield",
                            action: { model.onOpenPermissions?() })
                .accessibilityIdentifier("menu.permissions")
            MenuPanelAction(title: "退出 WeSnap", symbol: "power", destructive: true,
                            action: { model.onQuit?() })
                .accessibilityIdentifier("menu.quit")
        }
        .padding(8)
        .frame(width: 254)
        .fixedSize(horizontal: true, vertical: true)
        .foregroundStyle(primary)
        .tint(green)
        .environment(\.colorScheme, .light)
    }
}

@MainActor
private struct MenuPanelAction: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    var destructive = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 19)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer(minLength: 3)
                if let detail = detail {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(nsColor: WeSnapTheme.textSecondary))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(destructive ? Color(nsColor: WeSnapTheme.cancelRed) : Color(nsColor: WeSnapTheme.textPrimary))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Color(nsColor: WeSnapTheme.controlFill) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
