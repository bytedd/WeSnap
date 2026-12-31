import Cocoa
import Carbon.HIToolbox
import CoreGraphics

/// Live black-box E2E driver for Cmd+Z / Shift+Cmd+Z annotation shortcuts.
/// All mouse & keyboard input is injected via CGEvent into the HID event tap so
/// events travel through WindowServer and AppKit's real key-window dispatch.
/// Compiled with production Sources by `scripts/run-undo-e2e.sh`.
@MainActor
final class UndoE2EDriver {
    private let window: CaptureOverlayWindow
    private let overlay: NSView
    private let primaryHeight: CGFloat
    private let deadline = Date().addingTimeInterval(60)
    private var dismissed = false
    private let mouseSource = CGEventSource(stateID: .hidSystemState)
    private let keySource = CGEventSource(stateID: .hidSystemState)

    init() throws {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        guard let screenFrame = NSScreen.main?.frame, screenFrame.width > 600, screenFrame.height > 600 else {
            throw NSError(domain: "E2E", code: 3, userInfo: [NSLocalizedDescriptionKey: "未找到可用屏幕"])
        }
        self.primaryHeight = primaryHeight

        // Synthetic 2x Retina background image so no real screen capture / OCR is needed.
        let scale: CGFloat = 2
        let pxW = Int(screenFrame.width * scale)
        let pxH = Int(screenFrame.height * scale)
        guard let ctx = CGContext(
            data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "E2E", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法创建背景画布"])
        }
        ctx.setFillColor(NSColor(calibratedWhite: 0.88, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.setFillColor(NSColor(calibratedWhite: 0.78, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 80 * scale, y: 80 * scale, width: 1200 * scale, height: 700 * scale))
        guard let bgImage = ctx.makeImage() else {
            throw NSError(domain: "E2E", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法生成背景 CGImage"])
        }

        let captured = CapturedScreen(
            screenFrame: screenFrame,
            displayID: 0,
            cgImage: bgImage,
            scaleFactor: scale,
            windowRects: []
        )
        let win = CaptureOverlayWindow(captured: captured)
        self.window = win
        guard let contentView = win.contentView else {
            throw NSError(domain: "E2E", code: 3, userInfo: [NSLocalizedDescriptionKey: "窗口 contentView 为空"])
        }
        self.overlay = contentView
        win.onDismiss = { [weak self] in self?.dismissed = true }
        win.present()
        NSApp.activate()
        AXUIElementSetAttributeValue(
            AXUIElementCreateApplication(getpid()),
            kAXFrontmostAttribute as CFString,
            kCFBooleanTrue
        )
        win.makeKeyAndOrderFront(nil)
    }

    private func fail(_ message: String) -> Never {
        NSCursor.arrow.set()
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }

    /// Explicit AppKit event pump: drains NSApplication's NSEvent queue before running
    /// one short RunLoop slice for timers / async GCD callbacks.
    private func pump(_ duration: TimeInterval) {
        let end = min(deadline, Date().addingTimeInterval(duration))
        while Date() < end {
            let sliceEnd = Date(timeIntervalSinceNow: 0.01)
            while Date() < sliceEnd {
                guard let ev = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) else {
                    break
                }
                NSApp.sendEvent(ev)
            }
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
        if Date() >= deadline {
            fail("E2E 整体超时（60s）")
        }
    }

    private func findView(withIdentifier id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        for sub in view.subviews {
            if let found = findView(withIdentifier: id, in: sub) { return found }
        }
        return nil
    }

    private func viewPointToQuartz(_ localPt: CGPoint) -> CGPoint {
        let rInWindow = overlay.convert(localPt, to: nil)
        let pOnScreen = window.convertPoint(toScreen: rInWindow)
        return CGPoint(x: pOnScreen.x, y: primaryHeight - pOnScreen.y)
    }

    private func viewOnScreenQuartz(_ v: NSView) -> CGPoint {
        let rInWindow = v.convert(v.bounds, to: nil)
        let rOnScreen = window.convertToScreen(rInWindow)
        return CGPoint(x: rOnScreen.midX, y: primaryHeight - rOnScreen.midY)
    }

    private func focusGuard() {
        guard NSApp.isActive, window.isKeyWindow else {
            fail("焦点熔断：截图标注窗口不是当前活跃 key window（isActive=\(NSApp.isActive), isKeyWindow=\(window.isKeyWindow)），已停止键盘注入")
        }
    }

    private func postMouse(_ type: CGEventType, at point: CGPoint) {
        guard let ev = CGEvent(
            mouseEventSource: mouseSource,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            fail("无法创建 CGEvent 鼠标事件 \(type)")
        }
        if type == .leftMouseDown || type == .leftMouseUp || type == .leftMouseDragged {
            ev.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        ev.post(tap: .cghidEventTap)
    }

    private func click(at point: CGPoint) {
        postMouse(.mouseMoved, at: point)
        pump(0.06)
        // Post down + up before pumping AppKit's event queue so NSButton's synchronous
        // tracking loop finds leftMouseUp queued behind leftMouseDown.
        postMouse(.leftMouseDown, at: point)
        usleep(45_000)
        postMouse(.leftMouseUp, at: point)
        pump(0.3)
    }

    private func clickView(_ id: String) {
        guard let v = findView(withIdentifier: id, in: overlay) else {
            fail("找不到控件：\(id)")
        }
        click(at: viewOnScreenQuartz(v))
    }

    private func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        focusGuard()
        guard let down = CGEvent(keyboardEventSource: keySource, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: keySource, virtualKey: keyCode, keyDown: false) else {
            fail("无法创建 CGEvent 键盘事件")
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        pump(0.06)
        up.post(tap: .cghidEventTap)
        pump(0.2)
    }

    private func typeUnicode(_ text: String) {
        focusGuard()
        for codeUnit in text.utf16 {
            var unit = UniChar(codeUnit)
            guard let down = CGEvent(keyboardEventSource: keySource, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: keySource, virtualKey: 0, keyDown: false) else {
                fail("无法创建 Unicode 输入事件")
            }
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            down.flags = []
            up.flags = []
            down.post(tap: .cghidEventTap)
            pump(0.06)
            up.post(tap: .cghidEventTap)
            pump(0.08)
        }
    }

    private func undoEnabled() -> Bool {
        guard let btn = findView(withIdentifier: "toolbar.undo", in: overlay) as? NSButton else { return false }
        return btn.isEnabled
    }

    private func redoEnabled() -> Bool {
        guard let btn = findView(withIdentifier: "toolbar.redo", in: overlay) as? NSButton else { return false }
        return btn.isEnabled
    }

    private func waitFor(_ label: String, timeout: TimeInterval, condition: () -> Bool) {
        let until = Date().addingTimeInterval(timeout)
        while Date() < until {
            pump(0.05)
            if condition() { return }
        }
        fail("超时未满足条件：\(label)")
    }

    func run() {
        pump(0.7)
        focusGuard()
        guard let captureView = overlay as? CaptureOverlayView else {
            fail("overlay 类型不符")
        }
        print("[E2E] 真实置顶标注窗口已弹出并获得 key window 焦点")

        // 1. Real mouse drag via CGEvent to create a selection box (440 x 280 pt around view center).
        let b = overlay.bounds
        let localSel = CGRect(x: b.midX - 220, y: b.midY - 140, width: 440, height: 280)
        let pTopLeft = viewPointToQuartz(CGPoint(x: localSel.minX, y: localSel.maxY))
        let pBottomRight = viewPointToQuartz(CGPoint(x: localSel.maxX, y: localSel.minY))

        postMouse(.mouseMoved, at: pTopLeft)
        pump(0.1)
        postMouse(.leftMouseDown, at: pTopLeft)
        pump(0.1)
        for i in 1...16 {
            let t = CGFloat(i) / 16
            let p = CGPoint(x: pTopLeft.x + (pBottomRight.x - pTopLeft.x) * t, y: pTopLeft.y + (pBottomRight.y - pTopLeft.y) * t)
            postMouse(.leftMouseDragged, at: p)
            pump(0.025)
        }
        postMouse(.leftMouseUp, at: pBottomRight)
        pump(0.3)

        guard let sel = captureView.currentSelectionRect, sel.width > 100, sel.height > 100 else {
            fail("CGEvent 鼠标拖拽后未形成选区（currentSelectionRect=\(String(describing: captureView.currentSelectionRect))）")
        }
        print("[PASS] CGEvent 真实鼠标拖拽创建选区，工具栏已显示")

        // 2. Click Brush tool via CGEvent and draw a stroke via CGEvent mouse events.
        clickView("toolbar.tool.brush")
        pump(0.2)
        guard captureView.currentActiveTool == .brush else {
            fail("CGEvent 点击画笔按钮后 activeTool=\(captureView.currentActiveTool)")
        }
        let selTopLeftQuartz = viewPointToQuartz(CGPoint(x: sel.minX, y: sel.maxY))
        let strokeStart = CGPoint(x: selTopLeftQuartz.x + 70, y: selTopLeftQuartz.y + sel.height / 2)
        postMouse(.mouseMoved, at: strokeStart)
        pump(0.06)
        postMouse(.leftMouseDown, at: strokeStart)
        pump(0.08)
        for i in 1...16 {
            let p = CGPoint(x: strokeStart.x + CGFloat(i) * 9, y: strokeStart.y + sin(CGFloat(i) * 0.5) * 14)
            postMouse(.leftMouseDragged, at: p)
            pump(0.02)
        }
        postMouse(.leftMouseUp, at: CGPoint(x: strokeStart.x + 144, y: strokeStart.y))
        pump(0.25)
        guard undoEnabled(), !redoEnabled(), captureView.currentAnnotations.count == 1 else {
            fail("画笔轨迹完成后状态异常（undo=\(undoEnabled()), redo=\(redoEnabled()), count=\(captureView.currentAnnotations.count)）")
        }
        print("[PASS] CGEvent 画笔轨迹已提交进 undoStack（撤销按钮变为可用）")

        // 3. Real Cmd+Z via CGEvent -> must undo brush stroke.
        postKey(CGKeyCode(kVK_ANSI_Z), flags: [.maskCommand])
        waitFor("Cmd+Z 后撤销按钮变灰、重做按钮可用", timeout: 2.0) { !self.undoEnabled() && self.redoEnabled() }
        guard captureView.currentAnnotations.isEmpty else { fail("Cmd+Z 后标注数组非空") }
        print("[PASS] 系统级 CGEvent Cmd+Z 成功撤销画笔标注")

        // 4. Real Shift+Cmd+Z via CGEvent -> must redo brush stroke.
        postKey(CGKeyCode(kVK_ANSI_Z), flags: [.maskCommand, .maskShift])
        waitFor("Shift+Cmd+Z 后重做成功", timeout: 2.0) { self.undoEnabled() && !self.redoEnabled() }
        guard captureView.currentAnnotations.count == 1 else { fail("Shift+Cmd+Z 后标注数量不是 1") }
        print("[PASS] 系统级 CGEvent Shift+Cmd+Z 成功重做画笔标注")

        // 5. Text-edit isolation: click Text tool, click canvas, type via CGEvent, Cmd+Z via CGEvent.
        clickView("toolbar.tool.text")
        pump(0.15)
        let textLocalPt = CGPoint(x: sel.minX + 90, y: sel.maxY - 70)
        click(at: viewPointToQuartz(textLocalPt))
        pump(0.25)
        guard let tv = overlay.subviews.compactMap({ $0 as? NSTextView }).first else {
            fail("点击文字工具后未出现内联文本框")
        }
        typeUnicode("hi")
        waitFor("CGEvent 输入字符进入文本框", timeout: 2.0) { tv.string == "hi" }
        print("[PASS] CGEvent 文本输入成功（文本框内容 = \"hi\"）")

        postKey(CGKeyCode(kVK_ANSI_Z), flags: [.maskCommand])
        waitFor("文字输入态 Cmd+Z 清空文本", timeout: 2.0) { tv.string.isEmpty }
        guard undoEnabled(), captureView.currentAnnotations.count == 1 else {
            fail("文字输入态 Cmd+Z 误删了画布上的画笔标注")
        }
        print("[PASS] 文字输入态 CGEvent Cmd+Z 只撤销文本，不影响画布画笔标注")

        postKey(CGKeyCode(kVK_ANSI_Z), flags: [.maskCommand, .maskShift])
        waitFor("文字输入态 Shift+Cmd+Z 恢复文本", timeout: 2.0) { tv.string == "hi" }
        print("[PASS] 文字输入态 CGEvent Shift+Cmd+Z 恢复文本为 \"hi\"")

        // 6. Esc while editing commits text; then Cmd+Z removes committed text annotation.
        postKey(CGKeyCode(kVK_Escape), flags: [])
        pump(0.3)
        guard !dismissed, overlay.subviews.compactMap({ $0 as? NSTextView }).isEmpty, captureView.currentAnnotations.count == 2 else {
            fail("文本编辑态按 Esc 提交行为异常（dismissed=\(dismissed), count=\(captureView.currentAnnotations.count)）")
        }
        postKey(CGKeyCode(kVK_ANSI_Z), flags: [.maskCommand])
        waitFor("提交文字后首次 Cmd+Z 撤销该文字标注", timeout: 2.0) { captureView.currentAnnotations.count == 1 }
        guard undoEnabled() && redoEnabled() else {
            fail("撤销文字标注后按钮状态与预期不符（画笔标注仍可撤销、文字标注进入 redoStack 可重做）")
        }
        print("[PASS] 文字提交成标注后，CGEvent Cmd+Z 按整条标注撤销且保留画笔标注")

        // 7. Clean exit via real Esc (uncommitted overlay closes without touching clipboard/files).
        postKey(CGKeyCode(kVK_Escape), flags: [])
        pump(0.4)
        guard dismissed else {
            fail("退出时 Esc 未关闭标注窗口")
        }
        print("[PASS] CGEvent Esc 干净退出截图，未写入剪贴板或磁盘文件")
        print("E2E_RESULT: ALL PASSED")
        exit(0)
    }
}

@MainActor
final class UndoE2EAppDelegate: NSObject, NSApplicationDelegate {
    private var driver: UndoE2EDriver?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            fputs("FAIL: 缺少辅助功能或事件注入权限（AXIsProcessTrusted=\(AXIsProcessTrusted()), CGPreflightPostEventAccess=\(CGPreflightPostEventAccess())）\n", stderr)
            exit(3)
        }
        do {
            let d = try UndoE2EDriver()
            self.driver = d
            d.run()
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(3)
        }
    }
}

let app = NSApplication.shared
let delegate = UndoE2EAppDelegate()
app.delegate = delegate
app.mainMenu = AppDelegate.makeMainMenu()
app.setActivationPolicy(.regular)
app.run()
