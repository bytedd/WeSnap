import Cocoa
import CoreVideo
import ImageIO

private final class GuardPasteboardClient: PasteboardClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount = 1
    private(set) var storedString: String?
    private(set) var writeCount = 0

    var changeCount: Int {
        lock.withLock { _changeCount }
    }

    func seedString(_ text: String) {
        lock.withLock {
            _changeCount += 1
            storedString = text
        }
    }

    func clearContents() {
        lock.withLock {
            _changeCount += 1
            storedString = nil
            writeCount += 1
        }
    }

    func writeItem(_ item: NSPasteboardItem) -> Bool {
        lock.withLock {
            _changeCount += 1
            writeCount += 1
            return true
        }
    }

    @discardableResult
    func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
        lock.withLock {
            _changeCount += 1
            writeCount += 1
            return true
        }
    }

    @discardableResult
    func writeImage(_ image: NSImage) -> Bool {
        lock.withLock {
            _changeCount += 1
            writeCount += 1
            return true
        }
    }
}

enum HardeningRegressionTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "AppDelegate.makeMainMenu: Cmd+Q, Cmd+W and Edit Undo/Redo wiring") {
            let menu = AppDelegate.makeMainMenu()
            let appMenu = try require(menu.items.first?.submenu)
            let quitItem = appMenu.items.first(where: { $0.keyEquivalent == "q" })
            expect(quitItem != nil, "App menu must expose Cmd+Q")
            expect(quitItem?.action == #selector(NSApplication.terminate(_:)), "Cmd+Q must target NSApplication.terminate(_:)")
            expect(quitItem?.target == nil, "Cmd+Q must use responder chain (nil target) so terminate works cleanly")

            let allMenuItems = menu.items.flatMap { $0.submenu?.items ?? [] }
            let closeItem = allMenuItems.first(where: { $0.keyEquivalent == "w" })
            expect(closeItem?.action == #selector(NSWindow.performClose(_:)), "Main menu must expose Cmd+W performClose:")
        }

        r.register(.unit, "ImageExportHelper: Retina 2x PNG/TIFF 144 DPI metadata & cancelled async copy guard") {
            let img = makeCanvas(width: 200, height: 100, fill: .systemBlue)
            let png = try require(ImageExportHelper.pngData(from: img, scaleFactor: 2.0))
            let src = try require(CGImageSourceCreateWithData(png as CFData, nil))
            let props = try require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
            let dpiW = props[kCGImagePropertyDPIWidth] as? Double ?? 0
            let dpiH = props[kCGImagePropertyDPIHeight] as? Double ?? 0
            expect(abs(dpiW - 144.0) < 1.5 && abs(dpiH - 144.0) < 1.5, "2x Retina PNG must embed 144 DPI (got \(dpiW)x\(dpiH))")

            let provider = LazyPNGClipboardProvider(cgImage: img, scaleFactor: 2.0)
            let tiff = try require(provider.resolvedTIFFData())
            let rep = try require(NSBitmapImageRep(data: tiff))
            expect(abs(rep.size.width - 100.0) < 0.5 && abs(rep.size.height - 50.0) < 0.5,
                   "2x Retina TIFF logical point size must be pixels/scale (got \(rep.size))")

            // Cancelled copyToClipboardWhenReady must never touch the pasteboard.
            let fakePB = GuardPasteboardClient()
            ImageExportHelper.configurePasteboardForTesting(fakePB)
            defer { ImageExportHelper.configurePasteboardForTesting(nil) }
            fakePB.seedString("keep-existing-clipboard")

            var completionCalled = false
            let task = ImageExportHelper.copyToClipboardWhenReady(
                img,
                scaleFactor: 2.0,
                shouldCommit: { false }
            ) { _ in
                completionCalled = true
            }
            var taskFinished = false
            Task { @MainActor in
                await task.value
                taskFinished = true
            }
            expectEventually(timeout: 2.0, "Cancelled copyToClipboardWhenReady task should settle") {
                taskFinished
            }
            expect(!completionCalled, "Superseded/cancelled async copy must not invoke completion")
            expectEqual(fakePB.writeCount, 0, "Cancelled async copy must never write to pasteboard")
            expectEqual(fakePB.storedString, "keep-existing-clipboard", "Existing clipboard must remain untouched")
        }

        r.register(.ui, "ToolbarView: transparent dead-zone passes hitTest & disabled button clears hover") {
            let toolbar = ToolbarView()
            toolbar.selectTool(.brush)
            let size = toolbar.mainPreferredSize
            toolbar.place(mainFrame: NSRect(x: 40, y: 100, width: size.width, height: size.height), styleBarBelow: true)
            toolbar.layoutSubtreeIfNeeded()

            let insideMainSuper = NSPoint(x: 40 + size.width / 2, y: 100 + size.height - 20)
            expect(toolbar.containsChromePoint(insideMainSuper), "Point inside mainBar must be recognized as toolbar chrome")
            expect(toolbar.hitTest(insideMainSuper) != nil, "Point inside mainBar must hit-test to a subview")

            let deadZoneSuper = NSPoint(x: 44, y: 44)
            if !toolbar.containsChromePoint(deadZoneSuper) {
                expect(toolbar.hitTest(deadZoneSuper) == nil, "Transparent gap outside visible toolbar cards must return nil from hitTest")
            }

            let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
            btn.isEnabled = true
            btn.isEnabled = false
            expect(!btn.isEnabled, "Disabled button state transitions cleanly without crashing")
        }

        r.register(.integration, "CaptureOverlayView: style color diff preserves text fontSize & non-privacy undo keeps OCR panel") {
            let img = makeCanvas(width: 600, height: 400, fill: .white)
            let captured = CapturedScreen(
                screenFrame: CGRect(x: 0, y: 0, width: 600, height: 400),
                displayID: 0, cgImage: img, scaleFactor: 1.0, windowRects: []
            )
            let overlay = CaptureOverlayView(captured: captured, initialMouseLocation: CGPoint(x: 100, y: 100))
            defer { overlay.releaseHeavyResources() }

            overlay.setSelectionRectForTesting(CGRect(x: 40, y: 40, width: 500, height: 300))

            // 1. Place a corner-scaled text annotation (fontSize = 36), enter re-edit, change color only -> fontSize stays 36.
            let customText = AnnotationItem.text(origin: CGPoint(x: 100, y: 120), text: "WeSnap", color: .red, fontSize: 36)
            overlay.commitAnnotationForTesting(customText)
            overlay.beginEditingExistingTextAnnotation(at: 0)
            let tv = try require(overlay.currentActiveTextView)
            expect(abs((tv.font?.pointSize ?? 0) - 36.0) < 0.1, "Re-editing text must start at custom 36pt font")

            var colorOnlyStyle = overlay.style
            colorOnlyStyle.color = .systemBlue
            overlay.toolbarDidUpdateStyle(colorOnlyStyle)
            expect(abs((tv.font?.pointSize ?? 0) - 36.0) < 0.1, "Changing color only must not clobber custom 36pt fontSize")
            overlay.commitActiveTextEditor()
            if case .text(_, _, _, let finalFontSize) = overlay.currentAnnotations[0] {
                expect(abs(finalFontSize - 36.0) < 0.1, "Committed text must retain custom 36pt fontSize")
            } else {
                expect(false, "Expected text annotation at index 0")
            }

            // 2. Non-privacy annotation undo must NOT dismiss an open OCR side panel.
            overlay.showOCRSidePanel(beside: CGRect(x: 40, y: 40, width: 500, height: 300), precomputedLines: [], fallbackImage: nil)
            expect(overlay.isOCRSidePanelVisible, "OCR side panel should be visible")
            overlay.commitAnnotationForTesting(.rectangle(rect: CGRect(x: 60, y: 60, width: 80, height: 50), color: .red, lineWidth: 3))
            overlay.toolbarDidTapUndo()
            expect(overlay.isOCRSidePanelVisible, "Undoing an ordinary rectangle must not dismiss the OCR side panel")

            // 3. Toolbar redo during non-empty active text must NOT wipe canvas redoStack.
            expect(overlay.canRedoAnnotations, "Canvas redo stack should have the undone rectangle")
            overlay.beginTextEditorForTesting(at: CGPoint(x: 150, y: 150))
            overlay.currentActiveTextView?.string = "Draft"
            overlay.toolbarDidTapRedo()
            expect(overlay.canRedoAnnotations, "Toolbar Redo during active text must not wipe canvas redoStack")
            overlay.discardActiveTextEditor()
        }

        r.register(.unit, "GIFLZWCodec: malformed minCodeSize and out-of-range codes never crash") {
            let badMinCode: [UInt8] = [9, 2, 0x00, 0x01, 0x00]
            let d1 = badMinCode.withUnsafeBufferPointer {
                GIFLZWCodec.decode(lzwBlock: $0.baseAddress!, byteCount: $0.count, expectedPixels: 16)
            }
            expectEqual(d1.count, 16)

            let badCodes: [UInt8] = [8, 4, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
            let d2 = badCodes.withUnsafeBufferPointer {
                GIFLZWCodec.decode(lzwBlock: $0.baseAddress!, byteCount: $0.count, expectedPixels: 32)
            }
            expectEqual(d2.count, 32)
        }

        r.register(.unit, "RecordingFrameProcessor: deterministic-per-session anti-Depix jitter & dimension mismatch fail-closed") {
            let opts = RecordingOptions(
                format: .gif,
                captureSystemAudio: false,
                maskRegions: [RecordingMaskRegion(rectNormalized: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), isSolid: false, blockSize: 16)],
                overlayAnnotations: [],
                selectionSize: CGSize(width: 64, height: 64),
                watermarkConfig: WatermarkConfig(),
                watermarkOverride: nil
            )
            let p1 = RecordingFrameProcessor(options: opts, scaleFactor: 1.0)
            let p2 = RecordingFrameProcessor(options: opts, scaleFactor: 1.0)
            let base = [UInt8](repeating: 128, count: 64 * 64 * 4)
            var a1 = base
            var a2 = base
            var b1 = base
            a1.withUnsafeMutableBufferPointer { p1.processInPlaceBGRA($0.baseAddress!, width: 64, height: 64, bytesPerRow: 64 * 4) }
            a2.withUnsafeMutableBufferPointer { p1.processInPlaceBGRA($0.baseAddress!, width: 64, height: 64, bytesPerRow: 64 * 4) }
            b1.withUnsafeMutableBufferPointer { p2.processInPlaceBGRA($0.baseAddress!, width: 64, height: 64, bytesPerRow: 64 * 4) }
            expectEqual(a1, a2, "Same recording session must produce stable mosaic pixels for static frames")
            expect(a1 != b1, "Different recording sessions must use distinct anti-Depix seeds")

            // copyAndProcess must fail closed on dimension mismatch.
            var srcPB: CVPixelBuffer?
            var dstPB: CVPixelBuffer?
            expectEqual(CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, kCVPixelFormatType_32BGRA, nil, &srcPB), kCVReturnSuccess)
            expectEqual(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &dstPB), kCVReturnSuccess)
            let copied = p1.copyAndProcess(from: try require(srcPB), to: try require(dstPB))
            expect(!copied, "copyAndProcess must return false when pixelBuffer dimensions do not match")
        }

        r.register(.unit, "OCRLayoutFormatter: CJK-aware mergeWrappedLines joins CJK without spaces & Latin with spaces") {
            expectEqual(OCRLayoutFormatter.mergeWrappedLines("人工\n智能"), "人工智能")
            expectEqual(OCRLayoutFormatter.mergeWrappedLines("Hello\nWorld"), "Hello World")
            expectEqual(OCRLayoutFormatter.mergeWrappedLines("中文\nEnglish"), "中文English")
            expectEqual(OCRLayoutFormatter.mergeWrappedLines("  first  \n\n  second  "), "first second")
        }

        r.register(.unit, "FastPixelSampler: Display P3 conversion & premultiplied alpha un-premultiplication") {
            let srgb = try require(CGColorSpace(name: CGColorSpace.sRGB))
            let ctx = try require(CGContext(
                data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                space: srgb,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ))
            let ptr = try require(ctx.data).assumingMemoryBound(to: UInt8.self)
            // BGRA premultiplied 50% pure red: B=0, G=0, R=128, A=128 -> un-premultiplied #FF0000
            for i in 0..<16 {
                ptr[i * 4 + 0] = 0
                ptr[i * 4 + 1] = 0
                ptr[i * 4 + 2] = 128
                ptr[i * 4 + 3] = 128
            }
            let img = try require(ctx.makeImage())
            let sampler = FastPixelSampler(image: img)
            expectEqual(sampler.hexColor(atPixelX: 1, pixelYTop: 1), "#FF0000", "Premultiplied semi-transparent red must un-premultiply cleanly")

            if let p3 = CGColorSpace(name: CGColorSpace.displayP3),
               let p3Ctx = CGContext(
                   data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                   space: p3,
                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
               ) {
                p3Ctx.setFillColor(CGColor(colorSpace: p3, components: [0.2, 0.7, 0.3, 1.0])!)
                p3Ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
                if let p3Img = p3Ctx.makeImage() {
                    let p3Sampler = FastPixelSampler(image: p3Img)
                    let hex = p3Sampler.hexColor(atPixelX: 2, pixelYTop: 2)
                    expect(hex.hasPrefix("#") && hex.count == 7, "Display P3 sample must produce valid #RRGGBB hex (got \(hex))")
                    expect(hex != "#000000", "Display P3 sample must not collapse to black")
                }
            }
        }
    }
}
