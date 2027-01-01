import Cocoa
import SwiftUI

enum PreferencesUITests {
    private static let fixedScreen = NSRect(x: 0, y: 0, width: 1728, height: 1080)

    @MainActor
    private static func waitForLayout(_ win: PreferencesWindow, keys: [String]) {
        win.contentView?.layoutSubtreeIfNeeded()
        expectEventually(timeout: 3, "SwiftUI layout must report \(keys.joined(separator: ", "))") {
            keys.allSatisfy { key in
                guard let rect = win.settingsModel.layoutFrames[key] else { return false }
                return rect.width > 0 && rect.height > 0 && !rect.isInfinite
            }
        }
    }

    @MainActor
    private static func assertShell(_ win: PreferencesWindow) throws {
        let root = try require(win.contentView)
        let frames = win.settingsModel.layoutFrames
        let header = try require(frames["header"])
        let tabs = try require(frames["tabs"])
        let page = try require(frames["page"])
        let footer = try require(frames["footer"])
        let quit = try require(frames["quit"])
        let bounds = CGRect(origin: .zero, size: root.bounds.size)
        let tolerance: CGFloat = 1.0
        for (name, rect) in [("header", header), ("tabs", tabs), ("page", page), ("footer", footer), ("quit", quit)] {
            expect(bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(rect), "\(name) must remain in the SwiftUI window")
        }
        expect(header.maxY <= tabs.minY + tolerance, "Header must not overlap tab control")
        expect(tabs.maxY <= page.minY + tolerance, "Tab control must not overlap scrolling content")
        expect(page.maxY <= footer.minY + tolerance, "Scrolling content must not overlap pinned footer")
        expect(footer.insetBy(dx: -tolerance, dy: -tolerance).contains(quit), "Quit must remain in footer")
        expect(quit.minX > bounds.midX, "Quit must remain bottom-right")
    }

    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.ui, "PreferencesWindow: SwiftUI shell, all watermark kinds, actual layout geometry and pinned footer") {
            _ = NSApplication.shared
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: fixedScreen)
            defer { win.close() }
            win.orderFront(nil)

            expectEqual(win.appearance?.name, .aqua)
            let root = try require(win.contentView as? NSHostingView<PreferencesRootView>, "Entire settings window must be SwiftUI hosted")
            expectEqual(root.bounds.width, 680)

            waitForLayout(win, keys: ["header", "tabs", "page", "footer", "quit", "shortcutRecorder"])
            try assertShell(win)
            let recorder = try require(win.settingsModel.layoutFrames["shortcutRecorder"])
            expect(recorder.width >= 126 && recorder.height >= 28, "Native shortcut recording bridge must remain usable")

            win.settingsModel.selectTab(.media)
            for kind in WatermarkKind.allCases {
                win.mediaSettingsModel.set(\.kind, kind)
                waitForLayout(win, keys: ["header", "tabs", "page", "footer", "quit", "watermarkCard", "watermarkPreview", "recordingCard"])
                try assertShell(win)
                let frames = win.settingsModel.layoutFrames
                let preview = try require(frames["watermarkPreview"])
                let card = try require(frames["watermarkCard"])
                let recording = try require(frames["recordingCard"])
                expect(preview.width >= 200 && preview.height >= 120, "Preview must remain usable for every watermark type")
                expect(card.insetBy(dx: -1, dy: -1).contains(preview), "Preview is fully contained within watermark card")
                expect(card.maxY <= recording.minY + 1, "Watermark and recording cards must not overlap")
                expect(card.minX >= 0 && card.maxX <= root.bounds.width + 1, "Watermark card must fit window width")
                expect(recording.minX >= 0 && recording.maxX <= root.bounds.width + 1, "Recording card must fit window width")
            }
        }

        r.register(.ui, "PreferencesWindow: rapid tab switching keeps window and native preview instances stable") {
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: fixedScreen)
            defer { win.close() }
            win.orderFront(nil)
            win.settingsModel.selectTab(.media)
            waitForLayout(win, keys: ["page", "watermarkPreview", "watermarkCard", "footer"])
            let root = try require(win.contentView)
            let preview = try require(findView(in: root, identifier: "prefs.wmPreviewView") as? WatermarkPreviewView,
                                      "Native preview must be mounted")
            let originalFrame = win.frame
            let originalBounds = root.bounds
            for _ in 0..<6 {
                win.settingsModel.selectTab(.general)
                root.layoutSubtreeIfNeeded()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
                expectEqual(win.frame, originalFrame, "Switching to General must not resize the native window")
                expectEqual(root.bounds, originalBounds)
                win.settingsModel.selectTab(.media)
                root.layoutSubtreeIfNeeded()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
                expectEqual(win.frame, originalFrame, "Switching to Media must not resize the native window")
                expect(findView(in: root, identifier: "prefs.wmPreviewView") === preview,
                       "Watermark preview must be retained rather than re-created on tab change")
            }
            try assertShell(win)
        }

        r.register(.ui, "PreferencesWindow: compact display scrolls content, keeps footer on screen") {
            let screen = NSRect(x: 0, y: 0, width: 520, height: 580)
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: screen)
            defer { win.close() }
            win.orderFront(nil)
            win.settingsModel.selectTab(.media)
            waitForLayout(win, keys: ["header", "tabs", "page", "footer", "quit", "watermarkCard", "watermarkPreview"])
            try assertShell(win)
            expect(screen.contains(win.frame), "Entire settings window must fit compact display")
            let preview = try require(win.settingsModel.layoutFrames["watermarkPreview"])
            let card = try require(win.settingsModel.layoutFrames["watermarkCard"])
            expect(preview.width >= 200 && card.maxX <= win.contentView!.bounds.width + 1)
        }

        r.register(.ui, "SwiftUI media model: independent format switches and native preference round trip") {
            let model = MediaSettingsModel()
            expectEqual(model.enabledFormatCount, 0)
            model.binding(\.enabledForGIF).wrappedValue = true
            model.binding(\.kind).wrappedValue = .emoji
            model.binding(\.emoji).wrappedValue = "🚀"
            model.numericBinding(\.emojiSize).wrappedValue = 66
            model.opacityBinding.wrappedValue = 42
            model.binding(\.defaultPosition).wrappedValue = .topLeft
            model.setRecordSystemAudio(true)
            model.setSolidMosaicMode(true)
            let stored = AppSettings.shared.watermarkConfig
            expect(stored.enabledForGIF && !stored.enabledForScreenshot && !stored.enabledForVideo)
            expectEqual(stored.kind, .emoji)
            expectEqual(stored.emoji, "🚀")
            expectEqual(stored.emojiSize, 66)
            expectClose(stored.opacity, 0.42, accuracy: 0.001)
            expectEqual(stored.defaultPosition, .topLeft)
            expect(AppSettings.shared.recordSystemAudio && AppSettings.shared.solidMosaicMode)

            // External menu-bar updates must appear without changing the other format choices.
            var external = stored
            external.enabledForScreenshot = true
            AppSettings.shared.watermarkConfig = external
            model.refresh()
            expectEqual(model.enabledFormatCount, 2)
            expectEqual(model.watermark.emoji, "🚀")
        }

        r.register(.ui, "Capture completion: menu and general settings synchronize both preferences") {
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: fixedScreen)
            defer { win.close() }
            win.orderFront(nil)
            let menu = MenuBarPanelModel()
            menu.refresh()
            expect(menu.doubleClickCompletesCapture && menu.returnCompletesCapture)
            expect(win.settingsModel.doubleClickCompletesCapture && win.settingsModel.returnCompletesCapture)
            menu.setDoubleClickCompletesCapture(false)
            expectEventually(timeout: 2, "General settings receives the menu update") {
                !win.settingsModel.doubleClickCompletesCapture && win.settingsModel.returnCompletesCapture
            }
            win.settingsModel.setReturnCompletesCapture(false)
            menu.refresh()
            expect(!menu.doubleClickCompletesCapture && !menu.returnCompletesCapture)
            menu.setDoubleClickCompletesCapture(true)
            expectEventually(timeout: 2, "Independent switches must not modify one another") {
                win.settingsModel.doubleClickCompletesCapture && !win.settingsModel.returnCompletesCapture
            }
        }

        r.register(.ui, "PreferencesWindow: resign and switch tab restore active shortcut registration") {
            _ = NSApplication.shared
            let win = PreferencesWindow(onStartCapture: {}, visibleFrame: fixedScreen)
            defer { win.close() }
            win.beginShortcutRecordingForTesting()
            expect(win.isShortcutRecording)
            expect(HotKeyManager.shared.isSuspendedForRecording)
            win.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: win))
            expect(!win.isShortcutRecording)
            expect(!HotKeyManager.shared.isSuspendedForRecording)

            win.beginShortcutRecordingForTesting()
            win.settingsModel.selectTab(.media)
            expect(!win.isShortcutRecording, "Changing settings page must leave shortcut recording")
            expect(!HotKeyManager.shared.isSuspendedForRecording, "Global key must not stay suspended")
        }
    }
}
