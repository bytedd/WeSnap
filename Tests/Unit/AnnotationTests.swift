import Cocoa

enum AnnotationTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "AnnotationRenderer: each tool renders distinct pixels in its target region") {
            let viewSize = CGSize(width: 400, height: 300)
            let base = makeCanvas(width: 800, height: 600, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(CGRect(x: 100, y: 100, width: 200, height: 150))
            }
            let pix = try require(
                AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 2.0),
                "Pixelated mosaic image should be generated"
            )
            expectEqual(pix.width, 25, "Compact 2x mosaic width should be 25")
            expectEqual(pix.height, 19, "Compact 2x mosaic height should be 19")

            let selection = CGRect(x: 0, y: 0, width: 400, height: 300)
            let clean = try require(
                AnnotationRenderer.renderCroppedImage(
                    baseImage: base, viewSize: viewSize, scaleFactor: 2.0,
                    selectionRect: selection, annotations: [], pixelatedCache: [16: pix], includeAnnotations: false
                ),
                "Clean 2x crop must succeed"
            )
            expectEqual(clean.width, 800)
            expectEqual(clean.height, 600)

            let toolCases: [(String, AnnotationItem, CGRect)] = [
                ("rectangle", .rectangle(rect: CGRect(x: 20, y: 20, width: 80, height: 50), color: .red, lineWidth: 4), CGRect(x: 30, y: 450, width: 180, height: 120)),
                ("ellipse", .ellipse(rect: CGRect(x: 140, y: 20, width: 60, height: 60), color: .systemYellow, lineWidth: 4), CGRect(x: 270, y: 430, width: 140, height: 140)),
                ("arrow", .arrow(start: CGPoint(x: 30, y: 120), end: CGPoint(x: 180, y: 200), color: .systemGreen, lineWidth: 4), CGRect(x: 50, y: 180, width: 330, height: 200)),
                ("brush-single", .brush(points: [CGPoint(x: 250, y: 250)], color: .black, lineWidth: 8), CGRect(x: 480, y: 80, width: 40, height: 40)),
                ("brush-stroke", .brush(points: [CGPoint(x: 20, y: 200), CGPoint(x: 60, y: 230), CGPoint(x: 110, y: 190)], color: .systemBlue, lineWidth: 4), CGRect(x: 30, y: 120, width: 210, height: 120)),
                ("mosaic", .mosaic(points: [CGPoint(x: 60, y: 60), CGPoint(x: 140, y: 100)], brushWidth: 28, blockSize: 16), CGRect(x: 90, y: 360, width: 230, height: 140)),
                ("solidMask", .solidMask(points: [CGPoint(x: 240, y: 140), CGPoint(x: 340, y: 140)], brushWidth: 24, color: NSColor(srgbRed: 0.13, green: 0.59, blue: 0.95, alpha: 1.0)), CGRect(x: 450, y: 280, width: 260, height: 80)),
                ("text", .text(origin: CGPoint(x: 40, y: 240), text: "WeSnap 标注测试", color: .red, fontSize: 20), CGRect(x: 60, y: 40, width: 420, height: 100))
            ]

            for (label, item, roiTopLeft) in toolCases {
                let rendered = try require(
                    AnnotationRenderer.renderCroppedImage(
                        baseImage: base, viewSize: viewSize, scaleFactor: 2.0,
                        selectionRect: selection, annotations: [item], pixelatedCache: [16: pix], includeAnnotations: true
                    ),
                    "Render must succeed for \(label)"
                )
                let diffPixels = countDifferingPixels(between: clean, and: rendered, in: roiTopLeft)
                expect(diffPixels > 20, "Tool '\(label)' must visibly modify pixels in its ROI (got \(diffPixels) differing pixels)")
            }

            // Degenerate no-op annotations (zero-length arrow, empty text) must not crash or corrupt canvas.
            let noopItems: [AnnotationItem] = [
                .arrow(start: CGPoint(x: 180, y: 180), end: CGPoint(x: 180, y: 180), color: .red, lineWidth: 4),
                .text(origin: CGPoint(x: 30, y: 260), text: "", color: .red, fontSize: 18)
            ]
            let noopImg = try require(
                AnnotationRenderer.renderCroppedImage(
                    baseImage: base, viewSize: viewSize, scaleFactor: 2.0,
                    selectionRect: selection, annotations: noopItems, pixelatedCache: [16: pix], includeAnnotations: true
                ),
                "Degenerate no-op annotations must render cleanly"
            )
            expectEqual(countDifferingPixels(between: clean, and: noopImg), 0, "Zero-length arrow and empty text must not alter pixels")
        }

        r.register(.unit, "AnnotationRenderer: Retina crop clamping, zero-size safety & 4K cache budget") {
            let base = makeCanvas(width: 200, height: 200, fill: .white) { ctx in
                ctx.setFillColor(NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0).cgColor)
                ctx.fill(CGRect(x: 150, y: 150, width: 50, height: 50))
            }
            let clamped = try require(
                AnnotationRenderer.renderCroppedImage(
                    baseImage: base, viewSize: CGSize(width: 200, height: 200), scaleFactor: 1.0,
                    selectionRect: CGRect(x: 150, y: 150, width: 200, height: 200), annotations: [], pixelatedCache: [:]
                ),
                "Out-of-bounds selection must clamp instead of failing"
            )
            expectEqual(clamped.width, 50)
            expectEqual(clamped.height, 50)
            expectPixelClose(clamped, x: 25, yTop: 25, r: 51, g: 102, b: 204, tolerance: 8, "Zero-copy fast path must crop exact top-right AppKit region")

            let empty = AnnotationRenderer.renderCroppedImage(
                baseImage: base, viewSize: CGSize(width: 200, height: 200), scaleFactor: 1.0,
                selectionRect: CGRect(x: 50, y: 50, width: 0, height: 0), annotations: [], pixelatedCache: [:]
            )
            expect(empty == nil, "Zero-size selection must safely return nil")

            let tiny = makeCanvas(width: 2, height: 2, fill: .red)
            let tinyPix = try require(
                AnnotationRenderer.makePixelatedImage(from: tiny, blockSize: 16, scaleFactor: 2.0),
                "Tiny 2x2 mosaic must succeed"
            )
            expect(tinyPix.width >= 1 && tinyPix.height >= 1, "Tiny image mosaic dimensions must be >= 1")

            // Deterministic structural memory budget across all 3 mosaic sizes on a 4K canvas.
            let img4K = makeCanvas(width: 3840, height: 2160, fill: .white)
            var cacheBytes = 0
            for sz in AnnotationStyle.mosaicSizes {
                let pix = try require(AnnotationRenderer.makePixelatedImage(from: img4K, blockSize: sz, scaleFactor: 2.0))
                cacheBytes += pix.bytesPerRow * pix.height
            }
            expect(cacheBytes < 512 * 1024, "3x 4K mosaic cache must stay < 512 KB (got \(cacheBytes / 1024) KB)")
        }

        r.register(.unit, "AnnotationRenderer: anti-Depix mosaic jitter, solid redaction & fail-closed cache fallback") {
            let base = makeCanvas(width: 256, height: 256, fill: .gray) { ctx in
                ctx.setFillColor(NSColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1.0).cgColor)
                ctx.fill(CGRect(x: 32, y: 32, width: 192, height: 192))
            }
            let pix1 = try require(AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 1.0, solidRedaction: false))
            let pix2 = try require(AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 1.0, solidRedaction: false))
            expect(imagesDiffer(pix1, pix2), "Cryptographic random jitter must make repeated mosaic passes non-deterministic")

            // Verify anti-Depix jitter actually perturbs around block average within ±22 and forces alpha=255.
            let bytes1 = readRGBABytes(from: pix1)
            var maxDeltaFromMean = 0
            var allOpaque = true
            // Center blocks (x=4..12, y=4..12) cover the uniform (51, 128, 204) blue region.
            for y in 4..<12 {
                for x in 4..<12 {
                    let off = (y * pix1.width + x) * 4
                    if bytes1[off + 3] != 255 { allOpaque = false }
                    let dr = abs(Int(bytes1[off]) - 51)
                    let dg = abs(Int(bytes1[off + 1]) - 128)
                    let db = abs(Int(bytes1[off + 2]) - 204)
                    maxDeltaFromMean = max(maxDeltaFromMean, max(dr, max(dg, db)))
                }
            }
            expect(allOpaque, "All anti-Depix mosaic blocks must be 100% opaque (alpha == 255)")
            expect(maxDeltaFromMean >= 2 && maxDeltaFromMean <= 26, "Anti-Depix jitter must perturb block RGB within ±22 envelope (maxDelta=\(maxDeltaFromMean))")

            let solid1 = try require(AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 1.0, solidRedaction: true))
            let solid2 = try require(AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 1.0, solidRedaction: true))
            expect(!imagesDiffer(solid1, solid2), "Solid redaction must produce deterministic zero-entropy opaque charcoal")

            // Fail-closed privacy fallback: mosaic with empty cache MUST redact pixels with opaque charcoal.
            let raw = makeCanvas(width: 200, height: 120, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(CGRect(x: 40, y: 30, width: 120, height: 60))
            }
            let mosaicStroke = AnnotationItem.mosaic(points: [CGPoint(x: 60, y: 60), CGPoint(x: 140, y: 60)], brushWidth: 28, blockSize: 16)
            let redacted = try require(
                AnnotationRenderer.renderCroppedImage(
                    baseImage: raw, viewSize: CGSize(width: 200, height: 120), scaleFactor: 1.0,
                    selectionRect: CGRect(x: 0, y: 0, width: 200, height: 120),
                    annotations: [mosaicStroke], pixelatedCache: [:], includeAnnotations: true
                ),
                "Fail-closed mosaic render must succeed"
            )
            expectPixelClose(redacted, x: 100, yTop: 60, r: 30, g: 28, b: 28, tolerance: 4, "Empty mosaic cache must fail-closed to opaque charcoal (30,28,28)")
        }

        r.register(.unit, "AnnotationRenderer: solid redaction remains opaque beneath later mosaic") {
            let base = makeCanvas(width: 100, height: 100, fill: .white)
            let mosaic = try require(AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 1))
            let items: [AnnotationItem] = [
                .solidMask(points: [CGPoint(x: 50, y: 50)], brushWidth: 40, color: .black),
                .mosaic(points: [CGPoint(x: 50, y: 50)], brushWidth: 60, blockSize: 16)
            ]
            let result = try require(AnnotationRenderer.renderCroppedImage(
                baseImage: base, viewSize: CGSize(width: 100, height: 100), scaleFactor: 1,
                selectionRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                annotations: items, pixelatedCache: [16: mosaic]))
            expectPixelClose(result, x: 50, yTop: 50, r: 0, g: 0, b: 0, tolerance: 3,
                "Later mosaic must never recover original image inside solid privacy mask")
        }

        r.register(.unit, "AnnotationRenderer: mosaic never samples pixels hidden beneath a solid mask") {
            let viewSize = CGSize(width: 64, height: 32)
            let base = makeCanvas(width: 64, height: 32, fill: .black)
            let solid = AnnotationItem.solidMask(
                points: [CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 32)],
                brushWidth: 8,
                color: .red
            )
            let mosaic = AnnotationItem.mosaic(
                points: [CGPoint(x: 0, y: 16), CGPoint(x: 64, y: 16)],
                brushWidth: 16,
                blockSize: 16
            )
            let unsafeCache = try require(
                AnnotationRenderer.makePixelatedImage(from: base, blockSize: 16, scaleFactor: 1.0)
            )
            let rendered = try require(
                AnnotationRenderer.renderCroppedImage(
                    baseImage: base, viewSize: viewSize, scaleFactor: 1.0,
                    selectionRect: CGRect(origin: .zero, size: viewSize),
                    annotations: [solid, mosaic],
                    pixelatedCache: [16: unsafeCache],
                    includeAnnotations: true
                )
            )
            let solidPixel = readPixelRGBA(from: rendered, x: 4, yTop: 12)
            expect(solidPixel.r > 200 && solidPixel.g < 30 && solidPixel.b < 30,
                   "Solid mask must remain the exact final top layer")
            // The first 16x16 mosaic block contains 8 solid-covered columns and 8 original
            // black columns. Its visible half must average the known cover colour, not the
            // hidden black source; with the old cache the red channel is at most ~22.
            let boundaryPixel = readPixelRGBA(from: rendered, x: 12, yTop: 12)
            expect(boundaryPixel.r > 80,
                   "Cross-boundary mosaic block must not be sampled from hidden original pixels (r=\(boundaryPixel.r))")
        }

        r.register(.unit, "AnnotationItem: hit-test, exact hover handles & drag translation across all shapes") {
            let rectItem = AnnotationItem.rectangle(rect: CGRect(x: 100, y: 100, width: 120, height: 80), color: .red, lineWidth: 3)
            expect(rectItem.hitTest(point: CGPoint(x: 100, y: 140)), "Rectangle edge must hit-test true")
            expect(!rectItem.hitTest(point: CGPoint(x: 160, y: 140)), "Hollow rectangle interior must hit-test false")
            expectEqual(rectItem.hoverHandles().count, 4, "Rectangle must expose 4 corner handles")
            expectEqual(rectItem.translated(by: 25, dy: -15).boundingRect(), CGRect(x: 125, y: 85, width: 120, height: 80))

            let ellipseItem = AnnotationItem.ellipse(rect: CGRect(x: 200, y: 200, width: 100, height: 60), color: .red, lineWidth: 3)
            expect(ellipseItem.hitTest(point: CGPoint(x: 250, y: 260)), "Ellipse perimeter must hit-test true")
            expect(!ellipseItem.hitTest(point: CGPoint(x: 250, y: 230)), "Hollow ellipse interior must hit-test false")
            expectEqual(ellipseItem.hoverHandles().count, 4, "Ellipse must expose 4 cardinal handles")

            // Wide flat eccentric ellipse interior must never falsely hit-test.
            let flatEllipse = AnnotationItem.ellipse(rect: CGRect(x: 0, y: 0, width: 400, height: 30), color: .red, lineWidth: 3)
            expect(!flatEllipse.hitTest(point: CGPoint(x: 200, y: 15)), "Flat ellipse center must hit-test false")
            expect(!flatEllipse.hitTest(point: CGPoint(x: 60, y: 15)), "Flat ellipse interior must hit-test false")
            expect(flatEllipse.hitTest(point: CGPoint(x: 200, y: 30)), "Flat ellipse top edge must hit-test true")

            let arrowItem = AnnotationItem.arrow(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 110, y: 110), color: .red, lineWidth: 3)
            expect(arrowItem.hitTest(point: CGPoint(x: 60, y: 60)), "Arrow shaft midpoint must hit-test true")
            expect(!arrowItem.hitTest(point: CGPoint(x: 10, y: 110)), "Point far from arrow must hit-test false")
            expectEqual(arrowItem.hoverHandles().count, 2, "Arrow must expose start and end handles")
            if case .arrow(let s, let e, _, _) = arrowItem.translated(by: 10, dy: 20) {
                expectEqual(s, CGPoint(x: 20, y: 30))
                expectEqual(e, CGPoint(x: 120, y: 130))
            } else {
                expect(false, "Translated arrow must remain .arrow")
            }

            // 1-point, 2-point (distinct endpoints, no duplicate handle), and 3+-point stroke handles.
            let solid1 = AnnotationItem.solidMask(points: [CGPoint(x: 40, y: 60)], brushWidth: 24, color: .blue)
            expectEqual(solid1.hoverHandles(), [CGPoint(x: 40, y: 60)], "1-point stroke must expose 1 handle")
            expect(solid1.hitTest(point: CGPoint(x: 45, y: 60)), "1-point solidMask must hit-test within brush radius")

            let solid2 = AnnotationItem.solidMask(points: [CGPoint(x: 40, y: 60), CGPoint(x: 120, y: 60)], brushWidth: 24, color: .blue)
            expectEqual(solid2.hoverHandles(), [CGPoint(x: 40, y: 60), CGPoint(x: 120, y: 60)], "2-point stroke must expose exact 2 distinct handles")
            expect(solid2.hitTest(point: CGPoint(x: 80, y: 60)), "2-point solidMask midpoint must hit-test true")

            let brush3 = AnnotationItem.brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 10), CGPoint(x: 100, y: 0)], color: .black, lineWidth: 4)
            expectEqual(brush3.hoverHandles(), [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 10), CGPoint(x: 100, y: 0)], "3-point brush must expose start, middle, end handles")

            let textItem = AnnotationItem.text(origin: CGPoint(x: 50, y: 50), text: "拖动文字测试", color: .red, fontSize: 18)
            let tb = textItem.boundingRect()
            expect(textItem.hitTest(point: CGPoint(x: tb.midX, y: tb.midY)), "Text center must hit-test true")
            expectEqual(textItem.hoverHandles().count, 4, "Text must expose 4 corner handles")
            let movedText = textItem.translated(by: -10, dy: 30)
            expectClose(movedText.boundingRect().minX, tb.minX - 10, accuracy: 0.5)
            expectClose(movedText.boundingRect().minY, tb.minY + 30, accuracy: 0.5)
        }
    }
}
