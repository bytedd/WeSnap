import Cocoa
import SwiftUI

private final class SpyToolbarDelegate: ToolbarViewDelegate {
    var openedSettingsCount = 0
    var startedGIFCount = 0
    var mp4AudioChoices: [RecordingAudioSelection] = []
    var tappedDoneCount = 0
    var insertImageCount = 0
    var selectedTools: [AnnotationTool] = []
    var updatedStyles: [AnnotationStyle] = []
    var selectedEmojis: [String] = []

    func toolbarDidSelectTool(_ tool: AnnotationTool) { selectedTools.append(tool) }
    func toolbarDidUpdateStyle(_ style: AnnotationStyle) { updatedStyles.append(style) }
    func toolbarDidSelectEmoji(_ symbol: String) { selectedEmojis.append(symbol) }
    func toolbarDidTapInsertImage() { insertImageCount += 1 }
    func toolbarDidToggleAnnotationDrag(_ enabled: Bool) {}
    func toolbarDidToggleWatermarkEdit(_ enabled: Bool) {}
    func toolbarDidStartRecording(format: RecordingFormat, audioSelection: RecordingAudioSelection) {
        if format == .gif && audioSelection == .silent { startedGIFCount += 1 }
        if format == .mp4 { mp4AudioChoices.append(audioSelection) }
    }
    func toolbarDidTapUndo() {}
    func toolbarDidTapRedo() {}
    func toolbarDidTapOCR() {}
    func toolbarDidTapPin() {}
    func toolbarDidTapSave() {}
    func toolbarDidTapCancel() {}
    func toolbarDidTapDone() { tappedDoneCount += 1 }
    func toolbarDidTapOpenSettings() { openedSettingsCount += 1 }
}

enum ToolbarAndOCRUITests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.ui, "ToolbarView: semantic control order, style bar layout, zero removed-shortcut tooltips & delegate actions") {
            let spy = SpyToolbarDelegate()
            let toolbar = ToolbarView(frame: .zero)
            toolbar.delegate = spy
            let savedAudio = AppSettings.shared.recordingAudioSelection
            for (index, _) in RecordingAudioSelection.all.enumerated() {
                let item = NSMenuItem()
                item.tag = index
                toolbar.startMP4Recording(item)
            }
            expectEqual(spy.mp4AudioChoices, RecordingAudioSelection.all)
            expectEqual(AppSettings.shared.recordingAudioSelection, savedAudio, "Single-session selection must not mutate defaults")

            let forbiddenHints = ["(1)", "(2)", "(3)", "(4)", "(5)", "(6)", "⌘Z", "⌘S", "(Enter)"]
            let allViews = findDescendants(in: toolbar, ofType: NSView.self)
            var badTooltips: [String] = []
            for v in allViews {
                if let tip = v.toolTip {
                    for hint in forbiddenHints where tip.contains(hint) {
                        badTooltips.append("'\(tip)' contains '\(hint)'")
                    }
                }
            }
            expect(badTooltips.isEmpty, "Toolbar must not advertise removed shortcut tooltips: \(badTooltips)")

            for tool: AnnotationTool in [.none, .rectangle, .line, .mosaic, .solidMask, .emoji, .text] {
                if toolbar.activeTool != tool {
                    toolbar.selectTool(tool)
                }
                let sz = toolbar.preferredSize
                toolbar.frame = NSRect(origin: .zero, size: sz)
                toolbar.layoutBars(styleBarBelow: true)
                toolbar.layoutSubtreeIfNeeded()
                auditViewHierarchy(toolbar, context: "ToolbarView.\(tool)", checkAmbiguity: false)
                expectEqual(toolbar.showsStyleBar, tool != .none, "Style bar visibility must match active tool state for \(tool)")
            }

            expect(toolbar.preferredSize.width > 600, "Toolbar dynamic fittingSize must accommodate all controls")
            expect(toolbar.preferredSize.width < 920, "Toolbar main bar width should stay compact after tightening item spacing")
            toolbar.setAnnotationDragEnabled(false)
            expect(!toolbar.isAnnotationDragEnabled)
            toolbar.setAnnotationDragEnabled(true)
            expect(toolbar.isAnnotationDragEnabled)

            // Semantic accessibilityIdentifier lookup instead of brittle subview array indices
            let mainBar = try require(findView(in: toolbar, identifier: "toolbar.mainBar"), "toolbar.mainBar must exist")
            let doneBtn = try require(findView(in: mainBar, identifier: "toolbar.done") as? NSButton, "toolbar.done must exist")
            let cancelBtn = try require(findView(in: mainBar, identifier: "toolbar.cancel") as? NSButton, "toolbar.cancel must exist")
            let settingsBtn = try require(findView(in: mainBar, identifier: "toolbar.openSettings") as? NSButton, "toolbar.openSettings must exist")
            let gifBtn = try require(findView(in: mainBar, identifier: "toolbar.recordGIF") as? NSButton, "toolbar.recordGIF must exist")

            let mainButtons = findDescendants(in: mainBar, ofType: NSButton.self)
            let maxMinX = mainButtons.map(\.frame.minX).max() ?? -1
            expectEqual(doneBtn.frame.minX, maxMinX, "Done checkmark must be strictly the rightmost button in mainBar")
            expect(settingsBtn.frame.maxX < cancelBtn.frame.minX && cancelBtn.frame.maxX < doneBtn.frame.minX, "Order must be Open Settings -> Cancel -> Done")

            let lineBtn = try require(findView(in: mainBar, identifier: "toolbar.tool.line") as? NSButton, "toolbar.tool.line must exist")
            let arrowBtn = try require(findView(in: mainBar, identifier: "toolbar.tool.arrow") as? NSButton, "toolbar.tool.arrow must exist")
            let brushBtn = try require(findView(in: mainBar, identifier: "toolbar.tool.brush") as? NSButton, "toolbar.tool.brush must exist")
            expect(arrowBtn.frame.maxX < lineBtn.frame.minX && lineBtn.frame.maxX < brushBtn.frame.minX, "Line tool must sit between arrow and brush")

            let hModeBtn = try require(findView(in: toolbar, identifier: "toolbar.lineMode.horizontal") as? NSButton, "toolbar.lineMode.horizontal must exist")
            let vModeBtn = try require(findView(in: toolbar, identifier: "toolbar.lineMode.vertical") as? NSButton, "toolbar.lineMode.vertical must exist")
            let fModeBtn = try require(findView(in: toolbar, identifier: "toolbar.lineMode.free") as? NSButton, "toolbar.lineMode.free must exist")
            let pModeBtn = try require(findView(in: toolbar, identifier: "toolbar.lineMode.polyline") as? NSButton, "toolbar.lineMode.polyline must exist")
            expect(hModeBtn.isHidden && vModeBtn.isHidden && fModeBtn.isHidden && pModeBtn.isHidden, "Line mode buttons must be hidden when non-line tool is active")

            toolbar.selectTool(.line)
            toolbar.layoutBars(styleBarBelow: true)
            expect(!hModeBtn.isHidden && !vModeBtn.isHidden && !fModeBtn.isHidden && !pModeBtn.isHidden, "All 4 line mode buttons must be visible when .line is active")
            vModeBtn.performClick(nil)
            expectEqual(toolbar.style.lineOrientation, .vertical)
            fModeBtn.performClick(nil)
            expectEqual(toolbar.style.lineOrientation, .free)
            pModeBtn.performClick(nil)
            expectEqual(toolbar.style.lineOrientation, .polyline)
            expectEqual(spy.updatedStyles.last?.lineOrientation, .polyline)

            let imageBtn = try require(findView(in: mainBar, identifier: "toolbar.insertImage") as? NSButton)
            imageBtn.performClick(nil)
            expectEqual(spy.insertImageCount, 1, "Image button routes to native picker")
            doneBtn.performClick(nil)
            settingsBtn.performClick(nil)
            gifBtn.performClick(nil)
            expectEqual(spy.tappedDoneCount, 1)
            expectEqual(spy.openedSettingsCount, 1)
            expectEqual(spy.startedGIFCount, 1)
        }

        r.register(.ui, "ShortcutRecorderView & SwiftUI menu panel: layout and global watermark state transitions") {
            let recorder = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 126, height: 30))
            recorder.layoutSubtreeIfNeeded()
            auditViewHierarchy(recorder, context: "ShortcutRecorderView.unset")

            recorder.setCombo(.weChatDefault)
            recorder.layoutSubtreeIfNeeded()
            auditViewHierarchy(recorder, context: "ShortcutRecorderView.set")
            assertNoSiblingOverlap(in: recorder, context: "ShortcutRecorderView.set")

            recorder.setCombo(nil)
            recorder.layoutSubtreeIfNeeded()
            auditViewHierarchy(recorder, context: "ShortcutRecorderView.cleared")

            let menu = MenuBarPanelModel()
            menu.refresh()
            menu.setRecordSystemAudio(true)
            menu.setRecordMicrophone(true)
            let media = MediaSettingsModel()
            expect(media.recordSystemAudio && media.recordMicrophone)
            media.setRecordMicrophone(false)
            menu.refresh()
            expect(menu.recordSystemAudio && !menu.recordMicrophone)
            expect(!menu.watermarkEnabled, "Menu watermark starts off")
            var stored = AppSettings.shared.watermarkConfig
            stored.enabledForGIF = true
            AppSettings.shared.watermarkConfig = stored
            menu.refresh()
            expectEqual(menu.enabledFormatCount, 1)
            menu.setWatermarkEnabled(false)
            expect(!menu.watermarkEnabled)
            expectEqual(menu.enabledFormatCount, 0)
            menu.setWatermarkEnabled(true)
            expect(menu.watermarkEnabled)
            expectEqual(menu.enabledFormatCount, 1)
            expect(AppSettings.shared.watermarkConfig.enabledForGIF)
            expect(!AppSettings.shared.watermarkConfig.enabledForScreenshot)
            let host = NSHostingView(rootView: MenuBarPanelView(model: menu))
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            expect(size.width >= 240 && size.width <= 280, "Menu popover must remain compact")
            expect(size.height >= 220 && size.height <= 410, "All menu actions must fit native popover")
        }

        r.register(.ui, "OCRSidePanelView: auto-wrap (0 horizontal clip) & instant precomputed line display") {
            let panel = OCRSidePanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 340))
            panel.layoutSubtreeIfNeeded()
            auditViewHierarchy(panel, context: "OCRSidePanelView")

            let tv = try require(findView(in: panel, identifier: "ocrSidePanel.textView") as? NSTextView, "ocrSidePanel.textView must exist")
            let statusLbl = try require(findView(in: panel, identifier: "ocrSidePanel.statusLabel") as? NSTextField, "ocrSidePanel.statusLabel must exist")
            let tc = try require(tv.textContainer)
            let lm = try require(tv.layoutManager)

            expect(tc.widthTracksTextView, "OCR NSTextView must track container width")
            expectEqual(tc.lineBreakMode, .byWordWrapping)

            let longText = String(repeating: "这是一段用来验证右侧提取文字面板绝不截断的超长测试文本1234567890", count: 5)
            tv.string = longText
            panel.layoutSubtreeIfNeeded()
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            expect(used.width <= panel.bounds.width, "Wrapped OCR text width (\(used.width)) must not exceed panel width (\(panel.bounds.width))")
            let inset = tv.textContainerInset.width
            expect(inset + used.maxX <= panel.bounds.width + 0.5,
                   "Wrapped glyph right edge (\(inset + used.maxX)) must account for textContainerInset and stay inside panel")
            expect(used.height > 40, "Long OCR text must wrap onto multiple lines")

            // Precomputed lines reuse populates formatted text & status label immediately.
            let sampleLine = makeOCRLine("WeSnap Instant OCR", x: 0.1, y: 0.8, totalWidth: 0.5, height: 0.05)
            panel.displayPrecomputedLines([sampleLine])
            expectEqual(tv.string, "WeSnap Instant OCR")
            expect(statusLbl.stringValue.contains("共"), "Status label must report recognized character count")

            let spacedLine = makeOCRLine("   你好   WeSnap   ", x: 0.1, y: 0.8, totalWidth: 0.5, height: 0.05)
            panel.displayPrecomputedLines([spacedLine])
            expect(statusLbl.stringValue.contains("共 8 字"),
                   "Status count must exclude indentation/column whitespace, got: \(statusLbl.stringValue)")

            panel.displayPrecomputedLines([])
            expectEqual(tv.string, "")
            expectEqual(statusLbl.stringValue, "未检测到文字")
        }
    }
}
