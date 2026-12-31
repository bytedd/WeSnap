import Cocoa

enum PerformanceBenchmarks {
    private static func medianMs(iterations: Int = 5, warmup: Int = 1, _ block: () -> Void) -> Double {
        for _ in 0..<warmup { block() }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let t0 = CFAbsoluteTimeGetCurrent()
            block()
            samples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.perf, "Benchmark: 4K Retina 1000-pt render, zero-copy crop, 120Hz hit-test, OCR filter & GIF export") {
            let img4K = makeCanvas(width: 3840, height: 2160, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(CGRect(x: 500, y: 500, width: 1000, height: 800))
            }

            var cache: [Int: CGImage] = [:]
            for sz in AnnotationStyle.mosaicSizes {
                if let pix = AnnotationRenderer.makePixelatedImage(from: img4K, blockSize: sz, scaleFactor: 2.0) {
                    cache[Int(sz.rounded())] = pix
                }
            }

            let heavyPts: [CGPoint] = (0..<1000).map { (i: Int) -> CGPoint in
                let x = 200.0 + CGFloat(i) * 0.8
                let y = 200.0 + sin(CGFloat(i) * 0.1) * 120.0
                return CGPoint(x: x, y: y)
            }
            let items: [AnnotationItem] = [
                .brush(points: heavyPts, color: .red, lineWidth: 4),
                .mosaic(points: Array(heavyPts.prefix(300)), brushWidth: 24, blockSize: 16)
            ]

            let renderMedian = medianMs {
                _ = AnnotationRenderer.renderCroppedImage(
                    baseImage: img4K, viewSize: CGSize(width: 1920, height: 1080), scaleFactor: 2.0,
                    selectionRect: CGRect(x: 150, y: 100, width: 900, height: 600),
                    annotations: items, pixelatedCache: cache, includeAnnotations: true
                )
            }

            let cleanCropMedian = medianMs {
                _ = AnnotationRenderer.renderCroppedImage(
                    baseImage: img4K, viewSize: CGSize(width: 1920, height: 1080), scaleFactor: 2.0,
                    selectionRect: CGRect(x: 150, y: 100, width: 900, height: 600),
                    annotations: [], pixelatedCache: [:], includeAnnotations: false
                )
            }

            // Benchmark real CaptureOverlayView.hitTestAnnotation across 26 mixed annotations x 1000 frames.
            let captured = CapturedScreen(
                screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                displayID: 0, cgImage: img4K, scaleFactor: 2.0, windowRects: []
            )
            let overlay = CaptureOverlayView(captured: captured, initialMouseLocation: .zero)
            defer { overlay.releaseHeavyResources() }
            var mixed: [AnnotationItem] = []
            for i in 0..<10 {
                mixed.append(.rectangle(rect: CGRect(x: 50 + i * 40, y: 50 + i * 20, width: 120, height: 80), color: .red, lineWidth: 3))
            }
            for i in 0..<5 {
                mixed.append(.ellipse(rect: CGRect(x: 200 + i * 50, y: 150 + i * 20, width: 100, height: 60), color: .systemBlue, lineWidth: 3))
                mixed.append(.arrow(start: CGPoint(x: 80 + i * 60, y: 300), end: CGPoint(x: 220 + i * 60, y: 420), color: .red, lineWidth: 4))
                mixed.append(.text(origin: CGPoint(x: 100 + i * 80, y: 500 + i * 20), text: "标注文字测试 Line \(i)", color: .red, fontSize: 22))
            }
            mixed.append(.brush(points: heavyPts, color: .systemGreen, lineWidth: 4))
            overlay.setAnnotationsForTesting(mixed)

            let hitTestMedian = medianMs {
                for step in 0..<1000 {
                    let pt = CGPoint(x: CGFloat(step % 900), y: CGFloat((step * 7) % 600))
                    _ = overlay.hitTestAnnotation(at: pt)
                }
            }

            // Benchmark OCR spatial filter across 100 lines.
            let manyLines = (0..<100).map { i in
                makeOCRLine("LineNumber_\(i)_WeSnapOCR", x: 0.25, y: CGFloat(i) * 0.009, totalWidth: 0.40, height: 0.007)
            }
            let crop = CGRect(x: 0.20, y: 0.20, width: 0.50, height: 0.60)
            let filterMedian = medianMs {
                _ = OCRTextSelectionHelper.filterLines(manyLines, toNormalizedCrop: crop)
            }

            let gifExportMedian = runGIFBalancedBenchmark()

            print(String(
                format: "  [PERF] 4K-1000pt render: %.2f ms | 4K clean crop: %.3f ms | 1000x hitTestAnnotation: %.2f ms | 100-line OCR filter: %.3f ms | 10f-320x240 GIF balanced: %.2f ms",
                renderMedian, cleanCropMedian, hitTestMedian, filterMedian, gifExportMedian
            ))
            expect(renderMedian > 0 && renderMedian < 500, "4K render should remain well below 500 ms (got \(renderMedian) ms)")
            expect(cleanCropMedian >= 0 && cleanCropMedian < 25, "4K clean crop should remain near zero-copy (got \(cleanCropMedian) ms)")
            expect(hitTestMedian > 0 && hitTestMedian < 100, "1000x hitTestAnnotation should remain well below 100 ms (got \(hitTestMedian) ms)")
            expect(filterMedian >= 0 && filterMedian < 20, "100-line OCR filter should remain well below 20 ms (got \(filterMedian) ms)")
            expect(gifExportMedian > 0 && gifExportMedian < 2000, "10-frame GIF balanced export should remain fast (got \(gifExportMedian) ms)")
        }
    }

    private static func runGIFBalancedBenchmark() -> Double {
        let gifW = 320
        let gifH = 240
        let gifFrames: [CGImage] = (0..<10).map { idx in
            makeCanvas(width: gifW, height: gifH, fill: .white) { ctx in
                ctx.setFillColor(NSColor(srgbRed: 0.16, green: 0.67, blue: CGFloat(idx) * 0.09, alpha: 1.0).cgColor)
                ctx.fill(CGRect(x: 20 + idx * 24, y: 40, width: 60, height: 120))
            }
        }
        return medianMs(iterations: 3, warmup: 1) {
            let enc = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: 10.0)
            defer { enc.clear() }
            for frame in gifFrames {
                enc.append(cgImage: frame)
            }
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wesnap_perf_\(UUID().uuidString).gif")
            defer { try? FileManager.default.removeItem(at: tmpURL) }
            _ = enc.writeGIF(to: tmpURL, preset: .balanced)
        }
    }
}
