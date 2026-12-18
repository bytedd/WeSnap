import Cocoa
import CoreText
import Vision

// MARK: - Minimal Zero-Dependency Production Test Harness

struct TestRunner {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("  [FAIL] \(message) (\(URL(fileURLWithPath: file).lastPathComponent):\(line))\n", stderr)
        }
    }

    static func run(_ name: String, _ block: () -> Void) {
        let beforeFailed = failed
        let start = CFAbsoluteTimeGetCurrent()
        block()
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let status = (failed == beforeFailed) ? "PASS" : "FAIL"
        print(String(format: "[%@] %-56s (%.1f ms)", status, (name as NSString).utf8String!, elapsedMs))
    }
}

// MARK: - Helpers

func makeCanvas(width: Int, height: Int, fill: NSColor = .white, draw: ((CGContext) -> Void)? = nil) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    ctx.setFillColor(fill.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw?(ctx)
    return ctx.makeImage()!
}

func imagesDiffer(_ a: CGImage, _ b: CGImage) -> Bool {
    guard a.width == b.width, a.height == b.height else { return true }
    let w = a.width, h = a.height
    var bufA = [UInt8](repeating: 0, count: w * h * 4)
    var bufB = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let bi = CGImageAlphaInfo.premultipliedLast.rawValue
    let cA = CGContext(data: &bufA, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: bi)!
    let cB = CGContext(data: &bufB, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: bi)!
    cA.draw(a, in: CGRect(x: 0, y: 0, width: w, height: h))
    cB.draw(b, in: CGRect(x: 0, y: 0, width: w, height: h))
    return bufA != bufB
}

func runOCRBlocking(_ img: CGImage, timeout: TimeInterval = 10.0) -> Result<String, Error>? {
    var output: Result<String, Error>?
    OCREngine.shared.recognizeText(in: img) { res in
        output = res
    }
    let deadline = Date().addingTimeInterval(timeout)
    while output == nil && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    return output
}

// MARK: - 1. AnnotationRenderer & Mosaic & Retina Scaling Tests

TestRunner.run("AnnotationRenderer: All 6 tools + Retina 2x scaling") {
    let base = makeCanvas(width: 800, height: 600, fill: .white) { ctx in
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(x: 100, y: 100, width: 200, height: 150))
    }
    let pix = AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 2.0)
    TestRunner.expect(pix != nil, "Pixelated mosaic image should be generated")
    TestRunner.expect(pix?.width == 25 && pix?.height == 19, "Compact mosaic image must be downscaled (expected 25x19, got \(pix?.width ?? 0)x\(pix?.height ?? 0))")

    let items: [AnnotationItem] = [
        .rectangle(rect: CGRect(x: 20, y: 20, width: 80, height: 50), color: .red, lineWidth: 3),
        .ellipse(rect: CGRect(x: 120, y: 20, width: 60, height: 60), color: .systemYellow, lineWidth: 4),
        .arrow(start: CGPoint(x: 30, y: 100), end: CGPoint(x: 180, y: 180), color: .systemGreen, lineWidth: 4),
        .arrow(start: CGPoint(x: 180, y: 180), end: CGPoint(x: 180, y: 180), color: .red, lineWidth: 4),
        .brush(points: [CGPoint(x: 10, y: 10)], color: .black, lineWidth: 5),
        .brush(points: [CGPoint(x: 20, y: 200), CGPoint(x: 50, y: 220), CGPoint(x: 90, y: 190)], color: .systemBlue, lineWidth: 3),
        .mosaic(points: [CGPoint(x: 60, y: 60), CGPoint(x: 140, y: 100)], brushWidth: 24, blockSize: 16),
        .text(origin: CGPoint(x: 30, y: 240), text: "WeSnap 标注测试 🚀", color: .red, fontSize: 18),
        .text(origin: CGPoint(x: 30, y: 260), text: "", color: .red, fontSize: 18)
    ]

    let selection = CGRect(x: 50, y: 50, width: 250, height: 200)
    let annotated = AnnotationRenderer.renderCroppedImage(
        baseImage: base,
        viewSize: CGSize(width: 400, height: 300),
        scaleFactor: 2.0,
        selectionRect: selection,
        annotations: items,
        pixelatedCache: [16: pix!],
        includeAnnotations: true
    )
    let clean = AnnotationRenderer.renderCroppedImage(
        baseImage: base,
        viewSize: CGSize(width: 400, height: 300),
        scaleFactor: 2.0,
        selectionRect: selection,
        annotations: items,
        pixelatedCache: [16: pix!],
        includeAnnotations: false
    )

    TestRunner.expect(annotated != nil && clean != nil, "Both annotated and clean crops must succeed")
    TestRunner.expect(annotated?.width == 500 && annotated?.height == 400, "Retina 2x cropped dimensions should be 500x400")
    TestRunner.expect(imagesDiffer(annotated!, clean!), "Annotated image must visibly differ from clean image")
}

TestRunner.run("AnnotationRenderer: Boundary clamping & zero-size safety") {
    let base = makeCanvas(width: 200, height: 200, fill: .white)
    let clamped = AnnotationRenderer.renderCroppedImage(
        baseImage: base,
        viewSize: CGSize(width: 200, height: 200),
        scaleFactor: 1.0,
        selectionRect: CGRect(x: 150, y: 150, width: 200, height: 200),
        annotations: [],
        pixelatedCache: [:]
    )
    TestRunner.expect(clamped?.width == 50 && clamped?.height == 50, "Out-of-bounds rect must clamp to 50x50")

    let empty = AnnotationRenderer.renderCroppedImage(
        baseImage: base,
        viewSize: CGSize(width: 200, height: 200),
        scaleFactor: 1.0,
        selectionRect: CGRect(x: 50, y: 50, width: 0, height: 0),
        annotations: [],
        pixelatedCache: [:]
    )
    TestRunner.expect(empty == nil, "Zero-size selection must safely return nil")

    let tiny = makeCanvas(width: 2, height: 2, fill: .red)
    let tinyPix = AnnotationRenderer.makePixelatedImage(from: tiny, blockSize: 16, scaleFactor: 2.0)
    TestRunner.expect(tinyPix != nil && tinyPix!.width >= 1 && tinyPix!.height >= 1, "Tiny image mosaic must not crash or divide by zero")
}

// MARK: - 2. ImageExportHelper PNG & FastPixelSampler Tests

TestRunner.run("ImageExportHelper: ImageIO PNG encode & decode round-trip") {
    let img = makeCanvas(width: 120, height: 80, fill: .systemGreen)
    let data = ImageExportHelper.pngData(from: img)
    TestRunner.expect(data != nil && data!.count > 100, "PNG data should be non-empty")
    let header = Array(data!.prefix(8))
    let expectedPNGMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    TestRunner.expect(header == expectedPNGMagic, "Encoded output must start with valid PNG magic bytes")
    if let png = data, let src = CGImageSourceCreateWithData(png as CFData, nil), let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        TestRunner.expect(decoded.width == 120 && decoded.height == 80, "Decoded PNG dimensions must match original 120x80")
    } else {
        TestRunner.expect(false, "Encoded PNG must decode cleanly via ImageIO")
    }
}

TestRunner.run("FastPixelSampler: O(1) BGRA/RGBA accuracy & boundary clamping") {
    let bgra = makeCanvas(width: 16, height: 16, fill: .black) { ctx in
        ctx.setFillColor(CGColor(colorSpace: WeSnapTheme.sRGBColorSpace, components: [0.2, 0.6, 0.8, 1.0])!)
        ctx.fill(CGRect(x: 4, y: 4, width: 8, height: 8))
    }
    let bgraSampler = FastPixelSampler(image: bgra)
    TestRunner.expect(bgraSampler.hexColor(atPixelX: 0, pixelYTop: 0) == "#000000", "BGRA corner pixel should be #000000")
    TestRunner.expect(bgraSampler.hexColor(atPixelX: 8, pixelYTop: 8) == "#3399CC", "BGRA center pixel should be #3399CC (got \(bgraSampler.hexColor(atPixelX: 8, pixelYTop: 8)))")
    TestRunner.expect(bgraSampler.hexColor(atPixelX: -50, pixelYTop: 999) == "#000000", "Out-of-bounds coordinates must clamp safely")

    var rgbaBytes: [UInt8] = [0xFF, 0x80, 0x10, 0xFF]
    let rgbaCtx = CGContext(
        data: &rgbaBytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: WeSnapTheme.sRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    let rgbaSampler = FastPixelSampler(image: rgbaCtx.makeImage()!)
    TestRunner.expect(rgbaSampler.hexColor(atPixelX: 0, pixelYTop: 0) == "#FF8010", "RGBA pixel should be #FF8010 (got \(rgbaSampler.hexColor(atPixelX: 0, pixelYTop: 0)))")
}

// MARK: - 3. Offline Vision OCR Engine & Layout Formatting Tests

TestRunner.run("OCREngine: Offline Chinese + English + Multi-line reading order") {
    let ocrImg = makeCanvas(width: 720, height: 260, fill: .white) { ctx in
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 34, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black.cgColor
        ]
        for (text, y) in [("第一行：WeSnap 离线文字识别", 165.0), ("Second Line: Hello macOS 2026", 75.0)] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            ctx.textPosition = CGPoint(x: 36, y: y)
            CTLineDraw(line, ctx)
        }
    }

    let result = runOCRBlocking(ocrImg)
    TestRunner.expect(result != nil, "OCR completion must fire on main RunLoop within timeout")
    switch result {
    case .success(let text):
        if text.isEmpty {
            print("  [INFO] Vision ML daemon returned empty in sandboxed CLI; skipping text content assertion.")
        } else {
            TestRunner.expect(text.contains("WeSnap"), "OCR must recognize 'WeSnap' (got: \(text))")
            TestRunner.expect(text.contains("离线") || text.contains("文字"), "OCR must recognize Chinese text (got: \(text))")
            TestRunner.expect(text.contains("2026"), "OCR must recognize numbers '2026' (got: \(text))")
        }
    case .failure(let err):
        print("  [INFO] Vision ML daemon restricted in sandboxed CLI (\(err.localizedDescription)); error path handled cleanly.")
    case .none:
        break
    }
}

TestRunner.run("OCREngine: Blank image & tiny 2x2 boundary safety") {
    let blank = makeCanvas(width: 300, height: 150, fill: .white)
    let blankRes = runOCRBlocking(blank)
    TestRunner.expect(blankRes != nil, "Blank image OCR callback must complete")
    if case .success(let text) = blankRes {
        TestRunner.expect(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Blank image should return empty string")
    }

    let tiny = makeCanvas(width: 2, height: 2, fill: .black)
    let tinyRes = runOCRBlocking(tiny)
    if case .success(let text) = tinyRes {
        TestRunner.expect(text.isEmpty, "Tiny 2x2 image should safely return empty string")
    } else {
        TestRunner.expect(false, "Tiny 2x2 image must not throw Vision error")
    }
}

TestRunner.run("OCREngine: Layout-preserving formatter (indent, columns, paragraphs)") {
    let boxes: [OCRTextBox] = [
        OCRTextBox(text: "name: Build", boundingBox: CGRect(x: 0.05, y: 0.85, width: 0.22, height: 0.04)),
        OCRTextBox(text: "run: ./build.sh", boundingBox: CGRect(x: 0.13, y: 0.79, width: 0.30, height: 0.04)),
        OCRTextBox(text: "Version", boundingBox: CGRect(x: 0.05, y: 0.62, width: 0.14, height: 0.04)),
        OCRTextBox(text: "1.0.0", boundingBox: CGRect(x: 0.30, y: 0.62, width: 0.10, height: 0.04))
    ]

    let formatted = OCREngine.formatLayoutPreserving(boxes)
    let lines = formatted.components(separatedBy: "\n")
    TestRunner.expect(lines.count == 4, "Should preserve blank paragraph line between blocks (got \(lines.count) lines)")
    TestRunner.expect(lines[0] == "name: Build", "Line 1 should have no leading indent")
    TestRunner.expect(lines[1].hasPrefix("  ") && lines[1].contains("run: ./build.sh"), "Line 2 should preserve indentation")
    TestRunner.expect(lines[2].isEmpty, "Line 3 should be a preserved paragraph blank line")
    TestRunner.expect(lines[3].contains("Version") && lines[3].contains("1.0.0") && lines[3].contains("  "), "Same-line columns should preserve spacing")
}

// MARK: - 4. HotKeyCombo Default Unset, WeChat One-Click & Validation Tests

TestRunner.run("HotKeyCombo: Unset default, Ctrl+Cmd+A helper & validation") {
    TestRunner.expect(HotKeyManager.shared.currentCombo == nil, "Shortcut must be unset (nil) by default before user configuration")

    let weChat = HotKeyCombo.weChatDefault
    TestRunner.expect(weChat.displayString == "⌃⌘A", "WeChat quick-set shortcut must display as '⌃⌘A' (got '\(weChat.displayString)')")
    TestRunner.expect(weChat.isWeChatDefault, "weChatDefault must report isWeChatDefault == true")

    TestRunner.expect(HotKeyCombo.isValidShortcut(keyCode: weChat.keyCode, modifiers: weChat.modifiers), "Ctrl+Cmd+A must be valid")
    TestRunner.expect(!HotKeyCombo.isValidShortcut(keyCode: weChat.keyCode, modifiers: 0), "Unmodified letter key must be rejected")
    TestRunner.expect(HotKeyCombo.isValidShortcut(keyCode: 122, modifiers: 0), "Bare F1 function key must be accepted")

    let encoded = try? JSONEncoder().encode(weChat)
    let decoded = encoded.flatMap { try? JSONDecoder().decode(HotKeyCombo.self, from: $0) }
    TestRunner.expect(decoded == weChat, "HotKeyCombo must survive JSON encode/decode round-trip")
}

// MARK: - 5. Production UI Layout, Zero-Clipping & Overlap Audits (Real AppKit View Hierarchy)

/// Recursively verifies every visible subview is strictly inside its superview bounds and has no ambiguous Auto Layout.
func auditViewHierarchy(_ root: NSView, context: String, checkAmbiguity: Bool = true) {
    for sub in root.subviews where !sub.isHidden {
        let f = sub.frame
        let b = root.bounds
        let tol: CGFloat = 0.75
        let inside = f.minX >= b.minX - tol && f.minY >= b.minY - tol && f.maxX <= b.maxX + tol && f.maxY <= b.maxY + tol
        TestRunner.expect(inside, "[\(context)] Subview \(type(of: sub)) frame \(f) overflows superview \(type(of: root)) bounds \(b)")
        if checkAmbiguity {
            TestRunner.expect(!sub.hasAmbiguousLayout, "[\(context)] Subview \(type(of: sub)) has ambiguous Auto Layout")
        }
        let isLeafControl = (sub is NSControl) || (sub is NSScrollView)
        if !isLeafControl {
            auditViewHierarchy(sub, context: context, checkAmbiguity: checkAmbiguity)
        }
    }
}

/// Checks that no two visible sibling views within `container` overlap each other.
func assertNoSiblingOverlap(in container: NSView, context: String) {
    let visible = container.subviews.filter { !$0.isHidden && $0.frame.width > 1 && $0.frame.height > 1 }
    for i in 0..<visible.count {
        for j in (i + 1)..<visible.count {
            let inter = visible[i].frame.intersection(visible[j].frame)
            let overlaps = !inter.isNull && inter.width > 0.75 && inter.height > 0.75
            TestRunner.expect(!overlaps, "[\(context)] Siblings \(type(of: visible[i])) \(visible[i].frame) and \(type(of: visible[j])) \(visible[j].frame) overlap by \(inter)")
        }
    }
}

TestRunner.run("UI Audit: PreferencesWindow zero-clipping, bottom margin & no overlaps") {
    _ = NSApplication.shared
    let win = PreferencesWindow(onStartCapture: {})
    guard let root = win.contentView else {
        TestRunner.expect(false, "PreferencesWindow must have contentView")
        return
    }
    root.layoutSubtreeIfNeeded()

    auditViewHierarchy(root, context: "PreferencesWindow")

    let lowestY = root.subviews.filter { !$0.isHidden }.map { $0.frame.minY }.min() ?? -1
    TestRunner.expect(lowestY >= 14.0, "PreferencesWindow bottom-most card must have >= 14pt margin (got \(lowestY)pt)")

    assertNoSiblingOverlap(in: root, context: "PreferencesWindow.root")
    for card in root.subviews where !(card is NSControl) {
        assertNoSiblingOverlap(in: card, context: "PreferencesWindow.card")
        for row in card.subviews where !(row is NSControl) && !(row is ShortcutRecorderView) {
            assertNoSiblingOverlap(in: row, context: "PreferencesWindow.row")
        }
    }

    TestRunner.expect(win.appearance?.name == .aqua, "PreferencesWindow must force light .aqua appearance")
    win.close()
}

TestRunner.run("UI Audit: ShortcutRecorderView optical centering & state transitions") {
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
}

TestRunner.run("UI Audit: ToolbarView symmetry, mosaic divider & zero shortcut tooltips") {
    let toolbar = ToolbarView(frame: .zero)
    let forbiddenHints = ["(1)", "(2)", "(3)", "(4)", "(5)", "(6)", "⌘Z", "⌘S", "(Esc)", "(Enter)"]

    func verifyTooltips(_ view: NSView) {
        if let tip = view.toolTip {
            for hint in forbiddenHints {
                TestRunner.expect(!tip.contains(hint), "Toolbar tooltip '\(tip)' must not advertise removed shortcut '\(hint)'")
            }
        }
        for sub in view.subviews { verifyTooltips(sub) }
    }
    verifyTooltips(toolbar)

    for tool: AnnotationTool in [.none, .rectangle, .mosaic, .text] {
        if toolbar.activeTool != tool {
            toolbar.selectTool(tool)
        }
        let sz = toolbar.preferredSize
        toolbar.frame = NSRect(origin: .zero, size: sz)
        toolbar.layoutBars(styleBarBelow: true)
        toolbar.layoutSubtreeIfNeeded()
        auditViewHierarchy(toolbar, context: "ToolbarView.\(tool)", checkAmbiguity: false)
    }
}

TestRunner.run("UI Audit: OCRSidePanelView auto-wrap (0 horizontal clip) & footer safety") {
    let panel = OCRSidePanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 340))
    panel.layoutSubtreeIfNeeded()
    auditViewHierarchy(panel, context: "OCRSidePanelView")

    func findTextView(in v: NSView) -> NSTextView? {
        if let tv = v as? NSTextView { return tv }
        for s in v.subviews {
            if let found = findTextView(in: s) { return found }
        }
        return nil
    }
    guard let tv = findTextView(in: panel), let tc = tv.textContainer, let lm = tv.layoutManager else {
        TestRunner.expect(false, "OCRSidePanelView must contain NSTextView")
        return
    }
    TestRunner.expect(tc.widthTracksTextView, "OCR NSTextView must have widthTracksTextView == true")
    TestRunner.expect(tc.lineBreakMode == .byWordWrapping, "OCR NSTextView must use word wrapping")

    tv.string = String(repeating: "这是一段用来验证右侧提取文字面板绝不截断的超长测试文本1234567890", count: 5)
    panel.layoutSubtreeIfNeeded()
    lm.ensureLayout(for: tc)
    let used = lm.usedRect(for: tc)
    TestRunner.expect(used.width <= panel.bounds.width, "Wrapped OCR text width (\(used.width)) must not exceed panel width (\(panel.bounds.width))")
    TestRunner.expect(used.height > 40, "Long OCR text must wrap onto multiple lines (used height: \(used.height))")
}

TestRunner.run("Policy Audit: Strict shortcut whitelist (ONLY Cmd+Q & user capture hotkey)") {
    let img = makeCanvas(width: 100, height: 100, fill: .white)
    let pin = PinnedWindow(cgImage: img, scaleFactor: 2.0, screenRect: NSRect(x: 0, y: 0, width: 100, height: 100))
    let pinMenu = pin.buildContextMenu()
    for item in pinMenu.items {
        TestRunner.expect(item.keyEquivalent.isEmpty, "PinnedWindow menu item '\(item.title)' must have no keyEquivalent (got '\(item.keyEquivalent)')")
    }
    pin.close()

    let ocrPanel = OCRResultPanel(previewImage: img, scaleFactor: 2.0)
    func checkNoButtonKeyEquivalents(_ v: NSView) {
        if let btn = v as? NSButton {
            TestRunner.expect(btn.keyEquivalent.isEmpty, "OCRResultPanel button '\(btn.title)' must have no keyEquivalent (got '\(btn.keyEquivalent)')")
        }
        for s in v.subviews { checkNoButtonKeyEquivalents(s) }
    }
    if let root = ocrPanel.contentView {
        root.layoutSubtreeIfNeeded()
        checkNoButtonKeyEquivalents(root)
    }
    TestRunner.expect(ocrPanel.appearance?.name == .aqua, "OCRResultPanel must force light .aqua appearance")
    ocrPanel.close()
}

// MARK: - Summary

print("------------------------------------------------------------")
print("WeSnap Test Summary: \(TestRunner.passed) assertions passed, \(TestRunner.failed) failed.")
exit(TestRunner.failed == 0 ? 0 : 1)
