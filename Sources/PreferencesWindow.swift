import Cocoa
import UniformTypeIdentifiers


final class PreferencesWindow: NSWindow, NSWindowDelegate, NSTextFieldDelegate {
    private static var sharedWindow: PreferencesWindow?

    private let weChatGreen = WeSnapTheme.green
    private let pageBg = WeSnapTheme.pageBg
    private let cardBg = WeSnapTheme.groupedCardBg
    private let cardBorder = WeSnapTheme.groupedCardBorder
    private let textPrimary = WeSnapTheme.textPrimary
    private let textSecondary = WeSnapTheme.textSecondary

    // Tab switcher
    private let tabControl = NSSegmentedControl(labels: ["通用设置", "水印与录制"], trackingMode: .selectOne, target: nil, action: nil)
    private let generalTabContainer = NSView()
    private let mediaTabContainer = NSView()

    // General tab controls
    private let launchSwitch = NSSwitch()
    private let showMainSwitch = NSSwitch()
    private let showMenuBarSwitch = NSSwitch()
    private let shortcutRecorder = ShortcutRecorderView()
    private let defaultShortcutBtn = NSButton()
    private let screenPermBadge = NSTextField(labelWithString: "")

    // Recording & Mosaic Security controls
    private let recordAudioSwitch = NSSwitch()
    private let solidMosaicSwitch = NSSwitch()

    // Watermark controls
    private let wmScreenshotSwitch = NSSwitch()
    private let wmGIFSwitch = NSSwitch()
    private let wmVideoSwitch = NSSwitch()
    private let wmKindSegment = NSSegmentedControl(labels: ["文本", "表情", "图片"], trackingMode: .selectOne, target: nil, action: nil)
    private let wmTextPanel = NSView()
    private let wmEmojiPanel = NSView()
    private let wmImagePanel = NSView()

    private let wmTextField = NSTextField()
    private let wmFontPopup = NSPopUpButton()
    private let wmFontSizeSlider = NSSlider(value: 20, minValue: 12, maxValue: 64, target: nil, action: nil)
    private let wmFontSizeValueLabel = NSTextField(labelWithString: "20 pt")
    private let wmColorWell = NSColorWell()
    private let wmStrokeSwitch = NSSwitch()
    private let wmStrokeColorWell = NSColorWell()
    private let wmStrokeWidthSlider = NSSlider(value: 2.0, minValue: 0.5, maxValue: 8.0, target: nil, action: nil)
    private let wmStrokeWidthValueLabel = NSTextField(labelWithString: "2.0 pt")
    private let wmPreviewView = WatermarkPreviewView()
    private var wmPreviewTopConstraint: NSLayoutConstraint!
    private var wmPreviewHeightConstraint: NSLayoutConstraint!
    private var isUpdatingWatermarkLocally = false

    private let wmEmojiField = NSTextField()
    private let wmEmojiSizeSlider = NSSlider(value: 44, minValue: 20, maxValue: 140, target: nil, action: nil)
    private let wmEmojiSizeValueLabel = NSTextField(labelWithString: "44 pt")

    private let wmImagePathLabel = NSTextField(labelWithString: "未选择图片")
    private let wmImageSizeSlider = NSSlider(value: 96, minValue: 32, maxValue: 240, target: nil, action: nil)
    private let wmImageSizeValueLabel = NSTextField(labelWithString: "96 pt")

    private let wmOpacitySlider = NSSlider(value: 78, minValue: 15, maxValue: 100, target: nil, action: nil)
    private let wmOpacityValueLabel = NSTextField(labelWithString: "78%")
    private let wmPositionPopup = NSPopUpButton()

    // Bottom footer quit button (exposed for layout tests)
    let quitButton = NSButton()

    var onStartCapture: (() -> Void)?

    static func show(onStartCapture: @escaping () -> Void) {
        if let existing = sharedWindow {
            existing.onStartCapture = onStartCapture
            existing.refreshStates()
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let win = PreferencesWindow(onStartCapture: onStartCapture)
        sharedWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    static func closeIfOpen() {
        sharedWindow?.close()
    }

    var isShortcutRecording: Bool { shortcutRecorder.isRecording }

    func beginShortcutRecordingForTesting() {
        shortcutRecorder.startRecording()
    }

    init(onStartCapture: @escaping () -> Void, visibleFrame: NSRect? = nil) {
        self.onStartCapture = onStartCapture

        let width: CGFloat = 500
        let initialHeight: CGFloat = 620
        let resolvedVisibleFrame = visibleFrame ?? ScreenCaptureEngine.activeScreenVisibleFrame()
        let rect = NSRect(
            x: resolvedVisibleFrame.midX - width / 2,
            y: resolvedVisibleFrame.midY - initialHeight / 2,
            width: width,
            height: initialHeight
        )

        super.init(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        self.title = "WeSnap 设置"
        self.appearance = WeSnapTheme.lightAppearance
        self.backgroundColor = pageBg
        self.titlebarAppearsTransparent = false
        self.isReleasedWhenClosed = false
        self.delegate = self

        setupUI()
        refreshStates()
        sizeToFitContent(width: width, visibleFrame: resolvedVisibleFrame)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(watermarkConfigExternallyChanged),
            name: AppSettings.watermarkConfigDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func appDidBecomeActive() {
        if isVisible {
            refreshStates()
        }
    }

    @objc private func watermarkConfigExternallyChanged() {
        if isVisible && !isUpdatingWatermarkLocally {
            refreshStates()
        }
    }

    private func sizeToFitContent(width: CGFloat, visibleFrame: NSRect) {
        guard let root = contentView else { return }
        root.frame = NSRect(x: 0, y: 0, width: width, height: 1000)
        root.layoutSubtreeIfNeeded()
        let fittingH = ceil(root.fittingSize.height)
        let finalH = max(600, min(visibleFrame.height - 60, fittingH))
        setContentSize(NSSize(width: width, height: finalH))
        let winSize = frame.size
        setFrameOrigin(NSPoint(
            x: (visibleFrame.midX - winSize.width / 2).rounded(),
            y: (visibleFrame.midY - winSize.height / 2).rounded()
        ))
    }

    private func setupUI() {
        let root = NSView(frame: contentLayoutRect)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = pageBg.cgColor
        contentView = root

        // 1. Header Card
        let headerCard = makeCard()
        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let titleLbl = NSTextField(labelWithString: "WeSnap")
        titleLbl.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        titleLbl.textColor = textPrimary
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let subLbl = NSTextField(labelWithString: "v\(version) · 截图、录屏、离线 OCR 与安全马赛克")
        subLbl.font = NSFont.systemFont(ofSize: 12)
        subLbl.textColor = textSecondary
        subLbl.translatesAutoresizingMaskIntoConstraints = false

        let captureBtn = NSButton(title: "立即截图", target: self, action: #selector(captureNowTapped))
        captureBtn.bezelStyle = .rounded
        captureBtn.contentTintColor = weChatGreen
        captureBtn.translatesAutoresizingMaskIntoConstraints = false

        for v in [iconView, titleLbl, subLbl, captureBtn] { headerCard.addSubview(v) }
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: headerCard.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: headerCard.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 42),
            iconView.heightAnchor.constraint(equalToConstant: 42),

            titleLbl.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            titleLbl.topAnchor.constraint(equalTo: headerCard.topAnchor, constant: 14),

            subLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
            subLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 3),

            captureBtn.trailingAnchor.constraint(equalTo: headerCard.trailingAnchor, constant: -16),
            captureBtn.centerYAnchor.constraint(equalTo: headerCard.centerYAnchor)
        ])

        // 2. Segmented Tab Control
        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))
        tabControl.setAccessibilityIdentifier("prefs.tabControl")
        tabControl.translatesAutoresizingMaskIntoConstraints = false

        // 3. Tab Containers
        generalTabContainer.translatesAutoresizingMaskIntoConstraints = false
        mediaTabContainer.translatesAutoresizingMaskIntoConstraints = false
        mediaTabContainer.isHidden = true
        setupGeneralTab()
        setupMediaTab()

        // 4. Footer Bar with bottom-right Quit button
        let footerDivider = makeHairline()
        let footerHint = NSTextField(labelWithString: "隐藏菜单栏图标后，也可随时从此处退出 WeSnap")
        footerHint.font = NSFont.systemFont(ofSize: 11.5)
        footerHint.textColor = textSecondary
        footerHint.translatesAutoresizingMaskIntoConstraints = false

        quitButton.title = "退出 WeSnap"
        quitButton.bezelStyle = .rounded
        quitButton.controlSize = .regular
        quitButton.contentTintColor = WeSnapTheme.cancelRed
        quitButton.target = self
        quitButton.action = #selector(quitAppTapped)
        quitButton.setAccessibilityIdentifier("prefs.quitButton")
        quitButton.translatesAutoresizingMaskIntoConstraints = false

        for v in [headerCard, tabControl, generalTabContainer, mediaTabContainer, footerDivider, footerHint, quitButton] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            headerCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            headerCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            headerCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            headerCard.heightAnchor.constraint(equalToConstant: 64),

            tabControl.topAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: 12),
            tabControl.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tabControl.widthAnchor.constraint(equalToConstant: 240),

            generalTabContainer.topAnchor.constraint(equalTo: tabControl.bottomAnchor, constant: 10),
            generalTabContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            generalTabContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            generalTabContainer.bottomAnchor.constraint(lessThanOrEqualTo: footerDivider.topAnchor, constant: -10),

            mediaTabContainer.topAnchor.constraint(equalTo: tabControl.bottomAnchor, constant: 10),
            mediaTabContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            mediaTabContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            mediaTabContainer.bottomAnchor.constraint(lessThanOrEqualTo: footerDivider.topAnchor, constant: -10),

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            footerDivider.bottomAnchor.constraint(equalTo: quitButton.topAnchor, constant: -10),
            footerDivider.heightAnchor.constraint(equalToConstant: 1),

            footerHint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footerHint.centerYAnchor.constraint(equalTo: quitButton.centerYAnchor),
            footerHint.trailingAnchor.constraint(lessThanOrEqualTo: quitButton.leadingAnchor, constant: -12),

            quitButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            quitButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    private func setupGeneralTab() {
        let startupSectionLabel = makeSectionTitle("启动与显示")
        let startupCard = makeCard()

        launchSwitch.target = self
        launchSwitch.action = #selector(launchAtLoginToggled(_:))
        let row1 = makeToggleRow(
            title: "开机自动启动",
            subtitle: "登录 macOS 时自动在后台启动 WeSnap",
            toggle: launchSwitch
        )

        showMainSwitch.target = self
        showMainSwitch.action = #selector(showMainWindowToggled(_:))
        let row2 = makeToggleRow(
            title: "开机启动时展示主界面",
            subtitle: "关闭后开机静默运行；随时从「应用程序」点击 WeSnap 即可打开设置",
            toggle: showMainSwitch
        )

        showMenuBarSwitch.target = self
        showMenuBarSwitch.action = #selector(showMenuBarToggled(_:))
        let row3 = makeToggleRow(
            title: "在菜单栏显示图标",
            subtitle: "关闭后隐藏顶部菜单栏图标，作为系统级隐形截图工具运行",
            toggle: showMenuBarSwitch
        )

        let d1 = makeHairline()
        let d2 = makeHairline()
        for v in [row1, d1, row2, d2, row3] { startupCard.addSubview(v) }

        NSLayoutConstraint.activate([
            row1.topAnchor.constraint(equalTo: startupCard.topAnchor),
            row1.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor),
            row1.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor),
            row1.heightAnchor.constraint(equalToConstant: 56),

            d1.topAnchor.constraint(equalTo: row1.bottomAnchor),
            d1.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor, constant: 16),
            d1.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor, constant: -16),
            d1.heightAnchor.constraint(equalToConstant: 1),

            row2.topAnchor.constraint(equalTo: d1.bottomAnchor),
            row2.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor),
            row2.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor),
            row2.heightAnchor.constraint(equalToConstant: 62),

            d2.topAnchor.constraint(equalTo: row2.bottomAnchor),
            d2.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor, constant: 16),
            d2.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor, constant: -16),
            d2.heightAnchor.constraint(equalToConstant: 1),

            row3.topAnchor.constraint(equalTo: d2.bottomAnchor),
            row3.leadingAnchor.constraint(equalTo: startupCard.leadingAnchor),
            row3.trailingAnchor.constraint(equalTo: startupCard.trailingAnchor),
            row3.bottomAnchor.constraint(equalTo: startupCard.bottomAnchor),
            row3.heightAnchor.constraint(equalToConstant: 62)
        ])

        let shortcutSectionLabel = makeSectionTitle("全局截图快捷键")
        let shortcutCard = makeCard()

        let scTitle = NSTextField(labelWithString: "开始截图")
        scTitle.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        scTitle.textColor = textPrimary
        scTitle.translatesAutoresizingMaskIntoConstraints = false

        let scHint = NSTextField(wrappingLabelWithString: "点击框内直接按键录制，或点右侧一键设为 ⌃⌘A")
        scHint.font = NSFont.systemFont(ofSize: 11.5)
        scHint.textColor = textSecondary
        scHint.preferredMaxLayoutWidth = 420
        scHint.translatesAutoresizingMaskIntoConstraints = false

        shortcutRecorder.setAccessibilityIdentifier("prefs.shortcutRecorder")
        shortcutRecorder.translatesAutoresizingMaskIntoConstraints = false
        shortcutRecorder.onShortcutChanged = { [weak self] _ in
            self?.refreshDefaultButtonState()
        }

        defaultShortcutBtn.title = "设为 ⌃⌘A"
        defaultShortcutBtn.bezelStyle = .rounded
        defaultShortcutBtn.controlSize = .small
        defaultShortcutBtn.target = self
        defaultShortcutBtn.action = #selector(setWeChatDefaultTapped)
        defaultShortcutBtn.setAccessibilityIdentifier("prefs.defaultShortcutBtn")
        defaultShortcutBtn.translatesAutoresizingMaskIntoConstraints = false

        for v in [scTitle, scHint, shortcutRecorder, defaultShortcutBtn] { shortcutCard.addSubview(v) }
        NSLayoutConstraint.activate([
            scTitle.leadingAnchor.constraint(equalTo: shortcutCard.leadingAnchor, constant: 16),
            scTitle.topAnchor.constraint(equalTo: shortcutCard.topAnchor, constant: 14),

            defaultShortcutBtn.trailingAnchor.constraint(equalTo: shortcutCard.trailingAnchor, constant: -14),
            defaultShortcutBtn.centerYAnchor.constraint(equalTo: scTitle.centerYAnchor),

            shortcutRecorder.trailingAnchor.constraint(equalTo: defaultShortcutBtn.leadingAnchor, constant: -8),
            shortcutRecorder.centerYAnchor.constraint(equalTo: scTitle.centerYAnchor),
            shortcutRecorder.widthAnchor.constraint(equalToConstant: 126),
            shortcutRecorder.heightAnchor.constraint(equalToConstant: 30),

            scHint.leadingAnchor.constraint(equalTo: scTitle.leadingAnchor),
            scHint.trailingAnchor.constraint(equalTo: shortcutCard.trailingAnchor, constant: -16),
            scHint.topAnchor.constraint(equalTo: shortcutRecorder.bottomAnchor, constant: 8),
            scHint.bottomAnchor.constraint(equalTo: shortcutCard.bottomAnchor, constant: -12)
        ])

        let permSectionLabel = makeSectionTitle("系统权限")
        let permCard = makeCard()
        let srRow = makePermissionRow(
            title: "屏幕录制权限（截图与录屏必需）",
            badge: screenPermBadge,
            action: #selector(openScreenRecordingPrefs)
        )
        permCard.addSubview(srRow)
        NSLayoutConstraint.activate([
            srRow.topAnchor.constraint(equalTo: permCard.topAnchor),
            srRow.leadingAnchor.constraint(equalTo: permCard.leadingAnchor),
            srRow.trailingAnchor.constraint(equalTo: permCard.trailingAnchor),
            srRow.bottomAnchor.constraint(equalTo: permCard.bottomAnchor),
            srRow.heightAnchor.constraint(equalToConstant: 46)
        ])

        for v in [startupSectionLabel, startupCard, shortcutSectionLabel, shortcutCard, permSectionLabel, permCard] {
            generalTabContainer.addSubview(v)
        }

        NSLayoutConstraint.activate([
            startupSectionLabel.topAnchor.constraint(equalTo: generalTabContainer.topAnchor, constant: 2),
            startupSectionLabel.leadingAnchor.constraint(equalTo: generalTabContainer.leadingAnchor, constant: 24),

            startupCard.topAnchor.constraint(equalTo: startupSectionLabel.bottomAnchor, constant: 6),
            startupCard.leadingAnchor.constraint(equalTo: generalTabContainer.leadingAnchor, constant: 18),
            startupCard.trailingAnchor.constraint(equalTo: generalTabContainer.trailingAnchor, constant: -18),

            shortcutSectionLabel.topAnchor.constraint(equalTo: startupCard.bottomAnchor, constant: 12),
            shortcutSectionLabel.leadingAnchor.constraint(equalTo: generalTabContainer.leadingAnchor, constant: 24),

            shortcutCard.topAnchor.constraint(equalTo: shortcutSectionLabel.bottomAnchor, constant: 6),
            shortcutCard.leadingAnchor.constraint(equalTo: generalTabContainer.leadingAnchor, constant: 18),
            shortcutCard.trailingAnchor.constraint(equalTo: generalTabContainer.trailingAnchor, constant: -18),

            permSectionLabel.topAnchor.constraint(equalTo: shortcutCard.bottomAnchor, constant: 12),
            permSectionLabel.leadingAnchor.constraint(equalTo: generalTabContainer.leadingAnchor, constant: 24),

            permCard.topAnchor.constraint(equalTo: permSectionLabel.bottomAnchor, constant: 6),
            permCard.leadingAnchor.constraint(equalTo: generalTabContainer.leadingAnchor, constant: 18),
            permCard.trailingAnchor.constraint(equalTo: generalTabContainer.trailingAnchor, constant: -18),
            permCard.bottomAnchor.constraint(equalTo: generalTabContainer.bottomAnchor, constant: -4)
        ])
    }

    private func setupMediaTab() {
        // 1. Recording & Anti-Depix Mosaic Security Card
        let recTitle = makeSectionTitle("录屏与马赛克安全")
        let recCard = makeCard()

        recordAudioSwitch.target = self
        recordAudioSwitch.action = #selector(recordAudioToggled(_:))
        let audioRow = makeToggleRow(
            title: "录制视频时同时录制系统音频",
            subtitle: "默认关闭（静音录制）；可在录制菜单中临时切换",
            toggle: recordAudioSwitch
        )

        solidMosaicSwitch.target = self
        solidMosaicSwitch.action = #selector(solidMosaicToggled(_:))
        let mosaicRow = makeToggleRow(
            title: "高安全实心遮罩模式（防 Depix 还原）",
            subtitle: "普通马赛克已注入随机噪点防还原；开启后使用 100% 不透明实心色块彻底销毁原像素",
            toggle: solidMosaicSwitch
        )

        let rd = makeHairline()
        for v in [audioRow, rd, mosaicRow] { recCard.addSubview(v) }
        NSLayoutConstraint.activate([
            audioRow.topAnchor.constraint(equalTo: recCard.topAnchor),
            audioRow.leadingAnchor.constraint(equalTo: recCard.leadingAnchor),
            audioRow.trailingAnchor.constraint(equalTo: recCard.trailingAnchor),
            audioRow.heightAnchor.constraint(equalToConstant: 48),

            rd.topAnchor.constraint(equalTo: audioRow.bottomAnchor),
            rd.leadingAnchor.constraint(equalTo: recCard.leadingAnchor, constant: 16),
            rd.trailingAnchor.constraint(equalTo: recCard.trailingAnchor, constant: -16),
            rd.heightAnchor.constraint(equalToConstant: 1),

            mosaicRow.topAnchor.constraint(equalTo: rd.bottomAnchor),
            mosaicRow.leadingAnchor.constraint(equalTo: recCard.leadingAnchor),
            mosaicRow.trailingAnchor.constraint(equalTo: recCard.trailingAnchor),
            mosaicRow.bottomAnchor.constraint(equalTo: recCard.bottomAnchor),
            mosaicRow.heightAnchor.constraint(equalToConstant: 56)
        ])

        // 2. Watermark Card
        let wmTitle = makeSectionTitle("水印设置（默认全部关闭，可按格式手动开启）")
        let wmCard = makeCard()

        // Format toggles row
        let fmtStack = NSStackView()
        fmtStack.orientation = .horizontal
        fmtStack.distribution = .equalSpacing
        fmtStack.alignment = .centerY
        fmtStack.translatesAutoresizingMaskIntoConstraints = false

        for (labelText, sw, sel) in [
            ("截图", wmScreenshotSwitch, #selector(wmFormatToggled(_:))),
            ("GIF", wmGIFSwitch, #selector(wmFormatToggled(_:))),
            ("视频 MP4", wmVideoSwitch, #selector(wmFormatToggled(_:)))
        ] {
            sw.controlSize = .small
            sw.target = self
            sw.action = sel
            let lbl = makeInlineLabel(labelText)
            let item = NSView()
            item.translatesAutoresizingMaskIntoConstraints = false
            sw.translatesAutoresizingMaskIntoConstraints = false
            item.addSubview(lbl)
            item.addSubview(sw)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: item.leadingAnchor, constant: 2),
                lbl.centerYAnchor.constraint(equalTo: item.centerYAnchor),
                sw.leadingAnchor.constraint(equalTo: lbl.trailingAnchor, constant: 6),
                sw.trailingAnchor.constraint(equalTo: item.trailingAnchor),
                sw.centerYAnchor.constraint(equalTo: item.centerYAnchor),
                item.heightAnchor.constraint(equalToConstant: 22)
            ])
            fmtStack.addArrangedSubview(item)
        }

        let wd1 = makeHairline()

        // Watermark Kind selector (strictly mutually exclusive: only 1 active type at a time)
        let kindLbl = makeInlineLabel("水印类型（单选）")
        wmKindSegment.target = self
        wmKindSegment.action = #selector(wmKindChanged(_:))
        wmKindSegment.setAccessibilityIdentifier("prefs.wmKindSegment")
        wmKindSegment.translatesAutoresizingMaskIntoConstraints = false

        // Detail Panels (Text / Emoji / Image)
        wmTextPanel.translatesAutoresizingMaskIntoConstraints = false
        wmEmojiPanel.translatesAutoresizingMaskIntoConstraints = false
        wmImagePanel.translatesAutoresizingMaskIntoConstraints = false
        setupWatermarkTextPanel()
        setupWatermarkEmojiPanel()
        setupWatermarkImagePanel()

        let wd2 = makeHairline()

        // Shared Opacity + Default Position
        let opacityLbl = makeInlineLabel("透明度")
        wmOpacitySlider.target = self
        wmOpacitySlider.action = #selector(wmOpacityChanged(_:))
        wmOpacitySlider.translatesAutoresizingMaskIntoConstraints = false
        wmOpacityValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        wmOpacityValueLabel.textColor = textSecondary
        wmOpacityValueLabel.alignment = .right
        wmOpacityValueLabel.translatesAutoresizingMaskIntoConstraints = false

        let posLbl = makeInlineLabel("默认位置")
        wmPositionPopup.removeAllItems()
        for pos in WatermarkPosition.allCases {
            wmPositionPopup.addItem(withTitle: pos.displayName)
        }
        wmPositionPopup.target = self
        wmPositionPopup.action = #selector(wmPositionChanged(_:))
        wmPositionPopup.translatesAutoresizingMaskIntoConstraints = false

        let dragHint = NSTextField(labelWithString: "提示：在截图工具栏点击「调整水印」可临时拖拽位置或缩放，不会覆盖此处默认设置")
        dragHint.font = NSFont.systemFont(ofSize: 11)
        dragHint.textColor = textSecondary
        dragHint.translatesAutoresizingMaskIntoConstraints = false

        wmPreviewView.setAccessibilityIdentifier("prefs.wmPreviewView")
        wmPreviewView.translatesAutoresizingMaskIntoConstraints = false

        for v in [
            fmtStack, wd1, kindLbl, wmKindSegment,
            wmTextPanel, wmEmojiPanel, wmImagePanel, wmPreviewView,
            wd2, opacityLbl, wmOpacitySlider, wmOpacityValueLabel,
            posLbl, wmPositionPopup, dragHint
        ] {
            wmCard.addSubview(v)
        }

        NSLayoutConstraint.activate([
            fmtStack.topAnchor.constraint(equalTo: wmCard.topAnchor, constant: 12),
            fmtStack.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            fmtStack.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),

            wd1.topAnchor.constraint(equalTo: fmtStack.bottomAnchor, constant: 10),
            wd1.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            wd1.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wd1.heightAnchor.constraint(equalToConstant: 1),

            kindLbl.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            kindLbl.topAnchor.constraint(equalTo: wd1.bottomAnchor, constant: 12),

            wmKindSegment.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wmKindSegment.centerYAnchor.constraint(equalTo: kindLbl.centerYAnchor),
            wmKindSegment.widthAnchor.constraint(equalToConstant: 210),

            wmTextPanel.topAnchor.constraint(equalTo: wmKindSegment.bottomAnchor, constant: 10),
            wmTextPanel.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            wmTextPanel.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wmTextPanel.heightAnchor.constraint(equalToConstant: 124),

            wmEmojiPanel.topAnchor.constraint(equalTo: wmKindSegment.bottomAnchor, constant: 10),
            wmEmojiPanel.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            wmEmojiPanel.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wmEmojiPanel.heightAnchor.constraint(equalToConstant: 64),

            wmImagePanel.topAnchor.constraint(equalTo: wmKindSegment.bottomAnchor, constant: 10),
            wmImagePanel.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            wmImagePanel.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wmImagePanel.heightAnchor.constraint(equalToConstant: 64),

            wmPreviewView.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            wmPreviewView.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),

            wd2.topAnchor.constraint(equalTo: wmPreviewView.bottomAnchor, constant: 8),
            wd2.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            wd2.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wd2.heightAnchor.constraint(equalToConstant: 1),

            opacityLbl.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            opacityLbl.topAnchor.constraint(equalTo: wd2.bottomAnchor, constant: 12),

            wmOpacityValueLabel.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wmOpacityValueLabel.centerYAnchor.constraint(equalTo: opacityLbl.centerYAnchor),
            wmOpacityValueLabel.widthAnchor.constraint(equalToConstant: 42),

            wmOpacitySlider.leadingAnchor.constraint(equalTo: opacityLbl.trailingAnchor, constant: 12),
            wmOpacitySlider.trailingAnchor.constraint(equalTo: wmOpacityValueLabel.leadingAnchor, constant: -8),
            wmOpacitySlider.centerYAnchor.constraint(equalTo: opacityLbl.centerYAnchor),

            posLbl.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            posLbl.topAnchor.constraint(equalTo: opacityLbl.bottomAnchor, constant: 12),

            wmPositionPopup.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            wmPositionPopup.centerYAnchor.constraint(equalTo: posLbl.centerYAnchor),
            wmPositionPopup.widthAnchor.constraint(equalToConstant: 168),

            dragHint.leadingAnchor.constraint(equalTo: wmCard.leadingAnchor, constant: 16),
            dragHint.trailingAnchor.constraint(equalTo: wmCard.trailingAnchor, constant: -16),
            dragHint.topAnchor.constraint(equalTo: posLbl.bottomAnchor, constant: 10),
            dragHint.bottomAnchor.constraint(equalTo: wmCard.bottomAnchor, constant: -12)
        ])
        wmPreviewTopConstraint = wmPreviewView.topAnchor.constraint(equalTo: wmKindSegment.bottomAnchor, constant: 142)
        wmPreviewHeightConstraint = wmPreviewView.heightAnchor.constraint(equalToConstant: 64)
        NSLayoutConstraint.activate([wmPreviewTopConstraint, wmPreviewHeightConstraint])

        for v in [recTitle, recCard, wmTitle, wmCard] { mediaTabContainer.addSubview(v) }
        NSLayoutConstraint.activate([
            recTitle.topAnchor.constraint(equalTo: mediaTabContainer.topAnchor, constant: 2),
            recTitle.leadingAnchor.constraint(equalTo: mediaTabContainer.leadingAnchor, constant: 24),

            recCard.topAnchor.constraint(equalTo: recTitle.bottomAnchor, constant: 6),
            recCard.leadingAnchor.constraint(equalTo: mediaTabContainer.leadingAnchor, constant: 18),
            recCard.trailingAnchor.constraint(equalTo: mediaTabContainer.trailingAnchor, constant: -18),

            wmTitle.topAnchor.constraint(equalTo: recCard.bottomAnchor, constant: 12),
            wmTitle.leadingAnchor.constraint(equalTo: mediaTabContainer.leadingAnchor, constant: 24),

            wmCard.topAnchor.constraint(equalTo: wmTitle.bottomAnchor, constant: 6),
            wmCard.leadingAnchor.constraint(equalTo: mediaTabContainer.leadingAnchor, constant: 18),
            wmCard.trailingAnchor.constraint(equalTo: mediaTabContainer.trailingAnchor, constant: -18),
            wmCard.bottomAnchor.constraint(equalTo: mediaTabContainer.bottomAnchor, constant: -4)
        ])
    }

    private func setupWatermarkTextPanel() {
        let contentLbl = makeInlineLabel("文本内容")
        wmTextField.placeholderString = "输入水印文字（如 © WeSnap）"
        wmTextField.delegate = self
        wmTextField.translatesAutoresizingMaskIntoConstraints = false

        let fontLbl = makeInlineLabel("字体")
        wmFontPopup.removeAllItems()
        for preset in WatermarkConfig.presetFonts {
            wmFontPopup.addItem(withTitle: preset.label)
        }
        wmFontPopup.target = self
        wmFontPopup.action = #selector(wmFontChanged(_:))
        wmFontPopup.translatesAutoresizingMaskIntoConstraints = false

        let colorLbl = makeInlineLabel("颜色")
        wmColorWell.target = self
        wmColorWell.action = #selector(wmColorChanged(_:))
        wmColorWell.translatesAutoresizingMaskIntoConstraints = false

        let sizeLbl = makeInlineLabel("字号")
        wmFontSizeSlider.target = self
        wmFontSizeSlider.action = #selector(wmFontSizeChanged(_:))
        wmFontSizeSlider.translatesAutoresizingMaskIntoConstraints = false
        wmFontSizeValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        wmFontSizeValueLabel.textColor = textSecondary
        wmFontSizeValueLabel.alignment = .right
        wmFontSizeValueLabel.translatesAutoresizingMaskIntoConstraints = false

        let strokeLbl = makeInlineLabel("描边")
        wmStrokeSwitch.controlSize = .small
        wmStrokeSwitch.target = self
        wmStrokeSwitch.action = #selector(wmStrokeToggled(_:))
        wmStrokeSwitch.translatesAutoresizingMaskIntoConstraints = false

        wmStrokeColorWell.target = self
        wmStrokeColorWell.action = #selector(wmStrokeColorChanged(_:))
        wmStrokeColorWell.translatesAutoresizingMaskIntoConstraints = false

        let strokeWidthLbl = makeInlineLabel("粗细")
        wmStrokeWidthSlider.target = self
        wmStrokeWidthSlider.action = #selector(wmStrokeWidthChanged(_:))
        wmStrokeWidthSlider.translatesAutoresizingMaskIntoConstraints = false
        wmStrokeWidthValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        wmStrokeWidthValueLabel.textColor = textSecondary
        wmStrokeWidthValueLabel.alignment = .right
        wmStrokeWidthValueLabel.translatesAutoresizingMaskIntoConstraints = false

        for v in [
            contentLbl, wmTextField,
            fontLbl, wmFontPopup, colorLbl, wmColorWell,
            sizeLbl, wmFontSizeSlider, wmFontSizeValueLabel,
            strokeLbl, wmStrokeSwitch, wmStrokeColorWell, strokeWidthLbl, wmStrokeWidthSlider, wmStrokeWidthValueLabel
        ] {
            wmTextPanel.addSubview(v)
        }

        NSLayoutConstraint.activate([
            contentLbl.leadingAnchor.constraint(equalTo: wmTextPanel.leadingAnchor, constant: 2),
            contentLbl.topAnchor.constraint(equalTo: wmTextPanel.topAnchor, constant: 4),

            wmTextField.leadingAnchor.constraint(equalTo: contentLbl.trailingAnchor, constant: 10),
            wmTextField.trailingAnchor.constraint(equalTo: wmTextPanel.trailingAnchor),
            wmTextField.centerYAnchor.constraint(equalTo: contentLbl.centerYAnchor),

            fontLbl.leadingAnchor.constraint(equalTo: wmTextPanel.leadingAnchor, constant: 2),
            fontLbl.topAnchor.constraint(equalTo: contentLbl.bottomAnchor, constant: 14),

            wmFontPopup.leadingAnchor.constraint(equalTo: wmTextField.leadingAnchor),
            wmFontPopup.centerYAnchor.constraint(equalTo: fontLbl.centerYAnchor),
            wmFontPopup.widthAnchor.constraint(equalToConstant: 210),

            wmColorWell.trailingAnchor.constraint(equalTo: wmTextPanel.trailingAnchor),
            wmColorWell.centerYAnchor.constraint(equalTo: fontLbl.centerYAnchor),
            wmColorWell.widthAnchor.constraint(equalToConstant: 44),
            wmColorWell.heightAnchor.constraint(equalToConstant: 24),

            colorLbl.trailingAnchor.constraint(equalTo: wmColorWell.leadingAnchor, constant: -8),
            colorLbl.centerYAnchor.constraint(equalTo: fontLbl.centerYAnchor),

            sizeLbl.leadingAnchor.constraint(equalTo: wmTextPanel.leadingAnchor, constant: 2),
            sizeLbl.topAnchor.constraint(equalTo: fontLbl.bottomAnchor, constant: 14),

            wmFontSizeValueLabel.trailingAnchor.constraint(equalTo: wmTextPanel.trailingAnchor, constant: -2),
            wmFontSizeValueLabel.centerYAnchor.constraint(equalTo: sizeLbl.centerYAnchor),
            wmFontSizeValueLabel.widthAnchor.constraint(equalToConstant: 46),

            wmFontSizeSlider.leadingAnchor.constraint(equalTo: wmTextField.leadingAnchor),
            wmFontSizeSlider.trailingAnchor.constraint(equalTo: wmFontSizeValueLabel.leadingAnchor, constant: -8),
            wmFontSizeSlider.centerYAnchor.constraint(equalTo: sizeLbl.centerYAnchor),

            strokeLbl.leadingAnchor.constraint(equalTo: wmTextPanel.leadingAnchor, constant: 2),
            strokeLbl.topAnchor.constraint(equalTo: sizeLbl.bottomAnchor, constant: 14),

            wmStrokeSwitch.leadingAnchor.constraint(equalTo: wmTextField.leadingAnchor),
            wmStrokeSwitch.centerYAnchor.constraint(equalTo: strokeLbl.centerYAnchor),

            wmStrokeColorWell.leadingAnchor.constraint(equalTo: wmStrokeSwitch.trailingAnchor, constant: 10),
            wmStrokeColorWell.centerYAnchor.constraint(equalTo: strokeLbl.centerYAnchor),
            wmStrokeColorWell.widthAnchor.constraint(equalToConstant: 38),
            wmStrokeColorWell.heightAnchor.constraint(equalToConstant: 22),

            strokeWidthLbl.leadingAnchor.constraint(equalTo: wmStrokeColorWell.trailingAnchor, constant: 12),
            strokeWidthLbl.centerYAnchor.constraint(equalTo: strokeLbl.centerYAnchor),

            wmStrokeWidthValueLabel.trailingAnchor.constraint(equalTo: wmTextPanel.trailingAnchor, constant: -2),
            wmStrokeWidthValueLabel.centerYAnchor.constraint(equalTo: strokeLbl.centerYAnchor),
            wmStrokeWidthValueLabel.widthAnchor.constraint(equalToConstant: 46),

            wmStrokeWidthSlider.leadingAnchor.constraint(equalTo: strokeWidthLbl.trailingAnchor, constant: 6),
            wmStrokeWidthSlider.trailingAnchor.constraint(equalTo: wmStrokeWidthValueLabel.leadingAnchor, constant: -8),
            wmStrokeWidthSlider.centerYAnchor.constraint(equalTo: strokeLbl.centerYAnchor)
        ])
    }

    private func setupWatermarkEmojiPanel() {
        let emojiLbl = makeInlineLabel("表情符号")
        wmEmojiField.placeholderString = "输入或选择下方表情"
        wmEmojiField.delegate = self
        wmEmojiField.translatesAutoresizingMaskIntoConstraints = false

        let presetsStack = NSStackView()
        presetsStack.orientation = .horizontal
        presetsStack.spacing = 4
        presetsStack.translatesAutoresizingMaskIntoConstraints = false
        for (idx, em) in WatermarkConfig.presetEmojis.enumerated() {
            let b = NSButton(title: em, target: self, action: #selector(wmPresetEmojiTapped(_:)))
            b.tag = idx
            b.bezelStyle = .rounded
            b.controlSize = .small
            presetsStack.addArrangedSubview(b)
        }

        let sizeLbl = makeInlineLabel("默认大小")
        wmEmojiSizeSlider.target = self
        wmEmojiSizeSlider.action = #selector(wmEmojiSizeChanged(_:))
        wmEmojiSizeSlider.translatesAutoresizingMaskIntoConstraints = false
        wmEmojiSizeValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        wmEmojiSizeValueLabel.textColor = textSecondary
        wmEmojiSizeValueLabel.alignment = .right
        wmEmojiSizeValueLabel.translatesAutoresizingMaskIntoConstraints = false

        for v in [emojiLbl, wmEmojiField, presetsStack, sizeLbl, wmEmojiSizeSlider, wmEmojiSizeValueLabel] {
            wmEmojiPanel.addSubview(v)
        }

        NSLayoutConstraint.activate([
            emojiLbl.leadingAnchor.constraint(equalTo: wmEmojiPanel.leadingAnchor, constant: 2),
            emojiLbl.topAnchor.constraint(equalTo: wmEmojiPanel.topAnchor, constant: 4),

            wmEmojiField.leadingAnchor.constraint(equalTo: emojiLbl.trailingAnchor, constant: 10),
            wmEmojiField.centerYAnchor.constraint(equalTo: emojiLbl.centerYAnchor),
            wmEmojiField.widthAnchor.constraint(equalToConstant: 80),

            presetsStack.leadingAnchor.constraint(equalTo: wmEmojiField.trailingAnchor, constant: 8),
            presetsStack.trailingAnchor.constraint(lessThanOrEqualTo: wmEmojiPanel.trailingAnchor),
            presetsStack.centerYAnchor.constraint(equalTo: emojiLbl.centerYAnchor),

            sizeLbl.leadingAnchor.constraint(equalTo: wmEmojiPanel.leadingAnchor, constant: 2),
            sizeLbl.topAnchor.constraint(equalTo: emojiLbl.bottomAnchor, constant: 22),

            wmEmojiSizeValueLabel.trailingAnchor.constraint(equalTo: wmEmojiPanel.trailingAnchor, constant: -2),
            wmEmojiSizeValueLabel.centerYAnchor.constraint(equalTo: sizeLbl.centerYAnchor),
            wmEmojiSizeValueLabel.widthAnchor.constraint(equalToConstant: 46),

            wmEmojiSizeSlider.leadingAnchor.constraint(equalTo: wmEmojiField.leadingAnchor),
            wmEmojiSizeSlider.trailingAnchor.constraint(equalTo: wmEmojiSizeValueLabel.leadingAnchor, constant: -8),
            wmEmojiSizeSlider.centerYAnchor.constraint(equalTo: sizeLbl.centerYAnchor)
        ])
    }

    private func setupWatermarkImagePanel() {
        let imgLbl = makeInlineLabel("水印图片")
        wmImagePathLabel.font = NSFont.systemFont(ofSize: 12)
        wmImagePathLabel.textColor = textSecondary
        wmImagePathLabel.lineBreakMode = .byTruncatingMiddle
        wmImagePathLabel.translatesAutoresizingMaskIntoConstraints = false

        let pickBtn = NSButton(title: "选择图片...", target: self, action: #selector(wmPickImageTapped))
        pickBtn.bezelStyle = .rounded
        pickBtn.controlSize = .small
        pickBtn.translatesAutoresizingMaskIntoConstraints = false

        let sizeLbl = makeInlineLabel("最大尺寸")
        wmImageSizeSlider.target = self
        wmImageSizeSlider.action = #selector(wmImageSizeChanged(_:))
        wmImageSizeSlider.translatesAutoresizingMaskIntoConstraints = false
        wmImageSizeValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        wmImageSizeValueLabel.textColor = textSecondary
        wmImageSizeValueLabel.alignment = .right
        wmImageSizeValueLabel.translatesAutoresizingMaskIntoConstraints = false

        for v in [imgLbl, wmImagePathLabel, pickBtn, sizeLbl, wmImageSizeSlider, wmImageSizeValueLabel] {
            wmImagePanel.addSubview(v)
        }

        NSLayoutConstraint.activate([
            imgLbl.leadingAnchor.constraint(equalTo: wmImagePanel.leadingAnchor, constant: 2),
            imgLbl.topAnchor.constraint(equalTo: wmImagePanel.topAnchor, constant: 4),

            pickBtn.trailingAnchor.constraint(equalTo: wmImagePanel.trailingAnchor),
            pickBtn.centerYAnchor.constraint(equalTo: imgLbl.centerYAnchor),

            wmImagePathLabel.leadingAnchor.constraint(equalTo: imgLbl.trailingAnchor, constant: 10),
            wmImagePathLabel.trailingAnchor.constraint(equalTo: pickBtn.leadingAnchor, constant: -8),
            wmImagePathLabel.centerYAnchor.constraint(equalTo: imgLbl.centerYAnchor),

            sizeLbl.leadingAnchor.constraint(equalTo: wmImagePanel.leadingAnchor, constant: 2),
            sizeLbl.topAnchor.constraint(equalTo: imgLbl.bottomAnchor, constant: 22),

            wmImageSizeValueLabel.trailingAnchor.constraint(equalTo: wmImagePanel.trailingAnchor, constant: -2),
            wmImageSizeValueLabel.centerYAnchor.constraint(equalTo: sizeLbl.centerYAnchor),
            wmImageSizeValueLabel.widthAnchor.constraint(equalToConstant: 46),

            wmImageSizeSlider.leadingAnchor.constraint(equalTo: wmImagePathLabel.leadingAnchor),
            wmImageSizeSlider.trailingAnchor.constraint(equalTo: wmImageSizeValueLabel.leadingAnchor, constant: -8),
            wmImageSizeSlider.centerYAnchor.constraint(equalTo: sizeLbl.centerYAnchor)
        ])
    }

    private func makeInlineLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        l.textColor = textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    private func makeCard() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = cardBg.cgColor
        v.layer?.cornerRadius = 10
        v.layer?.borderWidth = 0.75
        v.layer?.borderColor = cardBorder.cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        l.textColor = textSecondary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    private func makeHairline() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.06).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeToggleRow(title: String, subtitle: String, toggle: NSSwitch) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let t = NSTextField(labelWithString: title)
        t.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        t.textColor = textPrimary
        t.translatesAutoresizingMaskIntoConstraints = false

        let s = NSTextField(wrappingLabelWithString: subtitle)
        s.font = NSFont.systemFont(ofSize: 11.5)
        s.textColor = textSecondary
        s.translatesAutoresizingMaskIntoConstraints = false

        toggle.controlSize = .small
        toggle.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(t)
        row.addSubview(s)
        row.addSubview(toggle)

        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            t.topAnchor.constraint(equalTo: row.topAnchor, constant: 9),
            t.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),

            s.leadingAnchor.constraint(equalTo: t.leadingAnchor),
            s.topAnchor.constraint(equalTo: t.bottomAnchor, constant: 2),
            s.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -12),

            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func makePermissionRow(title: String, badge: NSTextField, action: Selector) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let t = NSTextField(labelWithString: title)
        t.font = NSFont.systemFont(ofSize: 13)
        t.textColor = textPrimary
        t.translatesAutoresizingMaskIntoConstraints = false

        badge.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        badge.translatesAutoresizingMaskIntoConstraints = false

        let openBtn = NSButton(title: "前往设置", target: self, action: action)
        openBtn.bezelStyle = .rounded
        openBtn.controlSize = .small
        openBtn.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(t)
        row.addSubview(badge)
        row.addSubview(openBtn)

        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            t.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            openBtn.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            openBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            badge.trailingAnchor.constraint(equalTo: openBtn.leadingAnchor, constant: -10),
            badge.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    func refreshStates() {
        let settings = AppSettings.shared
        launchSwitch.state = settings.launchAtLogin ? .on : .off
        showMainSwitch.state = settings.showMainWindowOnLaunch ? .on : .off
        showMainSwitch.isEnabled = true
        showMenuBarSwitch.state = settings.showMenuBarIcon ? .on : .off

        shortcutRecorder.setCombo(HotKeyManager.shared.currentCombo)
        refreshDefaultButtonState()

        let hasSR = ScreenCaptureEngine.hasScreenRecordingPermission()
        screenPermBadge.stringValue = hasSR ? "已授权" : "未授权"
        screenPermBadge.textColor = hasSR ? weChatGreen : NSColor(calibratedRed: 0.90, green: 0.30, blue: 0.30, alpha: 1.0)

        recordAudioSwitch.state = settings.recordSystemAudio ? .on : .off
        solidMosaicSwitch.state = settings.solidMosaicMode ? .on : .off

        let wm = settings.watermarkConfig
        wmScreenshotSwitch.state = wm.enabledForScreenshot ? .on : .off
        wmGIFSwitch.state = wm.enabledForGIF ? .on : .off
        wmVideoSwitch.state = wm.enabledForVideo ? .on : .off

        wmKindSegment.selectedSegment = WatermarkKind.allCases.firstIndex(of: wm.kind) ?? 0
        refreshWatermarkKindVisibility(wm.kind)

        wmTextField.stringValue = wm.text
        if let fontIdx = WatermarkConfig.presetFonts.firstIndex(where: { $0.name == wm.fontName }) {
            wmFontPopup.selectItem(at: fontIdx)
        }
        wmFontSizeSlider.doubleValue = Double(wm.fontSize)
        wmFontSizeValueLabel.stringValue = "\(Int(wm.fontSize.rounded())) pt"
        wmColorWell.color = wm.textColor
        wmStrokeSwitch.state = wm.strokeEnabled ? .on : .off
        wmStrokeColorWell.color = wm.strokeColor
        wmStrokeColorWell.isEnabled = wm.strokeEnabled
        wmStrokeWidthSlider.doubleValue = Double(wm.clampedStrokeWidth)
        wmStrokeWidthSlider.isEnabled = wm.strokeEnabled
        wmStrokeWidthValueLabel.stringValue = String(format: "%.1f pt", Double(wm.clampedStrokeWidth))
        wmPreviewView.config = wm

        wmEmojiField.stringValue = wm.emoji
        wmEmojiSizeSlider.doubleValue = Double(wm.emojiSize)
        wmEmojiSizeValueLabel.stringValue = "\(Int(wm.emojiSize.rounded())) pt"

        wmImagePathLabel.stringValue = wm.imagePath.isEmpty ? "未选择图片" : URL(fileURLWithPath: wm.imagePath).lastPathComponent
        wmImageSizeSlider.doubleValue = Double(wm.imageMaxDimension)
        wmImageSizeValueLabel.stringValue = "\(Int(wm.imageMaxDimension.rounded())) pt"

        let opacityPct = Int((wm.opacity * 100).rounded())
        wmOpacitySlider.doubleValue = Double(opacityPct)
        wmOpacityValueLabel.stringValue = "\(opacityPct)%"

        if let posIdx = WatermarkPosition.allCases.firstIndex(of: wm.defaultPosition) {
            wmPositionPopup.selectItem(at: posIdx)
        }
    }

    private func refreshWatermarkKindVisibility(_ kind: WatermarkKind) {
        wmTextPanel.isHidden = (kind != .text)
        wmEmojiPanel.isHidden = (kind != .emoji)
        wmImagePanel.isHidden = (kind != .image)
        if kind == .text {
            wmPreviewTopConstraint?.constant = 142
            wmPreviewHeightConstraint?.constant = 64
        } else {
            wmPreviewTopConstraint?.constant = 82
            wmPreviewHeightConstraint?.constant = 124
        }
        wmPreviewView.needsDisplay = true
    }

    private func refreshDefaultButtonState() {
        let isWeChat = (HotKeyManager.shared.currentCombo?.isWeChatDefault == true)
        defaultShortcutBtn.isEnabled = !isWeChat
        defaultShortcutBtn.title = isWeChat ? "已设 ⌃⌘A" : "设为 ⌃⌘A"
    }

    // MARK: - Actions

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        shortcutRecorder.stopRecording(restorePrevious: true)
        let showMedia = (sender.selectedSegment == 1)
        generalTabContainer.isHidden = showMedia
        mediaTabContainer.isHidden = !showMedia
    }

    @objc private func captureNowTapped() {
        orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.onStartCapture?()
        }
    }

    @objc private func quitAppTapped() {
        NSApp.terminate(nil)
    }

    @objc private func launchAtLoginToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        let (ok, msg) = AppSettings.shared.setLaunchAtLogin(desired)
        if !ok {
            sender.state = desired ? .off : .on
        }
        showMainSwitch.isEnabled = true
        if let msg = msg {
            ToastHUD.show(msg, duration: 2.6)
        } else {
            ToastHUD.show(desired ? "已开启开机自动启动" : "已关闭开机自动启动")
        }
    }

    @objc private func showMainWindowToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        AppSettings.shared.showMainWindowOnLaunch = desired
        ToastHUD.show(desired ? "开机自启时将展示主界面" : "开机自启时将静默后台运行")
    }

    @objc private func showMenuBarToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        AppSettings.shared.showMenuBarIcon = desired
        if !desired {
            ToastHUD.show("已隐藏菜单栏图标，可随时在设置主界面右下角退出 WeSnap", duration: 2.6)
        } else {
            ToastHUD.show("已在菜单栏显示 WeSnap 图标")
        }
    }

    @objc private func recordAudioToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        AppSettings.shared.recordSystemAudio = desired
        ToastHUD.show(desired ? "MP4 录制将默认包含系统音频" : "MP4 录制将默认静音")
    }

    @objc private func solidMosaicToggled(_ sender: NSSwitch) {
        let desired = (sender.state == .on)
        AppSettings.shared.solidMosaicMode = desired
        ToastHUD.show(desired ? "已开启高安全实心遮罩模式" : "已切换为抗 Depix 像素马赛克")
    }

    private func updateWatermarkConfig(_ mutate: (inout WatermarkConfig) -> Void) {
        isUpdatingWatermarkLocally = true
        defer { isUpdatingWatermarkLocally = false }
        var cfg = AppSettings.shared.watermarkConfig
        mutate(&cfg)
        AppSettings.shared.watermarkConfig = cfg
        wmPreviewView.config = cfg
    }

    @objc private func wmFormatToggled(_ sender: NSSwitch) {
        updateWatermarkConfig { cfg in
            cfg.enabledForScreenshot = (wmScreenshotSwitch.state == .on)
            cfg.enabledForGIF = (wmGIFSwitch.state == .on)
            cfg.enabledForVideo = (wmVideoSwitch.state == .on)
        }
    }

    @objc private func wmKindChanged(_ sender: NSSegmentedControl) {
        let idx = max(0, min(WatermarkKind.allCases.count - 1, sender.selectedSegment))
        let kind = WatermarkKind.allCases[idx]
        updateWatermarkConfig { $0.kind = kind }
        refreshWatermarkKindVisibility(kind)
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField {
            if field === wmTextField {
                updateWatermarkConfig { $0.text = field.stringValue }
            } else if field === wmEmojiField {
                updateWatermarkConfig { $0.emoji = field.stringValue }
            }
        }
    }

    @objc private func wmFontChanged(_ sender: NSPopUpButton) {
        let idx = max(0, min(WatermarkConfig.presetFonts.count - 1, sender.indexOfSelectedItem))
        let fontName = WatermarkConfig.presetFonts[idx].name
        updateWatermarkConfig { $0.fontName = fontName }
    }

    @objc private func wmFontSizeChanged(_ sender: NSSlider) {
        let val = CGFloat(sender.doubleValue.rounded())
        wmFontSizeValueLabel.stringValue = "\(Int(val)) pt"
        updateWatermarkConfig { $0.fontSize = val }
    }

    @objc private func wmColorChanged(_ sender: NSColorWell) {
        let hex = WatermarkConfig.hexString(from: sender.color)
        updateWatermarkConfig { $0.textColorHex = hex }
    }

    @objc private func wmStrokeToggled(_ sender: NSSwitch) {
        let enabled = (sender.state == .on)
        wmStrokeColorWell.isEnabled = enabled
        wmStrokeWidthSlider.isEnabled = enabled
        updateWatermarkConfig { $0.strokeEnabled = enabled }
    }

    @objc private func wmStrokeColorChanged(_ sender: NSColorWell) {
        let hex = WatermarkConfig.hexString(from: sender.color)
        updateWatermarkConfig { $0.strokeColorHex = hex }
    }

    @objc private func wmStrokeWidthChanged(_ sender: NSSlider) {
        let val = CGFloat((sender.doubleValue * 2.0).rounded() / 2.0)
        wmStrokeWidthValueLabel.stringValue = String(format: "%.1f pt", Double(val))
        updateWatermarkConfig { $0.strokeWidth = val }
    }

    @objc private func wmPresetEmojiTapped(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < WatermarkConfig.presetEmojis.count else { return }
        let em = WatermarkConfig.presetEmojis[sender.tag]
        wmEmojiField.stringValue = em
        updateWatermarkConfig { $0.emoji = em }
    }

    @objc private func wmEmojiSizeChanged(_ sender: NSSlider) {
        let val = CGFloat(sender.doubleValue.rounded())
        wmEmojiSizeValueLabel.stringValue = "\(Int(val)) pt"
        updateWatermarkConfig { $0.emojiSize = val }
    }

    @objc private func wmPickImageTapped() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .webP, .gif]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "选择水印图片"
        if panel.runModal() == .OK, let url = panel.url {
            WatermarkRenderer.invalidateImageCache()
            wmImagePathLabel.stringValue = url.lastPathComponent
            updateWatermarkConfig { $0.imagePath = url.path }
            ToastHUD.show("已设置水印图片：\(url.lastPathComponent)")
        }
    }

    @objc private func wmImageSizeChanged(_ sender: NSSlider) {
        let val = CGFloat(sender.doubleValue.rounded())
        wmImageSizeValueLabel.stringValue = "\(Int(val)) pt"
        updateWatermarkConfig { $0.imageMaxDimension = val }
    }

    @objc private func wmOpacityChanged(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        wmOpacityValueLabel.stringValue = "\(pct)%"
        updateWatermarkConfig { $0.opacity = CGFloat(pct) / 100.0 }
    }

    @objc private func wmPositionChanged(_ sender: NSPopUpButton) {
        let idx = max(0, min(WatermarkPosition.allCases.count - 1, sender.indexOfSelectedItem))
        let pos = WatermarkPosition.allCases[idx]
        updateWatermarkConfig { $0.defaultPosition = pos }
    }

    @objc private func setWeChatDefaultTapped() {
        shortcutRecorder.stopRecording(restorePrevious: false)
        if HotKeyManager.shared.setWeChatShortcut() {
            shortcutRecorder.setCombo(.weChatDefault)
            refreshDefaultButtonState()
            ToastHUD.show("已设为 ⌃⌘A（微信同款）")
        } else {
            shortcutRecorder.setCombo(HotKeyManager.shared.currentCombo)
            refreshDefaultButtonState()
            ToastHUD.show("⌃⌘A 已被其他应用占用（如微信），请先在微信中修改或录制其他快捷键", duration: 2.8)
        }
    }

    @objc private func openScreenRecordingPrefs() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        shortcutRecorder.stopRecording(restorePrevious: true)
    }

    func windowWillClose(_ notification: Notification) {
        shortcutRecorder.stopRecording(restorePrevious: true)
        if NSColorPanel.sharedColorPanelExists {
            NSColorPanel.shared.orderOut(nil)
        }
    }
}
