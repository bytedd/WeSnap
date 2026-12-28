import Cocoa
import Vision

enum OCRLogicTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "OCREngine.sortLinesInReadingOrder: strict weak ordering & exact top-to-bottom left-to-right order") {
            let staircase: [OCRRecognizedLine] = [
                OCRRecognizedLine(text: "Row1-Right", boundingBox: CGRect(x: 0.80, y: 0.50, width: 0.10, height: 0.04), charBoxes: []),
                OCRRecognizedLine(text: "Row1-Mid", boundingBox: CGRect(x: 0.50, y: 0.48, width: 0.10, height: 0.04), charBoxes: []),
                OCRRecognizedLine(text: "Row2-Left", boundingBox: CGRect(x: 0.10, y: 0.46, width: 0.10, height: 0.04), charBoxes: []),
                OCRRecognizedLine(text: "Row3-Bottom", boundingBox: CGRect(x: 0.10, y: 0.20, width: 0.10, height: 0.04), charBoxes: [])
            ]
            let sorted = OCREngine.sortLinesInReadingOrder(staircase)
            expectEqual(sorted.map(\.text), ["Row1-Mid", "Row1-Right", "Row2-Left", "Row3-Bottom"], "Two-phase reading order must bucket same-row items left-to-right and preserve top-to-bottom rows")

            // Empty & single-element safety
            expectEqual(OCREngine.sortLinesInReadingOrder([]).count, 0)
            let single = [OCRRecognizedLine(text: "Only", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.04), charBoxes: [])]
            expectEqual(OCREngine.sortLinesInReadingOrder(single).map(\.text), ["Only"])
        }

        r.register(.unit, "OCREngine.formatLayoutPreserving: indent, columns, paragraphs, caps & empty safety") {
            expectEqual(OCREngine.formatLayoutPreserving([]), "")
            expectEqual(OCREngine.formatLayoutPreserving([OCRTextBox(text: "   \n\t ", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.04))]), "")

            let boxes: [OCRTextBox] = [
                OCRTextBox(text: "name: Build", boundingBox: CGRect(x: 0.05, y: 0.85, width: 0.22, height: 0.04)),
                OCRTextBox(text: "run: ./build.sh", boundingBox: CGRect(x: 0.13, y: 0.79, width: 0.30, height: 0.04)),
                OCRTextBox(text: "Version", boundingBox: CGRect(x: 0.05, y: 0.62, width: 0.14, height: 0.04)),
                OCRTextBox(text: "1.0.0", boundingBox: CGRect(x: 0.30, y: 0.62, width: 0.10, height: 0.04))
            ]
            let lines = OCREngine.formatLayoutPreserving(boxes).components(separatedBy: "\n")
            expectEqual(lines.count, 4, "Should preserve blank paragraph line between blocks")
            expectEqual(lines[0], "name: Build")
            expect(lines[1].hasPrefix("  ") && lines[1].contains("run: ./build.sh"), "Line 2 must preserve leading indent")
            expectEqual(lines[2], "", "Line 3 must be paragraph blank line")
            expect(lines[3].contains("Version") && lines[3].contains("1.0.0") && lines[3].contains("  "), "Same-line columns must preserve spacing")

            // Extreme indent & column spacing must clamp to upper bounds (<= 24 indent spaces, <= 12 gap spaces).
            let wideBoxes: [OCRTextBox] = [
                OCRTextBox(text: "A", boundingBox: CGRect(x: 0.01, y: 0.80, width: 0.01, height: 0.03)),
                OCRTextBox(text: "B", boundingBox: CGRect(x: 0.90, y: 0.80, width: 0.01, height: 0.03)),
                OCRTextBox(text: "Deep", boundingBox: CGRect(x: 0.90, y: 0.75, width: 0.04, height: 0.03))
            ]
            let wideLines = OCREngine.formatLayoutPreserving(wideBoxes).components(separatedBy: "\n")
            expectEqual(wideLines.count, 2)
            expectEqual(wideLines[0], "A" + String(repeating: " ", count: 12) + "B", "Column gap must clamp at 12 spaces")
            expectEqual(wideLines[1], String(repeating: " ", count: 24) + "Deep", "Leading indent must clamp at 24 spaces")
        }

        r.register(.unit, "OCRTextSelectionHelper: hover hit-test, single/multi-line & reverse drag selection") {
            let lines = [
                makeOCRLine("Hello World", x: 0.10, y: 0.70, charWidth: 0.04, height: 0.05),
                makeOCRLine("你好WeSnap", x: 0.10, y: 0.50, charWidth: 0.04, height: 0.05)
            ]

            expectEqual(OCRTextSelectionHelper.hitTestLine(at: CGPoint(x: 0.15, y: 0.72), in: lines), 0)
            expectEqual(OCRTextSelectionHelper.hitTestLine(at: CGPoint(x: 0.15, y: 0.52), in: lines), 1)
            expect(OCRTextSelectionHelper.hitTestLine(at: CGPoint(x: 0.90, y: 0.10), in: lines) == nil, "Empty area hover must return nil")

            let single = OCRTextSelectionHelper.selection(in: lines, from: CGPoint(x: 0.12, y: 0.72), to: CGPoint(x: 0.28, y: 0.72))
            expectEqual(single.text, "Hello")
            expectEqual(single.rects.count, 1)

            let multi = OCRTextSelectionHelper.selection(in: lines, from: CGPoint(x: 0.36, y: 0.72), to: CGPoint(x: 0.16, y: 0.52))
            expectEqual(multi.text, "World\n你好")
            expectEqual(multi.rects.count, 2)

            let rev = OCRTextSelectionHelper.selection(in: lines, from: CGPoint(x: 0.16, y: 0.52), to: CGPoint(x: 0.36, y: 0.72))
            expectEqual(rev.text, multi.text, "Reverse drag selection must match forward reading order")

            let emptySel = OCRTextSelectionHelper.selection(in: [], from: .zero, to: CGPoint(x: 1, y: 1))
            expectEqual(emptySel.text, "")
            expectEqual(emptySel.rects.count, 0)

            // Separate Vision boxes on one visual row must join with a space, matching the side panel layout.
            let sameRowFragments = [
                makeOCRLine("Left", x: 0.10, y: 0.70, totalWidth: 0.08, height: 0.05),
                makeOCRLine("Right", x: 0.30, y: 0.70, totalWidth: 0.10, height: 0.05)
            ]
            let rowSelection = OCRTextSelectionHelper.selection(
                in: sameRowFragments,
                from: CGPoint(x: 0.10, y: 0.72),
                to: CGPoint(x: 0.40, y: 0.72)
            )
            expectEqual(rowSelection.text, "Left Right", "Same visual row must copy with a space, not a line break")

            // Status counts exclude artificial indentation / column whitespace.
            expectEqual(OCREngine.nonWhitespaceCharacterCount(in: "    你好   A\n  B"), 4)
        }

        r.register(.unit, "OCRTextSelectionHelper: sanitizedCharBox degenerate inputs & remapRect [0,1] clamp") {
            let lineBox = CGRect(x: 0.10, y: 0.25, width: 0.40, height: 0.03)

            // Degenerate Vision rect shooting to y = 1.0
            let corruptBox = CGRect(x: 0.20, y: 0.25, width: 0.02, height: 0.75)
            let sanitized = OCRTextSelectionHelper.sanitizedCharBox(corruptBox, fallbackX: 0.20, fallbackW: 0.02, lineBox: lineBox)
            expectClose(sanitized.minY, lineBox.minY, accuracy: 1e-4)
            expectClose(sanitized.height, lineBox.height, accuracy: 1e-4)

            // NaN / Infinity / null / empty raw boxes must safely fall back inside lineBox
            for badBox: CGRect? in [nil, .null, .zero, .infinite, CGRect(x: CGFloat.nan, y: 0.25, width: 0.05, height: 0.03)] {
                let s = OCRTextSelectionHelper.sanitizedCharBox(badBox, fallbackX: 0.22, fallbackW: 0.04, lineBox: lineBox)
                expect(s.minX >= lineBox.minX - 1e-5 && s.maxX <= lineBox.maxX + 1e-5, "Fallback char box must stay inside lineBox X bounds")
                expectClose(s.minY, lineBox.minY, accuracy: 1e-4)
                expectClose(s.height, lineBox.height, accuracy: 1e-4)
            }

            let corruptedLine = OCRRecognizedLine(
                text: "A B",
                boundingBox: lineBox,
                charBoxes: [
                    OCRCharBox(character: "A", boundingBox: CGRect(x: 0.10, y: 0.25, width: 0.10, height: 0.03)),
                    OCRCharBox(character: " ", boundingBox: corruptBox),
                    OCRCharBox(character: "B", boundingBox: CGRect(x: 0.30, y: 0.25, width: 0.10, height: 0.03))
                ]
            )
            let clampedSel = OCRTextSelectionHelper.selection(in: [corruptedLine], from: CGPoint(x: 0.12, y: 0.26), to: CGPoint(x: 0.35, y: 0.26))
            expectEqual(clampedSel.rects.count, 1)
            expectClose(clampedSel.rects[0].maxY, lineBox.maxY, accuracy: 1e-4, "Highlight rect must never shoot vertically above lineBox")

            let remapped = OCRTextSelectionHelper.remapRect(
                CGRect(x: 0.95, y: 0.95, width: 0.10, height: 0.10),
                toNormalizedCrop: CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5)
            )
            expect(remapped.maxX <= 1.0 + 1e-6 && remapped.maxY <= 1.0 + 1e-6, "remapRect must never overflow past 1.0")
            expect(remapped.minX >= 0 && remapped.minY >= 0, "remapRect must stay >= 0")
        }

        r.register(.unit, "OCRTextSelectionHelper.filterLines: lazy preservation, partial trimming & edge crops") {
            let fullScreenLines: [OCRRecognizedLine] = [
                makeOCRLine("OutsideTop", x: 0.10, y: 0.90, totalWidth: 0.30, height: 0.04),
                makeOCRLine("InsideHello", x: 0.25, y: 0.60, totalWidth: 0.25, height: 0.05),
                makeOCRLine("ABCDEF", x: 0.10, y: 0.35, totalWidth: 0.30, height: 0.05),
                makeOCRLine("   ", x: 0.10, y: 0.30, totalWidth: 0.30, height: 0.05),
                makeOCRLine("OutsideBottom", x: 0.10, y: 0.05, totalWidth: 0.30, height: 0.04)
            ]

            let crop = CGRect(x: 0.20, y: 0.20, width: 0.50, height: 0.60)
            let filtered = OCRTextSelectionHelper.filterLines(fullScreenLines, toNormalizedCrop: crop)
            try requireTrue(filtered.count == 2, "filterLines must keep 1 full + 1 partial non-blank line (got \(filtered.count))")

            expectEqual(filtered[0].text, "InsideHello")
            expect(!filtered[0].hasMaterializedCharBoxes, "Full-inside remapped line must keep charBoxes lazy until accessed")
            expectClose(filtered[0].boundingBox.minX, 0.10, accuracy: 0.002)
            expectClose(filtered[0].boundingBox.minY, 0.40 / 0.60, accuracy: 0.002)

            let cbs = filtered[0].charBoxes
            expectEqual(cbs.count, "InsideHello".count)
            expect(filtered[0].hasMaterializedCharBoxes, "Lazy charBoxes must materialize on first access")
            expectClose(cbs[0].boundingBox.minX, 0.10, accuracy: 0.002)

            expectEqual(filtered[1].text, "CDEF", "Partially clipped line must trim outside chars cleanly")

            // Tiny/zero crop returns empty safely.
            expectEqual(OCRTextSelectionHelper.filterLines(fullScreenLines, toNormalizedCrop: CGRect(x: 0.5, y: 0.5, width: 0.0001, height: 0.0001)).count, 0)
        }

        r.register(.unit, "OCRRequestToken: cooperative cancellation & cancel-before-attach semantics") {
            let token = OCRRequestToken()
            expect(!token.isCancelled, "Fresh token must not be cancelled")
            token.cancel()
            expect(token.isCancelled, "Cancelled token must report isCancelled == true")

            // Attaching a request to an already-cancelled token must not crash and must immediately cancel it.
            let preCancelled = OCRRequestToken()
            preCancelled.cancel()
            let req = VNRecognizeTextRequest()
            preCancelled.attach(req)
            expect(preCancelled.isCancelled, "Token must remain cancelled after attach")

            // Tiny 2x2 image completes synchronously-safe with empty string and no Vision error.
            let tiny = makeCanvas(width: 2, height: 2, fill: .black)
            var tinyResult: Result<String, Error>?
            OCREngine.shared.recognizeText(in: tiny) { res in
                tinyResult = res
            }
            expectEventually(timeout: 1.0, "Tiny 2x2 OCR must return empty string cleanly") {
                tinyResult != nil
            }
            if case .success(let text) = tinyResult {
                expectEqual(text, "")
            } else {
                expect(false, "Tiny 2x2 OCR must succeed with empty string")
            }

            // Cancelled token on tiny image must suppress callback delivery.
            let cancelledToken = OCRRequestToken()
            cancelledToken.cancel()
            var callbackFired = false
            OCREngine.shared.recognizeText(in: tiny, token: cancelledToken) { _ in
                callbackFired = true
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.03))
            expect(!callbackFired, "Pre-cancelled OCRRequestToken must suppress completion callback")
        }
    }
}
