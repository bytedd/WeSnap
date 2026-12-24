import AppKit
import SwiftUI

enum PreferencesTab: String, CaseIterable {
    case general, media
}

@MainActor
final class PreferencesSettingsModel: ObservableObject {
    let media = MediaSettingsModel()
    let recorder = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 136, height: 30))

    @Published private(set) var selectedTab: PreferencesTab = .general
    @Published private(set) var launchAtLogin = false
    @Published private(set) var launchRequiresApproval = false
    @Published private(set) var showMainOnLaunch = true
    @Published private(set) var showMenuBar = true
    @Published private(set) var hasScreenPermission = false
    @Published private(set) var shortcut: HotKeyCombo?
    // Layout frames are recorded only as geometry, not user settings.
    private(set) var layoutFrames: [String: CGRect] = [:]
    var onTabChanged: (() -> Void)?
    var onCapture: (() -> Void)?
    var onQuit: (() -> Void)?

    init() {
        recorder.setAccessibilityIdentifier("prefs.shortcutRecorder")
        recorder.onShortcutChanged = { [weak self] combo in self?.shortcut = combo }
        refresh()
    }

    func refresh() {
        let settings = AppSettings.shared
        let launch = settings.launchAtLogin
        let approval = settings.launchAtLoginRequiresApproval
        let showMain = settings.showMainWindowOnLaunch
        let showIcon = settings.showMenuBarIcon
        let permitted = ScreenCaptureEngine.hasScreenRecordingPermission()
        if launchAtLogin != launch { launchAtLogin = launch }
        if launchRequiresApproval != approval { launchRequiresApproval = approval }
        if showMainOnLaunch != showMain { showMainOnLaunch = showMain }
        if showMenuBar != showIcon { showMenuBar = showIcon }
        if hasScreenPermission != permitted { hasScreenPermission = permitted }
        if !recorder.isRecording {
            let combo = HotKeyManager.shared.currentCombo
            if shortcut != combo {
                shortcut = combo
                recorder.setCombo(combo)
            }
        }
        media.refresh()
    }

    func selectTab(_ tab: PreferencesTab) {
        guard selectedTab != tab else { return }
        recorder.stopRecording(restorePrevious: true)
        onTabChanged?()
        // The settings stores and mounted views are already current. Tab changes
        // are presentation-only and must not reload config or force window layout.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedTab = tab
        }
    }

    func setLaunchAtLogin(_ value: Bool) {
        let result = AppSettings.shared.setLaunchAtLogin(value)
        launchAtLogin = AppSettings.shared.launchAtLogin
        launchRequiresApproval = AppSettings.shared.launchAtLoginRequiresApproval
        if let message = result.1 {
            ToastHUD.show(message, duration: 2.6)
        } else if result.0 {
            ToastHUD.show(value ? "已开启开机自动启动" : "已关闭开机自动启动")
        }
    }

    func setShowMainOnLaunch(_ value: Bool) {
        AppSettings.shared.showMainWindowOnLaunch = value
        showMainOnLaunch = value
    }

    func setShowMenuBar(_ value: Bool) {
        AppSettings.shared.showMenuBarIcon = value
        showMenuBar = value
        if !value {
            ToastHUD.show("已隐藏菜单栏图标，可从应用程序重新打开 WeSnap", duration: 2.5)
        }
    }

    func setDefaultShortcut() {
        recorder.stopRecording(restorePrevious: false)
        if HotKeyManager.shared.setWeChatShortcut() {
            shortcut = HotKeyManager.shared.currentCombo
            recorder.setCombo(shortcut)
            ToastHUD.show("已设为 ⌃⌘A（微信同款）")
        } else {
            shortcut = HotKeyManager.shared.currentCombo
            recorder.setCombo(shortcut)
            ToastHUD.show("⌃⌘A 已被其他应用占用，请选择其他快捷键", duration: 2.6)
        }
    }

    func openScreenRecordingPrefs() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func updateLayoutFrames(_ frames: [String: CGRect]) {
        layoutFrames = frames
    }
}

/// Testable layout coordinates from actual SwiftUI placement (not private
/// NSHostingView implementation details or frame estimates).
struct PreferencesLayoutKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

extension View {
    @MainActor
    func preferenceLayout(_ name: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: PreferencesLayoutKey.self,
                    value: [name: proxy.frame(in: .named("prefs.root"))])
            }
        }
    }
}

/// The one mature AppKit control remains responsible for local key event capture,
/// cancellation, Carbon registration and restoration on losing focus.
@MainActor
private struct ShortcutRecorderBridge: NSViewRepresentable {
    let recorder: ShortcutRecorderView
    func makeNSView(context: Context) -> ShortcutRecorderView { recorder }
    func updateNSView(_ nsView: ShortcutRecorderView, context: Context) {}
}

@MainActor
struct PreferencesRootView: View {
    @ObservedObject var model: PreferencesSettingsModel
    private let green = Color(nsColor: WeSnapTheme.green)
    private let primary = Color(nsColor: WeSnapTheme.textPrimary)
    private let secondary = Color(nsColor: WeSnapTheme.textSecondary)
    private let card = Color(nsColor: WeSnapTheme.groupedCardBg)
    private let border = Color(nsColor: WeSnapTheme.groupedCardBorder)
    private let page = Color(nsColor: WeSnapTheme.pageBg)

    var body: some View {
        let layoutModel = model
        VStack(spacing: 0) {
            VStack(spacing: 11) {
                header.preferenceLayout("header")
                Picker("设置页面", selection: Binding(get: { model.selectedTab }, set: { model.selectTab($0) })) {
                    Text("通用设置").tag(PreferencesTab.general)
                    Text("水印与录制").tag(PreferencesTab.media)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)
                .accessibilityIdentifier("prefs.tabControl")
                .preferenceLayout("tabs")
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // Keep both pages mounted so native shortcut recording, the watermark
            // renderer, scroll positions and editor state survive tab changes.
            // Invisible content does not receive mouse or accessibility actions.
            ZStack {
                generalPage
                    .opacity(model.selectedTab == .general ? 1 : 0)
                    .allowsHitTesting(model.selectedTab == .general)
                    .accessibilityHidden(model.selectedTab != .general)
                MediaSettingsView(model: model.media)
                    .opacity(model.selectedTab == .media ? 1 : 0)
                    .allowsHitTesting(model.selectedTab == .media)
                    .accessibilityHidden(model.selectedTab != .media)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { transaction in transaction.animation = nil }
            .preferenceLayout("page")

            footer.preferenceLayout("footer")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: "prefs.root")
        .background(page)
        .foregroundStyle(primary)
        .tint(green)
        .environment(\.colorScheme, .light)
        .onPreferenceChange(PreferencesLayoutKey.self) { frames in
            if Thread.isMainThread {
                MainActor.assumeIsolated { layoutModel.updateLayoutFrames(frames) }
            } else {
                Task { @MainActor in layoutModel.updateLayoutFrames(frames) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 42, height: 42)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("WeSnap").font(.system(size: 17, weight: .semibold))
                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0") · 截图、录屏、离线 OCR 与安全马赛克")
                    .font(.system(size: 11.5))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { model.onCapture?() } label: {
                Text("立即截图")
                    .foregroundStyle(Color(nsColor: NSColor(srgbRed: 0.02, green: 0.43, blue: 0.24, alpha: 1)))
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(green.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(green.opacity(0.25), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("prefs.captureNow")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border, lineWidth: 0.75))
    }

    private var generalPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    sectionTitle("启动与显示")
                    groupCard {
                        settingRow(title: "开机自动启动", subtitle: model.launchRequiresApproval ? "请在系统设置的登录项中允许 WeSnap" : "登录 macOS 时自动在后台启动",
                                   symbol: "power", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                        divider
                        settingRow(title: "开机启动时展示主界面", subtitle: "关闭后静默运行，重新打开应用可唤起设置",
                                   symbol: "macwindow", isOn: Binding(get: { model.showMainOnLaunch }, set: { model.setShowMainOnLaunch($0) }))
                        divider
                        settingRow(title: "在菜单栏显示图标", subtitle: "隐藏后仍可使用快捷键和应用程序入口",
                                   symbol: "menubarrectangle", isOn: Binding(get: { model.showMenuBar }, set: { model.setShowMenuBar($0) }))
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    sectionTitle("全局截图快捷键")
                    groupCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 9) {
                                iconTile("command")
                                Text("开始截图").font(.system(size: 12.5, weight: .semibold))
                                Spacer(minLength: 3)
                                ShortcutRecorderBridge(recorder: model.recorder)
                                    .frame(width: 136, height: 30)
                                    .preferenceLayout("shortcutRecorder")
                                Button(model.shortcut?.isWeChatDefault == true ? "已设 ⌃⌘A" : "设为 ⌃⌘A") {
                                    model.setDefaultShortcut()
                                }
                                .controlSize(.small)
                                .disabled(model.shortcut?.isWeChatDefault == true)
                                .accessibilityIdentifier("prefs.defaultShortcutBtn")
                            }
                            Text("点击快捷键框直接录制，或一键设置微信同款快捷键。")
                                .font(.system(size: 11))
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    sectionTitle("系统权限")
                    groupCard {
                        HStack(spacing: 10) {
                            iconTile("record.circle")
                            VStack(alignment: .leading, spacing: 3) {
                                Text("屏幕录制权限").font(.system(size: 12.5, weight: .semibold))
                                Text("截图与录屏必需").font(.system(size: 11)).foregroundStyle(secondary)
                            }
                            Spacer()
                            Text(model.hasScreenPermission ? "已授权" : "未授权")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(model.hasScreenPermission ? Color(nsColor: NSColor(srgbRed: 0.02, green: 0.43, blue: 0.24, alpha: 1)) : Color(nsColor: WeSnapTheme.cancelRed))
                            Button("打开设置…") { model.openScreenRecordingPrefs() }
                                .controlSize(.small)
                        }
                        .padding(14)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Text("隐藏菜单栏图标后，也可随时从此处退出 WeSnap")
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button { model.onQuit?() } label: {
                    Text("退出 WeSnap")
                        .foregroundStyle(Color(nsColor: WeSnapTheme.cancelRed))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("prefs.quitButton")
                .preferenceLayout("quit")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .padding(.horizontal, 4)
    }

    private var divider: some View { Divider().padding(.horizontal, 14) }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 5)
    }

    private func groupCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(card, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(border, lineWidth: 0.75))
    }

    private func iconTile(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color(nsColor: WeSnapTheme.iconNormal))
            .frame(width: 31, height: 31)
            .background(Color(nsColor: WeSnapTheme.controlFill), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    private func settingRow(title: String, subtitle: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            iconTile(symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(Text(title))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
