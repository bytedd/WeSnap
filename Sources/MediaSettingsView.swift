import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The settings page's sole adapter to the existing persistent configuration.
/// No independent preference store, capture engine state, or per-session override.
@MainActor
final class MediaSettingsModel: ObservableObject {
    @Published private(set) var watermark: WatermarkConfig
    @Published private(set) var recordSystemAudio: Bool
    @Published private(set) var recordMicrophone: Bool
    @Published private(set) var microphoneDeviceID: String?
    @Published private(set) var microphoneDevices: [RecordingMicrophoneDevice] = []
    @Published private(set) var solidMosaicMode: Bool

    init() {
        let settings = AppSettings.shared
        watermark = settings.watermarkConfig
        recordSystemAudio = settings.recordSystemAudio
        recordMicrophone = settings.recordMicrophone
        microphoneDeviceID = settings.microphoneDeviceID
        solidMosaicMode = settings.solidMosaicMode
        if settings.recordMicrophone { microphoneDevices = MicrophoneCapture.devices }
    }

    var enabledFormatCount: Int {
        [watermark.enabledForScreenshot, watermark.enabledForGIF, watermark.enabledForVideo].filter { $0 }.count
    }

    func refresh() {
        let settings = AppSettings.shared
        let current = settings.watermarkConfig
        if watermark != current { watermark = current }
        if recordSystemAudio != settings.recordSystemAudio { recordSystemAudio = settings.recordSystemAudio }
        if recordMicrophone != settings.recordMicrophone { recordMicrophone = settings.recordMicrophone }
        if microphoneDeviceID != settings.microphoneDeviceID { microphoneDeviceID = settings.microphoneDeviceID }
        if recordMicrophone {
            let devices = MicrophoneCapture.devices
            if microphoneDevices != devices { microphoneDevices = devices }
        }
        if solidMosaicMode != settings.solidMosaicMode { solidMosaicMode = settings.solidMosaicMode }
    }

    func set<Value>(_ key: WritableKeyPath<WatermarkConfig, Value>, _ value: Value) {
        var current = AppSettings.shared.watermarkConfig
        current[keyPath: key] = value
        guard current != watermark || current != AppSettings.shared.watermarkConfig else { return }
        // Publish first. The existing AppSettings notification may synchronously
        // ask the hosting window to refresh; equal values then produce no loop.
        watermark = current
        if key == \.enabledForScreenshot || key == \.enabledForGIF || key == \.enabledForVideo {
            if !current.isAnyEnabled {
                AppSettings.shared.rememberedWatermarkFormatMask = nil
            }
        }
        AppSettings.shared.watermarkConfig = current
    }

    func binding<Value>(_ key: WritableKeyPath<WatermarkConfig, Value>) -> Binding<Value> {
        Binding(get: { self.watermark[keyPath: key] }, set: { self.set(key, $0) })
    }

    func numericBinding(_ key: WritableKeyPath<WatermarkConfig, CGFloat>) -> Binding<Double> {
        Binding(get: { Double(self.watermark[keyPath: key]) }, set: { self.set(key, CGFloat($0)) })
    }

    var opacityBinding: Binding<Double> {
        Binding(get: { Double(self.watermark.opacity * 100) }, set: { self.set(\.opacity, CGFloat($0) / 100) })
    }

    func colorBinding(_ key: WritableKeyPath<WatermarkConfig, String>) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: WatermarkConfig.color(fromHex: self.watermark[keyPath: key]) ?? .white) },
            set: { self.set(key, WatermarkConfig.hexString(from: NSColor($0))) }
        )
    }

    func setRecordSystemAudio(_ value: Bool) {
        guard recordSystemAudio != value else { return }
        AppSettings.shared.recordSystemAudio = value
        recordSystemAudio = value
    }

    func setRecordMicrophone(_ value: Bool) {
        guard recordMicrophone != value else { return }
        AppSettings.shared.recordMicrophone = value
        recordMicrophone = value
        if value {
            microphoneDevices = MicrophoneCapture.devices
        }
    }

    func setMicrophoneDeviceID(_ value: String?) {
        guard microphoneDeviceID != value else { return }
        AppSettings.shared.microphoneDeviceID = value
        microphoneDeviceID = value
    }

    func setSolidMosaicMode(_ value: Bool) {
        guard solidMosaicMode != value else { return }
        AppSettings.shared.solidMosaicMode = value
        solidMosaicMode = value
    }

    func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .webP, .gif]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "选择水印图片"
        HotKeyManager.shared.suspendForRecording()
        defer { HotKeyManager.shared.resumeAfterRecording() }
        if panel.runModal() == .OK, let url = panel.url {
            WatermarkRenderer.invalidateImageCache()
            set(\.imagePath, url.path)
        }
    }
}

/// Native AppKit drawing bridge so settings preview uses the *same* renderer
/// as screenshot/recording output, with the selected default position intact.
@MainActor
private struct MediaWatermarkPreview: NSViewRepresentable {
    let config: WatermarkConfig
    let darkSample: Bool

    func makeNSView(context: Context) -> WatermarkPreviewView {
        let view = WatermarkPreviewView(frame: .zero)
        view.setAccessibilityIdentifier("prefs.wmPreviewView")
        view.config = config
        view.darkSample = darkSample
        return view
    }

    func updateNSView(_ nsView: WatermarkPreviewView, context: Context) {
        if nsView.config != config { nsView.config = config }
        if nsView.darkSample != darkSample { nsView.darkSample = darkSample }
    }
}

@MainActor
struct MediaSettingsView: View {
    @ObservedObject var model: MediaSettingsModel
    @State private var darkSample = false

    private let green = Color(nsColor: WeSnapTheme.green)
    private let primary = Color(nsColor: WeSnapTheme.textPrimary)
    private let secondary = Color(nsColor: WeSnapTheme.textSecondary)
    private let border = Color(nsColor: WeSnapTheme.groupedCardBorder)
    private let surface = Color(nsColor: WeSnapTheme.controlFill)
    private let cardBackground = Color(nsColor: WeSnapTheme.groupedCardBg)

    var body: some View {
        // Use the real viewport once rather than ViewThatFits measuring multiple
        // candidate subtrees (including the NSView preview) every time.
        GeometryReader { geometry in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        sectionHeader(
                            "水印设置",
                            detail: model.enabledFormatCount == 0
                                ? "未启用 · 可先配置水印"
                                : "已启用 \(model.enabledFormatCount) / 3"
                        )
                        watermarkCard(wide: geometry.size.width >= 620)
                            .preferenceLayout("watermarkCard")
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        sectionHeader("录制与隐私", detail: "配置自动保存")
                        recordingCard.preferenceLayout("recordingCard")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(primary)
        .tint(green)
        .environment(\.colorScheme, .light)
        .accessibilityIdentifier("prefs.mediaSettings")
    }

    private func sectionHeader(_ title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(detail).font(.system(size: 11)).foregroundStyle(secondary)
        }
        .padding(.horizontal, 5)
    }

    private func watermarkCard(wide: Bool) -> some View {
        VStack(spacing: 0) {
            // Three output switches are independent, not a fourth global toggle.
            if wide {
                HStack(spacing: 0) {
                    formatTile("截图", detail: "PNG", symbol: "photo", key: \.enabledForScreenshot)
                    Divider().frame(height: 30)
                    formatTile("动图", detail: "GIF · 最长 60 秒", symbol: "record.circle", key: \.enabledForGIF)
                    Divider().frame(height: 30)
                    formatTile("视频", detail: "MP4 · 不限时", symbol: "video", key: \.enabledForVideo)
                }
            } else {
                VStack(spacing: 0) {
                    formatTile("截图", detail: "PNG", symbol: "photo", key: \.enabledForScreenshot)
                    Divider().padding(.horizontal, 12)
                    formatTile("动图", detail: "GIF · 最长 60 秒", symbol: "record.circle", key: \.enabledForGIF)
                    Divider().padding(.horizontal, 12)
                    formatTile("视频", detail: "MP4 · 不限时", symbol: "video", key: \.enabledForVideo)
                }
            }
            Divider()
            // At the normal window width the editor and preview are side by side.
            // Compact displays stack them; the outer ScrollView handles height.
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 14) {
                        previewPanel.frame(width: 238)
                        Rectangle().fill(border).frame(width: 1)
                        contentPanel.frame(minWidth: 274, maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 544)
                } else {
                    VStack(alignment: .leading, spacing: 15) {
                        previewPanel
                        Divider()
                        contentPanel
                    }
                }
            }
            .padding(14)
            .preferenceLayout("watermarkEditor")
            Divider()
            HStack(alignment: .top, spacing: 7) {
                Circle().fill(green).frame(width: 6, height: 6).padding(.top, 4)
                Text("工具栏调整仅本次生效；各输出格式的启用开关保持独立。")
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(surface.opacity(0.45))
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(border, lineWidth: 0.75))
    }

    private func formatTile(_ title: String, detail: String, symbol: String,
                            key: WritableKeyPath<WatermarkConfig, Bool>) -> some View {
        HStack(spacing: 8) {
            iconTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 10)).foregroundStyle(secondary).lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 3)
            Toggle(title, isOn: model.binding(key))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text("\(title)水印"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
    }

    private func iconTile(symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color(nsColor: WeSnapTheme.iconNormal))
            .frame(width: 31, height: 31)
            .background(surface, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("实时预览").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 3)
                Picker("预览背景", selection: $darkSample) {
                    Text("浅色").tag(false)
                    Text("深色").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 100)
            }
            MediaWatermarkPreview(config: model.watermark, darkSample: darkSample)
                .frame(minWidth: 200, maxWidth: .infinity)
                .frame(height: 144)
                .preferenceLayout("watermarkPreview")
            Text("示例画面 · 位置、大小、颜色实时更新")
                .font(.system(size: 10.5))
                .foregroundStyle(secondary)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack {
                Text("默认位置").font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text(model.watermark.defaultPosition.displayName).font(.system(size: 10.5)).foregroundStyle(secondary)
            }
            HStack(spacing: 5) {
                ForEach([WatermarkPosition.topLeft, .topRight, .center, .bottomLeft, .bottomRight], id: \.rawValue) { position in
                    positionButton(position)
                }
            }
            HStack(spacing: 8) {
                Text("透明度").font(.system(size: 11.5, weight: .semibold))
                Slider(value: model.opacityBinding, in: 15...100, step: 1)
                    .accessibilityLabel("水印透明度")
                Text("\(Int((model.watermark.opacity * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(secondary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }

    private func positionButton(_ position: WatermarkPosition) -> some View {
        let selected = model.watermark.defaultPosition == position
        let alignment: Alignment
        switch position {
        case .topLeft: alignment = .topLeading
        case .topRight: alignment = .topTrailing
        case .bottomLeft: alignment = .bottomLeading
        case .bottomRight: alignment = .bottomTrailing
        case .center: alignment = .center
        }
        return Button {
            model.set(\.defaultPosition, position)
        } label: {
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(selected ? green : secondary.opacity(0.7), lineWidth: 1)
                .frame(width: 21, height: 14)
                .overlay(alignment: alignment) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(selected ? green : secondary)
                        .frame(width: 5, height: 4)
                        .padding(2.5)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(selected ? green.opacity(0.08) : cardBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? green.opacity(0.7) : border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(position.displayName)
        .accessibilityLabel(Text(position.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var contentPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("水印内容").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("三选一")
                    .font(.system(size: 10))
                    .foregroundStyle(secondary)
            }
            Picker("水印类型", selection: model.binding(\.kind)) {
                Text("文本").tag(WatermarkKind.text)
                Text("表情").tag(WatermarkKind.emoji)
                Text("图片").tag(WatermarkKind.image)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .accessibilityIdentifier("prefs.wmKindSegment")
            switch model.watermark.kind {
            case .text: textControls
            case .emoji: emojiControls
            case .image: imageControls
            }
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5)).foregroundStyle(secondary)
            .frame(width: 47, alignment: .leading)
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double = 1, unit: String = "pt") -> some View {
        HStack(spacing: 8) {
            fieldLabel(title)
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(Text(title))
            Text(step == 1 ? "\(Int(value.wrappedValue.rounded())) \(unit)" : String(format: "%.1f %@", value.wrappedValue, unit))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(secondary)
                .frame(width: 47, alignment: .trailing)
        }
        .frame(minHeight: 25)
    }

    private var textControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                fieldLabel("内容")
                TextField("输入水印文字", text: model.binding(\.text))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("水印文字")
            }
            HStack(spacing: 8) {
                fieldLabel("字体")
                Picker("字体", selection: model.binding(\.fontName)) {
                    if !WatermarkConfig.presetFonts.contains(where: { $0.name == model.watermark.fontName }) {
                        Text(model.watermark.fontName).tag(model.watermark.fontName)
                    }
                    ForEach(WatermarkConfig.presetFonts.indices, id: \.self) { idx in
                        Text(WatermarkConfig.presetFonts[idx].label).tag(WatermarkConfig.presetFonts[idx].name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                fieldLabel("颜色")
                colorControl("文字颜色", key: \.textColorHex)
                Spacer(minLength: 0)
            }
            sliderRow("字号", value: model.numericBinding(\.fontSize), range: 12...64)
            Divider().padding(.vertical, 1)
            HStack {
                Text("描边").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("描边", isOn: model.binding(\.strokeEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            HStack(alignment: .center, spacing: 7) {
                colorControl("描边颜色", key: \.strokeColorHex)
                Text("粗细").font(.system(size: 11)).foregroundStyle(secondary).fixedSize()
                Slider(value: model.numericBinding(\.strokeWidth), in: 0.5...8, step: 0.5)
                    .accessibilityLabel("描边粗细")
                Text(String(format: "%.1f pt", Double(model.watermark.clampedStrokeWidth)))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(secondary)
                    .fixedSize()
            }
            .disabled(!model.watermark.strokeEnabled)
            .opacity(model.watermark.strokeEnabled ? 1 : 0.55)
        }
    }

    private func colorControl(_ title: String, key: WritableKeyPath<WatermarkConfig, String>) -> some View {
        HStack(spacing: 6) {
            ColorPicker(title, selection: model.colorBinding(key), supportsOpacity: false)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(Text(title))
            Text(model.watermark[keyPath: key].uppercased())
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 26)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(border, lineWidth: 0.75))
        .fixedSize(horizontal: true, vertical: false)
    }

    private var emojiControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                fieldLabel("表情")
                TextField("输入或选择表情", text: model.binding(\.emoji))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("表情水印")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 24), spacing: 5), count: 4), spacing: 5) {
                ForEach(WatermarkConfig.presetEmojis, id: \.self) { emoji in
                    Button { model.set(\.emoji, emoji) } label: {
                        Text(emoji)
                            .font(.system(size: 18))
                            .frame(maxWidth: .infinity)
                            .frame(height: 29)
                            .background(model.watermark.emoji == emoji ? green.opacity(0.08) : surface, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.watermark.emoji == emoji ? green.opacity(0.6) : border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
            sliderRow("大小", value: model.numericBinding(\.emojiSize), range: 20...140)
        }
    }

    private var imageControls: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                fieldLabel("图片")
                Text(model.watermark.imagePath.isEmpty ? "未选择图片" : URL(fileURLWithPath: model.watermark.imagePath).lastPathComponent)
                    .font(.system(size: 11.5))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button("选择图片…") { model.pickImage() }
                    .controlSize(.small)
            }
            sliderRow("最大尺寸", value: model.numericBinding(\.imageMaxDimension), range: 32...240)
            Text("选择本地图片作为水印，无效图片不会出现在实际输出中。")
                .font(.system(size: 11))
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recordingCard: some View {
        VStack(spacing: 0) {
            settingRow(
                title: "系统声音",
                subtitle: "仅 MP4 · 录制电脑播放的声音",
                symbol: "speaker.wave.2",
                isOn: Binding(get: { model.recordSystemAudio }, set: { model.setRecordSystemAudio($0) })
            )
            Divider().padding(.horizontal, 14)
            settingRow(
                title: "麦克风",
                subtitle: "仅 MP4 · 首次录制时请求麦克风权限",
                symbol: "mic",
                isOn: Binding(get: { model.recordMicrophone }, set: { model.setRecordMicrophone($0) })
            )
            if model.recordMicrophone {
                Divider().padding(.horizontal, 14)
                HStack(spacing: 8) {
                    Text("音频输入").font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Picker("音频输入", selection: Binding(get: { model.microphoneDeviceID }, set: { model.setMicrophoneDeviceID($0) })) {
                        Text("系统默认麦克风").tag(nil as String?)
                        ForEach(model.microphoneDevices) { device in
                            Text(device.name).tag(Optional(device.id))
                        }
                        if let id = model.microphoneDeviceID, !model.microphoneDevices.contains(where: { $0.id == id }) {
                            Text("原设备不可用").tag(Optional(id))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("麦克风输入设备")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            HStack {
                Text("默认：\(RecordingAudioSelection(system: model.recordSystemAudio, microphone: model.recordMicrophone).summary)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: WeSnapTheme.greenText))
                Spacer(minLength: 3)
                Text("GIF 始终静音").font(.system(size: 11)).foregroundStyle(secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(nsColor: WeSnapTheme.controlFill))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            Divider().padding(.horizontal, 14)
            settingRow(
                title: "高安全实心遮罩",
                subtitle: "录屏时将马赛克替换为不透明遮罩，适合敏感信息",
                symbol: "checkmark.shield",
                isOn: Binding(get: { model.solidMosaicMode }, set: { model.setSolidMosaicMode($0) })
            )
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(border, lineWidth: 0.75))
    }

    private func settingRow(title: String, subtitle: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            iconTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 5)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text(title))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
