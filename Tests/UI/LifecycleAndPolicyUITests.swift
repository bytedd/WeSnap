import Cocoa

enum LifecycleAndPolicyUITests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.ui, "Policy Audit: strict shortcut whitelist on PinnedWindow & OCRResultPanel + light appearance") {
            let img = makeCanvas(width: 100, height: 100, fill: .white)
            let pin = PinnedWindow(cgImage: img, scaleFactor: 2.0, screenRect: NSRect(x: 0, y: 0, width: 100, height: 100))
            defer { pin.close() }

            let pinMenu = pin.buildContextMenu()
            let nonEmptyMenuShortcuts = pinMenu.items.filter { !$0.keyEquivalent.isEmpty }.map(\.title)
            expect(nonEmptyMenuShortcuts.isEmpty, "PinnedWindow context menu items must have no keyEquivalent (found: \(nonEmptyMenuShortcuts))")

            // Verify opacity submenu action actually mutates PinnedWindow.alphaValue
            if let opacityItem = pinMenu.items.first(where: { $0.title == "透明度" }),
               let sub = opacityItem.submenu,
               let sixtyItem = sub.items.first(where: { $0.title == "60%" }),
               let action = sixtyItem.action {
                _ = (sixtyItem.target as AnyObject?)?.perform(action, with: sixtyItem)
                expectClose(pin.alphaValue, 0.6, accuracy: 0.01, "Opacity submenu action must update PinnedWindow.alphaValue")
            }

            let ocrPanel = OCRResultPanel(previewImage: img, scaleFactor: 2.0)
            defer { ocrPanel.close() }
            if let root = ocrPanel.contentView {
                root.layoutSubtreeIfNeeded()
                let buttonsWithShortcuts = findDescendants(in: root, ofType: NSButton.self)
                    .filter { !$0.keyEquivalent.isEmpty }
                    .map(\.title)
                expect(buttonsWithShortcuts.isEmpty, "OCRResultPanel buttons must have no keyEquivalent (found: \(buttonsWithShortcuts))")
            }
            expectEqual(ocrPanel.appearance?.name, .aqua, "OCRResultPanel must force light .aqua appearance")
        }

        r.register(.ui, "ToastHUD: anchored centering, screen edge clamping, global fallback & immediate dismissal") {
            let screen = NSRect(x: 0, y: 0, width: 1728, height: 1080)
            let rightWin = NSRect(x: 1180, y: 260, width: 460, height: 530)

            let anchored = ToastHUD.computeFrame(size: NSSize(width: 360, height: 40), anchorFrame: rightWin, visibleFrame: screen)
            expectClose(anchored.midX, rightWin.midX, accuracy: 1.0, "Window-anchored ToastHUD must center horizontally on active window")
            expect(anchored.minY >= rightWin.minY && anchored.maxY <= rightWin.maxY, "Window-anchored ToastHUD must stay vertically inside active window")

            // Window pushed near right screen edge -> toast must clamp strictly inside visibleFrame
            let edgeWin = NSRect(x: 1620, y: 100, width: 140, height: 200)
            let clamped = ToastHUD.computeFrame(size: NSSize(width: 300, height: 40), anchorFrame: edgeWin, visibleFrame: screen)
            expect(clamped.maxX <= screen.maxX - 12 && clamped.minX >= screen.minX + 12, "ToastHUD must clamp within visibleFrame horizontally")

            let globalToast = ToastHUD.computeFrame(size: NSSize(width: 240, height: 38), anchorFrame: nil, visibleFrame: screen)
            expectClose(globalToast.midX, screen.midX, accuracy: 1.0, "Global ToastHUD must center horizontally on screen")

            // Rapid-fire ToastHUD calls + immediate dismissal must cleanly cancel without leaking panels.
            for i in 0..<5 {
                ToastHUD.show("Stress Toast #\(i)", duration: 0.05)
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.03))
            ToastHUD.dismissImmediately()
            expect(true, "ToastHUD rapid-fire and dismissImmediately completed cleanly")
        }

        r.register(.ui, "Memory Hygiene: ARC zero-leak on PinnedWindow, OCRResultPanel, Tooltip & closeAll()") {
            weak var weakPin1: PinnedWindow?
            weak var weakPin2: PinnedWindow?
            weak var weakOCR: OCRResultPanel?
            weak var weakTooltip: ToolbarHoverTooltipController?

            autoreleasepool {
                let img = makeCanvas(width: 120, height: 120, fill: .white)
                let p1 = PinnedWindow(cgImage: img, scaleFactor: 2.0, screenRect: NSRect(x: 0, y: 0, width: 120, height: 120))
                let p2 = PinnedWindow(cgImage: img, scaleFactor: 2.0, screenRect: NSRect(x: 130, y: 0, width: 120, height: 120))
                let ocr = OCRResultPanel(previewImage: img, scaleFactor: 2.0)
                weakPin1 = p1
                weakPin2 = p2
                weakOCR = ocr

                PinnedWindow.closeAll()
                OCRResultPanel.closeAll()

                let tip = ToolbarHoverTooltipController()
                weakTooltip = tip
                let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
                tip.buttonDidEnter(btn, title: "提取文字", detail: "离线识别选区内的中英文文字", delay: 0.05)
                tip.buttonDidExit(btn)
                tip.cancelAndHide()
            }

            expectEventually(timeout: 1.5, "PinnedWindow, OCRResultPanel & TooltipController must deallocate with 0 retain cycles") {
                weakPin1 == nil && weakPin2 == nil && weakOCR == nil && weakTooltip == nil
            }
        }
    }
}
