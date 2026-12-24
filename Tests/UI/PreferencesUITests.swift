import Cocoa

enum PreferencesUITests {
    private static let fixedScreen = NSRect(x: 0, y: 0, width: 1728, height: 1080)

    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.ui, "PreferencesWindow: General & Media tabs (all 3 watermark kinds) zero-clipping, no overlaps & Quit placement") {
            _ = NSApplication.shared
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: fixedScreen)
            defer { win.close() }

            let root = try require(win.contentView, "PreferencesWindow must have contentView")
            root.layoutSubtreeIfNeeded()

            // 1. General tab layout audit & forced light appearance
            expectEqual(win.appearance?.name, .aqua, "PreferencesWindow must force light .aqua appearance")
            auditViewHierarchy(root, context: "PreferencesWindow.General")
            assertNoSiblingOverlap(in: root, context: "PreferencesWindow.General.root")

            let lowestY = root.subviews.filter { !$0.isHidden }.map { layoutAuditRect($0).minY }.min() ?? -1
            expect(lowestY >= 14.0, "Bottom-most control must keep >= 14pt margin (got \(lowestY)pt)")

            // Quit button located semantically by accessibilityIdentifier
            let quitBtn = try require(findView(in: root, identifier: "prefs.quitButton") as? NSButton, "Quit button must exist")
            expect(!quitBtn.isHidden, "Main window Quit button must be visible")
            let quitRect = layoutAuditRect(quitBtn)
            expect(quitRect.minX > root.bounds.midX, "Quit button must sit in the right half")
            expect(quitRect.minY >= 10 && quitRect.maxY < root.bounds.midY, "Quit button must sit in bottom footer")

            // 2. Switch to Media tab via accessibilityIdentifier & audit all 3 watermark kinds
            let tabControl = try require(findView(in: root, identifier: "prefs.tabControl") as? NSSegmentedControl, "Tab switcher must exist")
            tabControl.selectedSegment = 1
            if let action = tabControl.action {
                tabControl.sendAction(action, to: tabControl.target)
            }

            let previewView = try require(findView(in: root, identifier: "prefs.wmPreviewView") as? WatermarkPreviewView, "Media tab must contain WatermarkPreviewView")
            let kindSeg = try require(findView(in: root, identifier: "prefs.wmKindSegment") as? NSSegmentedControl, "Media tab must contain watermark kind selector")
            expectEqual(kindSeg.segmentCount, 3)

            var previewHeights: [CGFloat] = []
            for idx in 0..<3 {
                kindSeg.selectedSegment = idx
                if let action = kindSeg.action {
                    kindSeg.sendAction(action, to: kindSeg.target)
                }
                root.layoutSubtreeIfNeeded()
                expect(!previewView.isHidden, "WatermarkPreviewView must stay visible for kind \(idx)")
                expect(previewView.frame.height >= 48 && previewView.frame.width >= 200, "WatermarkPreviewView must maintain usable preview area for kind \(idx)")
                previewHeights.append(previewView.frame.height)
                auditViewHierarchy(root, context: "PreferencesWindow.Media.kind\(idx)")
                assertNoSiblingOverlap(in: root, context: "PreferencesWindow.Media.root.kind\(idx)")
            }
            expect(previewHeights[1] > previewHeights[0] && previewHeights[2] > previewHeights[0], "Emoji and Image watermark previews should expand taller than compact Text preview")
        }

        r.register(.ui, "PreferencesWindow: windowDidResignKey stops active shortcut recording & resumes HotKeyManager") {
            _ = NSApplication.shared
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: fixedScreen)
            defer { win.close() }

            win.beginShortcutRecordingForTesting()
            expect(win.isShortcutRecording, "Recorder must enter recording state")
            expect(HotKeyManager.shared.isSuspendedForRecording, "HotKeyManager must be suspended while recording")

            win.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: win))
            expect(!win.isShortcutRecording, "windowDidResignKey must exit shortcut recording mode")
            expect(!HotKeyManager.shared.isSuspendedForRecording, "windowDidResignKey must resume HotKeyManager so global hotkey is never stuck suspended")
        }
    }
}
