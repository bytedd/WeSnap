import Cocoa
import Carbon.HIToolbox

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

            // 3a. A single-axis handle must not change the untouched dimension; crossing the
            // opposite edge clamps at the minimum width while keeping the fixed edge anchored.
            let rightOnly = CaptureOverlayGeometry.resizedRect(from: orig, handle: .right, to: CGPoint(x: 650, y: 350), bounds: bounds)
            expectEqual(rightOnly, CGRect(x: 200, y: 200, width: 450, height: 200))
            let crossedRight = CaptureOverlayGeometry.resizedRect(from: orig, handle: .right, to: CGPoint(x: 195, y: 300), bounds: bounds)
            expectEqual(crossedRight, CGRect(x: 200, y: 200, width: 12, height: 200))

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

            // 4a. A diagonal brush stroke is split into small bounding rectangles instead of
            // one selection-sized rectangle; all stroke points remain covered and in-bounds.
            let diagonal: [AnnotationItem] = [
                .solidMask(points: [CGPoint(x: 110, y: 120), CGPoint(x: 290, y: 180)],
                           brushWidth: 20, color: NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
            ]
            let diagonalPieces = CaptureOverlayGeometry.buildRecordingMaskRegions(
                from: diagonal, selectionRect: sel, solidMosaicMode: false
            )
            expect(diagonalPieces.count > 1, "Diagonal mask must be split into multiple regions")
            var maxPieceWidth: CGFloat = 0
            var maxPieceHeight: CGFloat = 0
            var viewPieces: [CGRect] = []
            for piece in diagonalPieces {
                let n = piece.rectNormalized
                expect(n.minX >= -0.001 && n.minY >= -0.001 && n.maxX <= 1.001 && n.maxY <= 1.001,
                       "Split mask rectangles must stay inside the selection")
                maxPieceWidth = max(maxPieceWidth, n.width)
                maxPieceHeight = max(maxPieceHeight, n.height)
                viewPieces.append(CGRect(
                    x: sel.minX + n.minX * sel.width,
                    y: sel.minY + n.minY * sel.height,
                    width: n.width * sel.width,
                    height: n.height * sel.height
                ))
            }
            expect(maxPieceWidth < 0.5 && maxPieceHeight < 0.5,
                   "Split diagonal pieces must be far smaller than the whole selection")
            for sample in [CGPoint(x: 110, y: 120), CGPoint(x: 200, y: 150), CGPoint(x: 290, y: 180)] {
                expect(viewPieces.contains(where: { $0.contains(sample) }),
                       "Every point of the original brush stroke must remain masked")
            }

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
            let toolbarFrame = NSRect(x: 10, y: 340, width: 875, height: 50)
            let ocrAvoidingToolbar = CaptureOverlayGeometry.ocrSidePanelFrame(
                beside: CGRect(x: 500, y: 400, width: 300, height: 100),
                bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                avoiding: [toolbarFrame]
            )
            expect(!ocrAvoidingToolbar.intersects(toolbarFrame),
                   "OCR side panel must not cover toolbar controls when avoidable")
        }

        r.register(.integration, "CaptureOverlayText: editor stays inside selection, soft wraps become durable newlines & empty gestures are rejected") {
            let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
            let nearBottomRight = CaptureOverlayGeometry.textEditorFrame(
                at: CGPoint(x: 295, y: 102), selectionRect: selection,
                bounds: CGRect(x: 0, y: 0, width: 1000, height: 700), fontSize: 22
            )
            expect(nearBottomRight.minX >= selection.minX && nearBottomRight.minY >= selection.minY,
                   "Editor origin (and committed text origin) must stay inside the selection")
            expect(nearBottomRight.maxX <= selection.maxX && nearBottomRight.maxY <= selection.maxY,
                   "Editor frame must not extend outside the selection")

            let narrow = CaptureOverlayGeometry.textEditorFrame(
                at: CGPoint(x: 250, y: 150), selectionRect: CGRect(x: 100, y: 100, width: 20, height: 80),
                bounds: CGRect(x: 0, y: 0, width: 1000, height: 700), fontSize: 22
            )
            expect(narrow.minX >= 100 && narrow.maxX <= 120,
                   "Even a narrow selection must contain the editor horizontally")

            let short = CaptureOverlayGeometry.textEditorFrame(
                at: CGPoint(x: 150, y: 104), selectionRect: CGRect(x: 100, y: 100, width: 100, height: 8),
                bounds: CGRect(x: 0, y: 0, width: 1000, height: 700), fontSize: 22
            )
            expect(short.minY >= 100 && short.maxY <= 108 && short.height > 0,
                   "A selection shorter than the default editor height must clip the editor instead of overflowing")

            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 240))
            tv.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
            tv.isHorizontallyResizable = false
            tv.textContainer?.widthTracksTextView = true
            tv.textContainer?.containerSize = NSSize(width: 120, height: CGFloat.greatestFiniteMagnitude)
            tv.string = "这是一段超过编辑框宽度、必须自动折行保存的标注文字 long wrapping text"
            if let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
            let wrapped = CaptureOverlayGeometry.wrappedTextForStorage(from: tv)
            expect(wrapped.contains("\n"), "Visual soft wraps must become explicit newlines before commit")
            expectEqual(wrapped.replacingOccurrences(of: "\n", with: ""),
                        tv.string.replacingOccurrences(of: "\n", with: ""),
                        "Converting wraps must not drop any typed characters")
            let item = AnnotationItem.text(origin: .zero, text: wrapped, color: .red, fontSize: 22)
            expect(item.boundingRect().height > 30,
                   "Committed wrapped text must measure as multiple lines")

            expect(!AnnotationItem.arrow(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 10, y: 10),
                                         color: .red, lineWidth: 2).isMeaningful,
                   "Zero-length arrow must not be committed")
            expect(!AnnotationItem.rectangle(rect: CGRect(x: 10, y: 10, width: 0, height: 20),
                                             color: .red, lineWidth: 2).isMeaningful,
                   "Zero-width rectangle must not be committed")
            expect(!AnnotationItem.ellipse(rect: CGRect(x: 10, y: 10, width: 1, height: 1),
                                           color: .red, lineWidth: 2).isMeaningful,
                   "Sub-visible ellipse must not be committed")
            expect(AnnotationItem.mosaic(points: [CGPoint(x: 10, y: 10)], brushWidth: 16, blockSize: 10).isMeaningful,
                   "Single-click mosaic dot is a real privacy mark and must remain committable")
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

            // Hit-testing follows visual layering: a normal mark above a later
            // privacy mask must win the click instead of dragging the buried mask.
            let topRect = AnnotationItem.rectangle(rect: CGRect(x: 100, y: 100, width: 100, height: 100),
                                                   color: .red, lineWidth: 3)
            let buriedMask = AnnotationItem.solidMask(points: [CGPoint(x: 100, y: 150)],
                                                      brushWidth: 40, color: .blue)
            overlay.setAnnotationsForTesting([topRect, buriedMask])
            expectEqual(overlay.hitTestAnnotation(at: CGPoint(x: 100, y: 150)), 0,
                        "Visible ordinary annotation must be hit before a mask rendered underneath it")

            // 4. Esc vs Cmd+Esc & right-click progressive unwind
            var finishCount = 0
            overlay.onFinish = { finishCount += 1 }
            // Double-clicking while OCR is not ready must not auto-finish/copy the capture.
            overlay.toolbarDidSelectTool(.none)
            overlay.setLiveTextPendingForTesting(true)
            let earlyDoubleClick = try require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 300, y: 100), modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 2, pressure: 1.0
            ), "Failed to create early double-click event")
            overlay.mouseDown(with: earlyDoubleClick)
            expectEqual(finishCount, 0, "Pending OCR must never turn a double-click into Done")
            expect(overlay.currentSelectionRect != nil, "Pending OCR double-click must keep the selection")
            overlay.toolbarDidSelectTool(.none)
            // Right-click inside toolbar chrome must not clear selection/annotations.
            let toolbar = try require(
                overlay.subviews.compactMap({ $0 as? ToolbarView }).first,
                "Overlay must host ToolbarView"
            )
            let gapClick = try require(NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: CGPoint(x: toolbar.frame.minX + 2, y: toolbar.frame.minY + 2),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1.0
            ), "Failed to create toolbar right-click event")
            let annotationCount = overlay.currentAnnotations.count
            overlay.rightMouseDown(with: gapClick)
            expect(overlay.currentSelectionRect != nil,
                   "Right-click on toolbar chrome must not clear the selection")
            expectEqual(overlay.currentAnnotations.count, annotationCount,
                        "Right-click on toolbar chrome must not delete annotations")
            expectEqual(finishCount, 0,
                        "Right-click on toolbar chrome must not dismiss the overlay")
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

        r.register(.integration, "CaptureOverlay: Cmd+Z / Shift+Cmd+Z shortcuts, Edit menu wiring & inline text undo isolation") {
            // 1. Edit menu exposes standard Undo / Redo key equivalents routed up responder chain
            let mainMenu = AppDelegate.makeMainMenu()
            let editMenu = try require(mainMenu.item(withTitle: "编辑")?.submenu, "Main menu must contain Edit menu")
            let undoMenuItem = try require(editMenu.items.first(where: { $0.title == "撤销" }), "Edit menu must contain Undo item")
            let redoMenuItem = try require(editMenu.items.first(where: { $0.title == "重做" }), "Edit menu must contain Redo item")
            expectEqual(undoMenuItem.keyEquivalent, "z")
            expectEqual(undoMenuItem.keyEquivalentModifierMask, [.command])
            expectEqual(undoMenuItem.action, NSSelectorFromString("undo:"))
            expect(undoMenuItem.target == nil, "Undo menu item must target responder chain")
            expectEqual(redoMenuItem.keyEquivalent, "z")
            expectEqual(redoMenuItem.keyEquivalentModifierMask, [.command, .shift])
            expectEqual(redoMenuItem.action, NSSelectorFromString("redo:"))
            expect(redoMenuItem.target == nil, "Redo menu item must target responder chain")

            // 2. Overlay window intercepts Cmd+Z / Shift+Cmd+Z via performKeyEquivalent
            let img = makeCanvas(width: 800, height: 600, fill: .white)
            let captured = CapturedScreen(
                screenFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
                displayID: 0,
                cgImage: img,
                scaleFactor: 2.0,
                windowRects: []
            )
            let window = CaptureOverlayWindow(captured: captured)
            defer {
                (window.contentView as? CaptureOverlayView)?.releaseHeavyResources()
                window.contentView = nil
                window.close()
            }
            let overlay = try require(window.contentView as? CaptureOverlayView)
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            overlay.commitAnnotationForTesting(.rectangle(rect: CGRect(x: 40, y: 40, width: 60, height: 40), color: .red, lineWidth: 2))
            overlay.commitAnnotationForTesting(.arrow(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 80, y: 80), color: .blue, lineWidth: 2))
            expectEqual(overlay.currentAnnotations.count, 2)

            let zEvent = { (modifiers: NSEvent.ModifierFlags) -> NSEvent in
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: "z", charactersIgnoringModifiers: "z",
                    isARepeat: false, keyCode: UInt16(kVK_ANSI_Z)
                )!
            }

            expect(window.performKeyEquivalent(with: zEvent([.command])), "Cmd+Z must be consumed by overlay window")
            expectEqual(overlay.currentAnnotations.count, 1, "Cmd+Z must undo last added annotation like toolbar button")
            expect(overlay.canRedoAnnotations)

            expect(window.performKeyEquivalent(with: zEvent([.command, .shift])), "Shift+Cmd+Z must be consumed by overlay window")
            expectEqual(overlay.currentAnnotations.count, 2, "Shift+Cmd+Z must redo the undone annotation")
            expect(!overlay.canRedoAnnotations)

            expect(!window.performKeyEquivalent(with: zEvent([.command, .option])), "Cmd+Option+Z must not trigger annotation undo")
            expectEqual(overlay.currentAnnotations.count, 2)

            // 3. Inline text editing uses isolated text undo stack without touching canvas annotations
            overlay.beginTextEditorForTesting(at: CGPoint(x: 60, y: 60))
            let tv = try require(overlay.currentActiveTextView, "Text editor must be active")
            expect(tv.undoManager != nil, "Inline text editor must expose an UndoManager")
            tv.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            expectEqual(tv.string, "hello")

            expect(window.performKeyEquivalent(with: zEvent([.command])), "Cmd+Z during text editing must be consumed")
            expectEqual(tv.string, "", "Cmd+Z during text editing must undo typed text")
            expectEqual(overlay.currentAnnotations.count, 2, "Cmd+Z during text editing must NOT undo canvas annotations")

            expect(window.performKeyEquivalent(with: zEvent([.command, .shift])), "Shift+Cmd+Z during text editing must be consumed")
            expectEqual(tv.string, "hello", "Shift+Cmd+Z during text editing must redo typed text")

            overlay.commitActiveTextEditor()
            expect(overlay.currentActiveTextView == nil, "Committing text must close inline text editor")
            expectEqual(overlay.currentAnnotations.count, 3, "Non-empty committed text must add one text annotation")

            expect(window.performKeyEquivalent(with: zEvent([.command])), "Cmd+Z after committing text must be consumed")
            expectEqual(overlay.currentAnnotations.count, 2, "After committing text, Cmd+Z removes the whole text annotation")
        }
    }
}
