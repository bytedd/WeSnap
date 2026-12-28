import Cocoa
import ImageIO

enum WatermarkTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "WatermarkConfig: defaults, legacy JSON compatibility, stroke clamping & Hex conversion") {
            let def = WatermarkConfig.default
            expect(!def.enabledForScreenshot && !def.enabledForGIF && !def.enabledForVideo, "Watermark must default OFF across all formats")
            expect(!def.isAnyEnabled)
            expectEqual(def.defaultPosition, .bottomRight)
            expect(def.strokeEnabled, "Watermark stroke must default enabled")
            expectEqual(def.strokeColorHex, "#1F2329")
            expectClose(def.strokeWidth, 2.0, accuracy: 0.01)

            var wideStroke = def
            wideStroke.strokeWidth = 99.0
            expectEqual(wideStroke.clampedStrokeWidth, 8.0)
            wideStroke.strokeWidth = -2.0
            expectEqual(wideStroke.clampedStrokeWidth, 0.5)

            expectEqual(WatermarkConfig.hexString(from: NSColor(srgbRed: 1.0, green: 0.25, blue: 0.5, alpha: 1.0)), "#FF4080")
            expect(WatermarkConfig.color(fromHex: "#FF4080") != nil)
            expect(WatermarkConfig.color(fromHex: "  ff4080 ") != nil, "Hex parser should tolerate whitespace and omitted #")
            expect(WatermarkConfig.color(fromHex: "#FFF") == nil, "Short hex must return nil")
            expect(WatermarkConfig.color(fromHex: "#GGGGGG") == nil, "Non-hex string must return nil")

            let legacyJSON = """
            {
              "enabledForScreenshot": true,
              "enabledForGIF": false,
              "enabledForVideo": false,
              "kind": "text",
              "text": "Legacy",
              "fontSize": 20,
              "textColorHex": "#FFFFFF",
              "emoji": "🔥",
              "emojiSize": 32,
              "imagePath": "",
              "opacity": 0.9,
              "defaultPosition": "bottomRight"
            }
            """.data(using: .utf8)!
            let decoded = try require(try? JSONDecoder().decode(WatermarkConfig.self, from: legacyJSON), "Legacy JSON must decode cleanly")
            expect(decoded.strokeEnabled && decoded.strokeColorHex == "#1F2329", "Legacy JSON must inherit default stroke config")
            expectEqual(decoded.text, "Legacy")
        }

        r.register(.unit, "WatermarkConfig: invalid fields fall back independently and numeric ranges normalize") {
            let malformed = """
            {
              "enabledForGIF": true,
              "enabledForVideo": "not-a-bool",
              "kind": "future-kind",
              "defaultPosition": null,
              "text": "keep me",
              "fontName": "   ",
              "fontSize": "large",
              "textColorHex": "not-a-color",
              "emojiSize": -10,
              "imageMaxDimension": 99999,
              "strokeWidth": 0,
              "opacity": 5
            }
            """.data(using: .utf8)!
            let cfg = try require(
                try? JSONDecoder().decode(WatermarkConfig.self, from: malformed),
                "One bad field must not discard the whole watermark configuration"
            )
            expect(cfg.enabledForGIF && !cfg.enabledForVideo)
            expectEqual(cfg.kind, .text)
            expectEqual(cfg.defaultPosition, .bottomRight)
            expectEqual(cfg.text, "keep me")
            expectEqual(cfg.fontName, WatermarkConfig.default.fontName)
            expectEqual(cfg.textColorHex, WatermarkConfig.default.textColorHex)
            expectEqual(cfg.fontSize, WatermarkConfig.default.fontSize)
            expectEqual(cfg.emojiSize, 20)
            expectEqual(cfg.imageMaxDimension, 240)
            expectEqual(cfg.strokeWidth, 0.5)
            expectEqual(cfg.opacity, 1.0)
        }

        r.register(.unit, "WatermarkRenderer: all 5 positions, tiny canvas clamping, hit-test & session override isolation") {
            let def = WatermarkConfig.default
            let canvas = CGRect(x: 0, y: 0, width: 600, height: 400)

            let br = WatermarkRenderer.resolvedRect(for: def, override: nil, in: canvas)
            expect(br.maxX > canvas.midX && br.minY < canvas.midY, "bottomRight must sit in bottom-right quadrant")

            var blCfg = def; blCfg.defaultPosition = .bottomLeft
            let bl = WatermarkRenderer.resolvedRect(for: blCfg, override: nil, in: canvas)
            expect(bl.minX < canvas.midX && bl.minY < canvas.midY, "bottomLeft must sit in bottom-left quadrant")

            var trCfg = def; trCfg.defaultPosition = .topRight
            let tr = WatermarkRenderer.resolvedRect(for: trCfg, override: nil, in: canvas)
            expect(tr.maxX > canvas.midX && tr.maxY > canvas.midY, "topRight must sit in top-right quadrant")

            var tlCfg = def; tlCfg.defaultPosition = .topLeft
            let tl = WatermarkRenderer.resolvedRect(for: tlCfg, override: nil, in: canvas)
            expect(tl.minX < canvas.midX && tl.maxY > canvas.midY, "topLeft must sit in top-left quadrant")

            var centerCfg = def; centerCfg.defaultPosition = .center
            let ctr = WatermarkRenderer.resolvedRect(for: centerCfg, override: nil, in: canvas)
            expectClose(ctr.midX, canvas.midX, accuracy: 1.0)
            expectClose(ctr.midY, canvas.midY, accuracy: 1.0)

            // Tiny canvas shrinks watermark to <= 90% and stays strictly inside canvas.
            let tinyCanvas = CGRect(x: 0, y: 0, width: 40, height: 30)
            let shrunk = WatermarkRenderer.resolvedRect(for: def, override: nil, in: tinyCanvas)
            expect(shrunk.width <= tinyCanvas.width * 0.9 + 0.5 && shrunk.height <= tinyCanvas.height * 0.9 + 0.5, "Tiny canvas must shrink watermark <= 90%")

            let veryTiny = CGRect(x: 0, y: 0, width: 8, height: 8)
            let contained = WatermarkRenderer.resolvedRect(for: def, override: nil, in: veryTiny)
            expect(veryTiny.contains(contained), "8×8 selection must not produce out-of-bounds watermark geometry")

            // Session override must never mutate persisted AppSettings.shared.watermarkConfig.
            let beforeSaved = AppSettings.shared.watermarkConfig
            var override = WatermarkSessionOverride()
            override.customCenterNormalized = CGPoint(x: 0.2, y: 0.8)
            override.scaleMultiplier = 2.0
            override.clampScale()
            let movedRect = WatermarkRenderer.resolvedRect(for: def, override: override, in: canvas)
            expect(movedRect.midX < canvas.midX && movedRect.midY > canvas.midY, "Session override must relocate watermark to top-left")
            expect(movedRect.width > br.width, "Session scaleMultiplier > 1 must enlarge watermark")
            expectEqual(AppSettings.shared.watermarkConfig, beforeSaved, "Session override must never mutate persisted WatermarkConfig")

            let corners = WatermarkRenderer.cornerHandles(for: movedRect)
            expectEqual(corners.count, 4)
            expectEqual(WatermarkRenderer.hitTest(point: corners[0], watermarkRect: movedRect, allowResize: true), .cornerHandle(index: 0))
            expectEqual(WatermarkRenderer.hitTest(point: corners[0], watermarkRect: movedRect, allowResize: false), .body)
            expectEqual(WatermarkRenderer.hitTest(point: CGPoint(x: movedRect.midX, y: movedRect.midY), watermarkRect: movedRect, allowResize: true), .body)
            expect(WatermarkRenderer.hitTest(point: CGPoint(x: 590, y: 10), watermarkRect: movedRect, allowResize: true) == nil)
        }

        r.register(.unit, "WatermarkRenderer: text stroke visibility, emoji, image mtime cache & corrupt image fallback") {
            let whiteCanvas = makeCanvas(width: 360, height: 180, fill: .white)

            var whiteNoStroke = WatermarkConfig.default
            whiteNoStroke.enabledForScreenshot = true
            whiteNoStroke.kind = .text
            whiteNoStroke.text = "WHITE"
            whiteNoStroke.textColorHex = "#FFFFFF"
            whiteNoStroke.opacity = 1.0
            whiteNoStroke.strokeEnabled = false

            var whiteWithStroke = whiteNoStroke
            whiteWithStroke.strokeEnabled = true
            whiteWithStroke.strokeColorHex = "#1F2329"
            whiteWithStroke.strokeWidth = 3.0

            let imgNoStroke = try require(AnnotationRenderer.renderCroppedImage(
                baseImage: whiteCanvas, viewSize: CGSize(width: 360, height: 180), scaleFactor: 1.0,
                selectionRect: CGRect(x: 0, y: 0, width: 360, height: 180), annotations: [], pixelatedCache: [:],
                watermarkConfig: whiteNoStroke
            ))
            let imgWithStroke = try require(AnnotationRenderer.renderCroppedImage(
                baseImage: whiteCanvas, viewSize: CGSize(width: 360, height: 180), scaleFactor: 1.0,
                selectionRect: CGRect(x: 0, y: 0, width: 360, height: 180), annotations: [], pixelatedCache: [:],
                watermarkConfig: whiteWithStroke
            ))
            expect(countDifferingPixels(between: whiteCanvas, and: imgWithStroke) > 80, "White text with dark stroke must be clearly visible on pure white background")
            expect(imagesDiffer(imgNoStroke, imgWithStroke), "Stroked text must visually differ from unstroked text")

            // Emoji rendering
            var emojiCfg = WatermarkConfig.default
            emojiCfg.enabledForScreenshot = true
            emojiCfg.kind = .emoji
            emojiCfg.emoji = "🔥"
            let blackCanvas = makeCanvas(width: 300, height: 200, fill: .black)
            let withEmoji = try require(AnnotationRenderer.renderCroppedImage(
                baseImage: blackCanvas, viewSize: CGSize(width: 300, height: 200), scaleFactor: 1.0,
                selectionRect: CGRect(x: 0, y: 0, width: 300, height: 200), annotations: [], pixelatedCache: [:],
                watermarkConfig: emojiCfg
            ))
            expect(countDifferingPixels(between: blackCanvas, and: withEmoji) > 50, "Emoji watermark must render visibly")

            // Image watermark: real PNG aspect ratio, mtime cache refresh, missing & corrupt file safety.
            try withTempDirectory { dir in
                let pngURL = dir.appendingPathComponent("logo.png")
                let redLogo = makeCanvas(width: 80, height: 40, fill: .red)
                let redData = try require(ImageExportHelper.pngData(from: redLogo))
                try redData.write(to: pngURL)

            var imgCfg = WatermarkConfig.default
                imgCfg.enabledForScreenshot = true
                imgCfg.kind = .image
                imgCfg.imagePath = pngURL.path
                imgCfg.imageMaxDimension = 80
                imgCfg.opacity = 1.0

                let sz = WatermarkRenderer.intrinsicSize(for: imgCfg)
                expectClose(sz.width, 80, accuracy: 1.0)
                expectClose(sz.height, 40, accuracy: 1.0, "Image watermark must preserve 2:1 aspect ratio")

                let loaded1 = try require(WatermarkRenderer.loadWatermarkCGImage(path: pngURL.path))
                expectEqual(loaded1.width, 80)

                let originalDate = try require(
                    (try FileManager.default.attributesOfItem(atPath: pngURL.path))[.modificationDate] as? Date
                )
                // Overwrite with new dimensions & size while restoring the exact old mtime:
                // the cache must still invalidate on size.
                let blueLogo = makeCanvas(width: 40, height: 40, fill: .blue)
                var blueData = try require(ImageExportHelper.pngData(from: blueLogo))
                blueData.append(Data(repeating: 0, count: 256))
                try blueData.write(to: pngURL)
                try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: pngURL.path)
                let loadedSameTimestamp = try require(WatermarkRenderer.loadWatermarkCGImage(path: pngURL.path))
                expectEqual(loadedSameTimestamp.width, 40, "Cache must invalidate when file size changes despite identical mtime")

                // Bump modificationDate to verify the mtime component also invalidates.
                let futureDate = Date().addingTimeInterval(5)
                try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: pngURL.path)

                let loaded2 = try require(WatermarkRenderer.loadWatermarkCGImage(path: pngURL.path))
                expectEqual(loaded2.width, 40, "Cache must invalidate when watermark file mtime changes")

                // JPEG with EXIF orientation 6 must be decoded upright (80×40 raw becomes 40×80).
                let orientedURL = dir.appendingPathComponent("oriented.jpg")
                let rawJPEG = makeCanvas(width: 80, height: 40, fill: .systemOrange)
                let dest = try require(CGImageDestinationCreateWithURL(
                    orientedURL as CFURL, "public.jpeg" as CFString, 1, nil
                ))
                CGImageDestinationAddImage(
                    dest, rawJPEG,
                    [kCGImagePropertyOrientation: 6] as CFDictionary
                )
                expect(CGImageDestinationFinalize(dest), "Test JPEG must be written")
                let oriented = try require(WatermarkRenderer.loadWatermarkCGImage(path: orientedURL.path))
                expectEqual(oriented.width, 40, "EXIF-rotated watermark must apply orientation")
                expectEqual(oriented.height, 80)

                // Corrupt image file must fail gracefully without drawing a placeholder into a real capture.
                let corruptURL = dir.appendingPathComponent("corrupt.png")
                try Data("not-a-valid-png".utf8).write(to: corruptURL)
                expect(WatermarkRenderer.loadWatermarkCGImage(path: corruptURL.path) == nil, "Corrupt image must return nil cleanly")

                imgCfg.imagePath = corruptURL.path
                let fallbackRendered = try require(AnnotationRenderer.renderCroppedImage(
                    baseImage: whiteCanvas, viewSize: CGSize(width: 360, height: 180), scaleFactor: 1.0,
                    selectionRect: CGRect(x: 0, y: 0, width: 360, height: 180), annotations: [], pixelatedCache: [:],
                    watermarkConfig: imgCfg
                ))
                expect(!WatermarkRenderer.hasRenderableContent(for: imgCfg), "Corrupt image must not enable watermark editing")
                expect(!imagesDiffer(whiteCanvas, fallbackRendered), "Missing/corrupt image watermark must leave a real screenshot unchanged")

                imgCfg.imagePath = ""
                expect(!WatermarkRenderer.hasRenderableContent(for: imgCfg), "Missing image path must not enable watermark editing")
                imgCfg.imagePath = pngURL.path
                expect(WatermarkRenderer.hasRenderableContent(for: imgCfg), "Valid image must enable watermark editing")
            }
        }

        r.register(.unit, "WatermarkRenderer: blank text and emoji do not draw default content into a capture") {
            let canvas = makeCanvas(width: 360, height: 180, fill: .white)
            var cfg = WatermarkConfig.default
            cfg.enabledForScreenshot = true
            for kind: WatermarkKind in [.text, .emoji] {
                cfg.kind = kind
                cfg.text = "   "
                cfg.emoji = "   "
                expect(!WatermarkRenderer.hasRenderableContent(for: cfg), "Blank active content must not be editable")
                let result = try require(AnnotationRenderer.renderCroppedImage(
                    baseImage: canvas, viewSize: CGSize(width: 360, height: 180), scaleFactor: 1.0,
                    selectionRect: CGRect(x: 0, y: 0, width: 360, height: 180),
                    annotations: [], pixelatedCache: [:], watermarkConfig: cfg
                ))
                expect(!imagesDiffer(canvas, result), "Blank watermark must not export default content")
            }
        }

        r.register(.unit, "WatermarkRenderer.makeOverlayBGRA: tight-ROI memory budget (<256 KB vs 33 MB full 4K)") {
            var wmCfg = WatermarkConfig.default
            wmCfg.enabledForVideo = true
            wmCfg.text = "WeSnap"
            let overlay = try require(
                WatermarkRenderer.makeOverlayBGRA(
                    config: wmCfg,
                    override: nil,
                    pixelSize: CGSize(width: 1920, height: 1080),
                    scaleFactor: 2.0
                ),
                "Watermark BGRA overlay must render cleanly"
            )
            expect(overlay.roiWidth > 0 && overlay.roiHeight > 0, "Watermark tight ROI must have positive dimensions")
            expect(overlay.roiWidth < overlay.width / 2 && overlay.roiHeight < overlay.height / 2, "Tight ROI must be a small fraction of full frame")
            expect(overlay.bytes.count < 256 * 1024, "Watermark tight-ROI buffer must stay < 256 KB (got \(overlay.bytes.count / 1024) KB)")
            expectEqual(overlay.bytes.count, overlay.roiWidth * overlay.roiHeight * 4, "Tight ROI buffer must match exact tightly-packed BGRA byte count")
        }

        r.register(.unit, "WatermarkRenderer: oversized text and emoji are fitted inside the 90% canvas rect") {
            for kind: WatermarkKind in [.text, .emoji] {
                var cfg = WatermarkConfig.default
                cfg.kind = kind
                cfg.fontSize = 64
                cfg.emojiSize = 140
                cfg.strokeEnabled = false
                cfg.text = String(repeating: "超长水印文本", count: 20)
                cfg.emoji = String(repeating: "😀", count: 40)
                let pixelSize = CGSize(width: 360, height: 180)
                let rect = WatermarkRenderer.resolvedRect(
                    for: cfg, override: nil,
                    in: CGRect(origin: .zero, size: pixelSize)
                )
                let overlay = try require(WatermarkRenderer.makeOverlayBGRA(
                    config: cfg, override: nil, pixelSize: pixelSize, scaleFactor: 1.0
                ))
                expect(overlay.roiWidth > 0 && overlay.roiHeight > 0, "\(kind) watermark must actually draw")
                expect(overlay.roiWidth <= Int(ceil(rect.width)) + 1,
                       "\(kind) glyph width \(overlay.roiWidth) must not exceed resolved rect \(rect.width)")
                expect(overlay.roiHeight <= Int(ceil(rect.height)) + 1,
                       "\(kind) glyph height \(overlay.roiHeight) must not exceed resolved rect \(rect.height)")
            }
        }
    }
}
