import Cocoa

enum OverlayStateMachineTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.integration, "CaptureOverlayGeometry: 8-handle resize clamping, mask extraction, toolbar & OCR panel placement") {
            let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
            let orig = CGRect(x: 200, y: 200, width: 300, height: 200)

            // 1. Expand topRight handle
            let expanded = CaptureOverlayGeometry.resizedRect(from: orig, handle: .topRight, to: CGPoint(x: 650, y: 500), bounds: bounds)
            expectEqual(expanded, CGRect(x: 200, y: 200, width: 450, height: 300))

            // 2. Minimum 12pt clamping when dragging right handle past left edge
            let minClamped = CaptureOverlayGeometry.resizedRect(from: orig, handle: .right, to: CGPoint(x: 204, y: 300), bounds: bounds)
            expect(minClamped.width >= 12.0, "Resized width must enforce >= 12pt minimum (got \(minClamped.width))")

            // 3. Out-of-bounds drag clamps strictly within view bounds
            let outClamped = CaptureOverlayGeometry.resizedRect(from: orig, handle: .bottomLeft, to: CGPoint(x: -50, y: -30), bounds: bounds)
            expect(outClamped.minX >= 0 && outClamped.minY >= 0 && outClamped.maxX <= bounds.maxX && outClamped.maxY <= bounds.maxY)

            // 4. Extract RecordingMaskRegions from mosaic + colored solidMask annotations (clipping & BGRA order)
            let sel = CGRect(x: 100, y: 100, width: 200, height: 100)
            let items: [AnnotationItem] = [
                .rectangle(rect: CGRect(x: 120, y: 120, width: 40, height: 40), color: .red, lineWidth: 3), // ignored
                .mosaic(points: [CGPoint(x: 150, y: 150)], brushWidth: 20, blockSize: 16),
                .solidMask(points: [CGPoint(x: 250, y: 150)], brushWidth: 20, color: NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)),
                .mosaic(points: [CGPoint(x: 900, y: 600)], brushWidth: 20, blockSize: 16) // completely outside -> dropped
            ]
            let masksPixel = CaptureOverlayGeometry.buildRecordingMaskRegions(from: items, selectionRect: sel, solidMosaicMode: false)
            try requireTrue(masksPixel.count == 2, "Must extract 1 mosaic + 1 solidMask inside selection (got \(masksPixel.count))")
            expect(!masksPixel[0].isSolid, "Pixel mosaic must remain non-solid when solidMosaicMode == false")
            expect(masksPixel[1].isSolid, "solidMask must always export as solid")
            expectClose(CGFloat(masksPixel[1].solidBGRA.0), 204, accuracy: 2, "B channel must map from sRGB blue 0.8 -> 204")
            expectClose(CGFloat(masksPixel[1].solidBGRA.1), 102, accuracy: 2, "G channel must map from sRGB green 0.4 -> 102")
            expectClose(CGFloat(masksPixel[1].solidBGRA.2), 51, accuracy: 2, "R channel must map from sRGB red 0.2 -> 51")

            let masksSolid = CaptureOverlayGeometry.buildRecordingMaskRegions(from: items, selectionRect: sel, solidMosaicMode: true)
            expect(masksSolid[0].isSolid, "Mosaic must upgrade to solid when solidMosaicMode == true")

            // 5. Toolbar placement: normal below, flip above near bottom edge, stay inside bounds
            let tbSize = NSSize(width: 650, height: 50)
            let pBelow = CaptureOverlayGeometry.toolbarPlacement(selectionRect: CGRect(x: 200, y: 300, width: 400, height: 200), toolbarSize: tbSize, bounds: bounds)
            expect(pBelow.styleBarBelow && pBelow.frame.maxY <= 300, "Toolbar should place below selection when room exists")

            let pAbove = CaptureOverlayGeometry.toolbarPlacement(selectionRect: CGRect(x: 200, y: 20, width: 400, height: 200), toolbarSize: tbSize, bounds: bounds)
            expect(!pAbove.styleBarBelow && pAbove.frame.minY >= 220, "Toolbar must flip above selection near screen bottom")

            // 6. OCR side panel: right preferred, flips left near right edge, stays inside screen
            let ocrRight = CaptureOverlayGeometry.ocrSidePanelFrame(beside: CGRect(x: 50, y: 200, width: 300, height: 300), bounds: bounds)
            expect(ocrRight.minX >= 350 && ocrRight.maxX <= bounds.maxX, "OCR side panel should dock on right when room exists")

            let ocrLeft = CaptureOverlayGeometry.ocrSidePanelFrame(beside: CGRect(x: 680, y: 200, width: 300, height: 300), bounds: bounds)
            expect(ocrLeft.maxX <= 680 && ocrLeft.minX >= 0, "OCR side panel must flip to left near screen right edge")
        }

        r.register(.integration, "CaptureOverlayView: Undo/Redo invariants, annotation drag gating, tool/watermark mutual exclusion, Esc & teardown") {
            let img = makeCanvas(width: 800, height: 600, fill: .white)
            let captured = CapturedScreen(
                screenFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
                displayID: 0,
                cgImage: img,
                scaleFactor: 2.0,
                windowRects: [CGRect(x: 40, y: 40, width: 200, height: 150)]
            )
            let overlay = CaptureOverlayView(captured: captured, initialMouseLocation: CGPoint(x: 100, y: 100))
            defer { overlay.releaseHeavyResources() }

            expect(overlay.hasBackgroundContent, "Overlay must initialize with background capture content")
            expect(!overlay.hasCommittedAnnotationsContent, "Committed annotation cache must start empty")
            expect(overlay.interactiveOverlayView.hitTest(NSPoint(x: 50, y: 50)) == nil, "Interactive overlay must remain mouse-transparent")

            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))

            // 1. Interleaved Undo/Redo (.add + .move) and annotationBoundsCache sync
            let r1 = AnnotationItem.rectangle(rect: CGRect(x: 100, y: 100, width: 120, height: 80), color: .red, lineWidth: 3)
            let a1 = AnnotationItem.arrow(start: CGPoint(x: 40, y: 40), end: CGPoint(x: 100, y: 80), color: .blue, lineWidth: 3)
            overlay.commitAnnotationForTesting(r1)
            overlay.commitAnnotationForTesting(a1)
            expectEqual(overlay.currentAnnotations.count, 2)
            expectEqual(overlay.currentAnnotationBoundsCache.count, 2)
            expect(overlay.hasCommittedAnnotationsContent, "Committed annotation texture must exist after commit")

            overlay.moveAnnotationForTesting(at: 0, by: 30, dy: -20)
            expectEqual(overlay.currentAnnotations[0].boundingRect(), CGRect(x: 130, y: 80, width: 120, height: 80))
            expectEqual(overlay.currentAnnotationBoundsCache[0], CGRect(x: 130, y: 80, width: 120, height: 80), "Bounds cache must stay synchronized after move")

            // Undo move -> restores original rect & bounds cache
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations[0].boundingRect(), CGRect(x: 100, y: 100, width: 120, height: 80))
            expectEqual(overlay.currentAnnotationBoundsCache[0], CGRect(x: 100, y: 100, width: 120, height: 80), "Undo move must resync annotationBoundsCache")
            expect(overlay.canRedoAnnotations)

            // Redo move -> reapplies moved rect & bounds cache
            overlay.toolbarDidTapRedo()
            expectEqual(overlay.currentAnnotations[0].boundingRect(), CGRect(x: 130, y: 80, width: 120, height: 80))
            expectEqual(overlay.currentAnnotationBoundsCache[0], CGRect(x: 130, y: 80, width: 120, height: 80))

            // Undo move + undo arrow -> only r1 remains; committing new item must clear redoStack
            overlay.toolbarDidTapUndo()
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations.count, 1)
            expectEqual(overlay.currentAnnotationBoundsCache.count, 1)
            overlay.commitAnnotationForTesting(.ellipse(rect: CGRect(x: 50, y: 50, width: 40, height: 40), color: .green, lineWidth: 3))
            expect(!overlay.canRedoAnnotations, "Committing a new annotation must clear redoStack")

            // 2. Drag toggle SSOT gates hitTestAnnotation
            let edgePt = CGPoint(x: 100, y: 140)
            overlay.toolbarDidToggleAnnotationDrag(true)
            expect(AppSettings.shared.isAnnotationDragEnabled)
            expectEqual(overlay.hitTestAnnotation(at: edgePt), 0)

            overlay.toolbarDidToggleAnnotationDrag(false)
            expect(!AppSettings.shared.isAnnotationDragEnabled)
            expect(overlay.hitTestAnnotation(at: edgePt) == nil, "Disabled drag mode must block annotation hit-testing")

            overlay.toolbarDidToggleAnnotationDrag(true)
            expectEqual(overlay.hitTestAnnotation(at: edgePt), 0)

            // 3. No valid configured watermark must disable the button and block the delegate.
            AppSettings.shared.watermarkConfig = .default
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            let watermarkButton = try require(findView(in: overlay, identifier: "toolbar.watermarkEdit") as? NSButton)
            expect(!watermarkButton.isEnabled, "All formats disabled: watermark button must be disabled")
            watermarkButton.performClick(nil)
            overlay.toolbarDidToggleWatermarkEdit(true)
            expect(!overlay.isWatermarkEditActive)
            expect(!overlay.hasWatermarkContent, "Disabled watermark must never render a placeholder")

            var invalidWatermark = WatermarkConfig.default
            invalidWatermark.enabledForScreenshot = true
            invalidWatermark.kind = .image
            invalidWatermark.imagePath = ""
            AppSettings.shared.watermarkConfig = invalidWatermark
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            expect(!watermarkButton.isEnabled, "An image watermark without an image is not editable")
            overlay.toolbarDidToggleWatermarkEdit(true)
            expect(!overlay.isWatermarkEditActive)
            expect(!overlay.hasWatermarkContent)

            // Tool selection <-> Watermark edit mutual exclusion with a real enabled watermark.
            var validWatermark = WatermarkConfig.default
            validWatermark.enabledForScreenshot = true
            validWatermark.text = "WeSnap test"
            AppSettings.shared.watermarkConfig = validWatermark
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            expect(watermarkButton.isEnabled, "A valid enabled watermark must enable editing")
            expect(overlay.hasWatermarkContent, "A valid enabled screenshot watermark must render")
            overlay.toolbarDidSelectTool(.rectangle)
            expectEqual(overlay.currentActiveTool, .rectangle)
            watermarkButton.performClick(nil)
            expect(overlay.isWatermarkEditActive)
            expectEqual(overlay.currentActiveTool, .none, "Enabling watermark edit must deactivate active annotation tool")

            overlay.toolbarDidSelectTool(.brush)
            expectEqual(overlay.currentActiveTool, .brush)
            expect(!overlay.isWatermarkEditActive, "Selecting an annotation tool must turn off watermark edit mode")

            AppSettings.shared.watermarkConfig = .default
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            expect(!watermarkButton.isEnabled, "Disabling all watermark formats must reset the edit control")
            expect(!overlay.hasWatermarkContent, "Disabling the watermark must clear the previous raster")

            // 4. Esc vs Cmd+Esc & right-click progressive unwind
            var finishCount = 0
            overlay.onFinish = { finishCount += 1 }
            if let cmdEsc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                overlay.keyDown(with: cmdEsc)
                expectEqual(finishCount, 0, "Modified Cmd+Esc must not exit overlay")
            }
            if let plainEsc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                overlay.keyDown(with: plainEsc)
                expectEqual(finishCount, 1, "Unmodified Esc must exit overlay")
            }
            overlay.cancelOperation(nil)
            expectEqual(finishCount, 2, "Direct cancelOperation must exit overlay")

            // Right-click with active selection clears selection & annotations first (without exiting); second right-click exits.
            if let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1.0) {
                overlay.rightMouseDown(with: rightClick)
                expect(overlay.currentSelectionRect == nil, "First right-click must clear active selection")
                expectEqual(overlay.currentAnnotations.count, 0, "Clearing selection via right-click must clear annotations")
                expectEqual(finishCount, 2, "Clearing selection via right-click must not dismiss overlay yet")

                overlay.rightMouseDown(with: rightClick)
                expectEqual(finishCount, 3, "Right-click with no selection must dismiss overlay")
            }

            // 5. Resource teardown releases GPU textures cleanly
            overlay.releaseHeavyResources()
            expect(!overlay.hasBackgroundContent, "releaseHeavyResources must clear backgroundLayer contents")
            expect(!overlay.hasCommittedAnnotationsContent, "releaseHeavyResources must clear committedAnnotationsLayer contents")
            expect(!overlay.hasWatermarkContent, "releaseHeavyResources must clear watermarkLayer contents")
        }
    }
}
