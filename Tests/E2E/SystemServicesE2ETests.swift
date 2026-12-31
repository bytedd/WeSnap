import Cocoa
import CoreText
import ImageIO

enum SystemServicesE2ETests {
    @MainActor
    private static func runOCRBlocking(_ img: CGImage, timeout: TimeInterval = 10.0) -> Result<String, Error>? {
        var outcome: Result<String, Error>?
        OCREngine.shared.recognizeText(in: img) { res in
            outcome = res
        }
        let deadline = Date().addingTimeInterval(timeout)
        while outcome == nil && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return outcome
    }

    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.e2e, "OCREngine (Live Vision ML): Chinese + English + numeric reading order & blank image") {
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

            let result = try require(runOCRBlocking(ocrImg), "OCR completion must fire on main RunLoop within timeout")
            switch result {
            case .failure(let err):
                try skipOrFailInStrictEnv("Vision ML daemon unavailable in current environment: \(err.localizedDescription)")
            case .success(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try skipOrFailInStrictEnv("Vision ML daemon returned empty text in headless/sandboxed CLI")
                }
                expect(text.contains("WeSnap"), "Live OCR must recognize 'WeSnap' (got: \(text))")
                expect(text.contains("离线") || text.contains("文字"), "Live OCR must recognize Chinese text (got: \(text))")
                expect(text.contains("2026"), "Live OCR must recognize '2026' (got: \(text))")
            }

            let blank = makeCanvas(width: 300, height: 150, fill: .white)
            let blankRes = try require(runOCRBlocking(blank), "Blank image OCR callback must complete")
            switch blankRes {
            case .success(let text):
                expect(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Blank image must recognize empty string (got: '\(text)')")
            case .failure(let err):
                expect(false, "Blank image OCR failed even though Vision daemon succeeded on text image: \(err.localizedDescription)")
            }
        }

        r.register(.e2e, "NSPasteboard.general (Live XPC): lazy 4K PNG round-trip, quit flush & no-clobber") {
            let pb = NSPasteboard.general
            let savedItems: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                return dict
            }
            defer {
                pb.clearContents()
                if !savedItems.isEmpty {
                    let restored: [NSPasteboardItem] = savedItems.compactMap { dict in
                        guard !dict.isEmpty else { return nil }
                        let item = NSPasteboardItem()
                        for (type, data) in dict {
                            item.setData(data, forType: type)
                        }
                        return item
                    }
                    if !restored.isEmpty {
                        pb.writeObjects(restored)
                    }
                }
            }

            pb.clearContents()
            let pasteboardAvailable = pb.setString("wesnap-probe", forType: .string) && (pb.string(forType: .string) == "wesnap-probe")
            if !pasteboardAvailable {
                try skipOrFailInStrictEnv("pboard XPC daemon unavailable in sandboxed CLI")
            }

            let img4K = makeCanvas(width: 3840, height: 2160, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemTeal.cgColor)
                ctx.fill(CGRect(x: 200, y: 200, width: 1400, height: 900))
            }
            ImageExportHelper.copyToClipboard(img4K, scaleFactor: 2.0)
            let pngBytes = try require(pb.data(forType: .png), "Live pasteboard lazy provider must deliver PNG data")
            let src = try require(CGImageSourceCreateWithData(pngBytes as CFData, nil))
            let decoded = try require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            expectEqual(decoded.width, 3840)
            expectEqual(decoded.height, 2160)

            let imgSmall = makeCanvas(width: 160, height: 120, fill: .systemOrange)
            ImageExportHelper.copyToClipboard(imgSmall, scaleFactor: 2.0)
            ImageExportHelper.flushPendingClipboardIfNeeded()
            let flushed = try require(pb.data(forType: .png), "Flushed PNG must remain on live NSPasteboard")
            let flushedSrc = try require(CGImageSourceCreateWithData(flushed as CFData, nil))
            let flushedImg = try require(CGImageSourceCreateImageAtIndex(flushedSrc, 0, nil))
            expectEqual(flushedImg.width, 160)
            expectEqual(flushedImg.height, 120)

            ImageExportHelper.copyToClipboard(imgSmall, scaleFactor: 2.0)
            pb.clearContents()
            pb.setString("newer-user-text", forType: .string)
            ImageExportHelper.flushPendingClipboardIfNeeded()
            expectEqual(pb.string(forType: .string), "newer-user-text", "Quit flush must not clobber newer live pasteboard content")
        }
    }
}
