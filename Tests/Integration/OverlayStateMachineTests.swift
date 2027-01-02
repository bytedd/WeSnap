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
            let compactBounds = CGRect(x: 0, y: 0, width: 1000, height: 480)
            let tallToolbarSize = NSSize(width: 650, height: 246)
            let pInside = CaptureOverlayGeometry.toolbarPlacement(
                selectionRect: CGRect(x: 100, y: 230, width: 800, height: 200),
                toolbarSize: tallToolbarSize, bounds: compactBounds
            )
            expect(compactBounds.contains(pInside.frame), "Expanded emoji palette must stay on screen")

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

        r.register(.integration, "Capture completion: double-click and Return switches are independent; editors retain Return") {
            let settings = AppSettings.shared
            expect(settings.doubleClickCompletesCapture && settings.returnCompletesCapture, "Both shortcuts default ON")
            let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
            let selection = CGRect(x: 100, y: 200, width: 400, height: 250)
            let blank = CGPoint(x: 300, y: 350)
            @MainActor
            func makeOverlay() -> CaptureOverlayView {
                let overlay = CaptureOverlayView(captured: CapturedScreen(
                    screenFrame: bounds, displayID: 0, cgImage: makeCanvas(width: 800, height: 600),
                    scaleFactor: 1, windowRects: []), initialMouseLocation: .zero)
                overlay.setSelectionRectForTesting(selection)
                overlay.setLiveTextPendingForTesting(false)
                return overlay
            }
            let click = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: blank,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 2, pressure: 1))
            let clickUp = try require(NSEvent.mouseEvent(with: .leftMouseUp, location: blank,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 2, pressure: 0))
            @MainActor
            func returnEvent(_ code: UInt16 = UInt16(kVK_Return), modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
                try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
            }
            let plainReturn = try returnEvent()
            settings.doubleClickCompletesCapture = false
            do {
                let overlay = makeOverlay()
                defer { overlay.releaseHeavyResources() }
                overlay.mouseDown(with: click)
                expect(!overlay.isCompletingCopy, "Turning off double-click keeps the selection open")
                overlay.mouseUp(with: clickUp)
                overlay.keyDown(with: plainReturn)
                expect(overlay.isCompletingCopy, "Return remains enabled independently")
            }
            settings.doubleClickCompletesCapture = true
            settings.returnCompletesCapture = false
            do {
                let overlay = makeOverlay()
                defer { overlay.releaseHeavyResources() }
                overlay.keyDown(with: plainReturn)
                expect(!overlay.isCompletingCopy, "Turning off Return keeps the selection open")
                overlay.mouseDown(with: click)
                expect(overlay.isCompletingCopy, "Double-click remains enabled independently")
            }
            settings.doubleClickCompletesCapture = false
            do {
                let overlay = makeOverlay()
                defer { overlay.releaseHeavyResources() }
                overlay.keyDown(with: plainReturn)
                expect(!overlay.isCompletingCopy)
                // Explicit toolbar completion never depends on the two preferences.
                overlay.toolbarDidTapDone()
                expect(overlay.isCompletingCopy, "Done button always completes")
            }
            do {
                let overlay = makeOverlay()
                defer { overlay.releaseHeavyResources() }
                overlay.polylineDraftPoints = [CGPoint(x: 140, y: 240), CGPoint(x: 170, y: 280)]
                overlay.keyDown(with: plainReturn)
                expect(!overlay.isDrawingPolyline, "Return still commits a polyline with the screenshot shortcut disabled")
                expect(!overlay.isCompletingCopy)
            }
            settings.returnCompletesCapture = true
            do {
                let overlay = makeOverlay()
                defer { overlay.releaseHeavyResources() }
                overlay.beginTextEditorForTesting(at: blank)
                expect(overlay.currentActiveTextView != nil)
                overlay.keyDown(with: plainReturn)
                expect(!overlay.isCompletingCopy, "Typing in an annotation must not complete the screenshot")
            }
            do {
                let overlay = makeOverlay()
                defer { overlay.releaseHeavyResources() }
                overlay.keyDown(with: try returnEvent(modifiers: [.command]))
                expect(!overlay.isCompletingCopy, "Modified Return is not the screenshot shortcut")
                overlay.keyDown(with: try returnEvent(UInt16(kVK_ANSI_KeypadEnter)))
                expect(overlay.isCompletingCopy, "Keypad Enter follows the same enabled setting")
            }
        }

        r.register(.integration, "CaptureOverlayView: screenshot mosaics stay pixelated at 1x and 2x with recording solid mode enabled") {
            AppSettings.shared.solidMosaicMode = true
            let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
            let selection = CGRect(x: 200, y: 300, width: 700, height: 400)
            for scale: CGFloat in [1, 2] {
                let base = makeCanvas(width: Int(bounds.width * scale), height: Int(bounds.height * scale)) { ctx in
                    ctx.setFillColor(NSColor.black.cgColor)
                    ctx.fill(CGRect(x: 0, y: 0, width: 600 * scale, height: 800 * scale))
                }
                let overlay = CaptureOverlayView(captured: CapturedScreen(
                    screenFrame: bounds, displayID: 0, cgImage: base, scaleFactor: scale, windowRects: []
                ), initialMouseLocation: .zero)
                defer { overlay.releaseHeavyResources() }
                overlay.setSelectionRectForTesting(selection)
                overlay.toolbarDidSelectTool(.mosaic)
                func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 500), modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                overlay.mouseDown(with: event(.leftMouseDown, 300))
                overlay.mouseDragged(with: event(.leftMouseDragged, 800))
                overlay.mouseUp(with: event(.leftMouseUp, 800))
                let contents = try require(overlay.committedAnnotationsLayer.contents)
                let image = contents as! CGImage
                let layerFrame = overlay.committedAnnotationsLayer.frame.offsetBy(dx: selection.minX, dy: selection.minY)
                let yTop = Int((layerFrame.maxY - 500) * scale)
                let dark = readPixelRGBA(from: image, x: Int((400 - layerFrame.minX) * scale), yTop: yTop)
                let bright = readPixelRGBA(from: image, x: Int((700 - layerFrame.minX) * scale), yTop: yTop)
                expect(dark.r < 30 && bright.r > 220 && dark.a == 255 && bright.a == 255,
                       "Screenshot mosaic must sample the image at \(scale)x irrespective of the recording preference")
            }
        }

        r.register(.integration, "CaptureOverlayView: insert local image, move, resize, delete and undo/redo") {
            let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let overlay = CaptureOverlayView(captured: CapturedScreen(
                screenFrame: bounds, displayID: 0,
                cgImage: makeCanvas(width: 1440, height: 900),
                scaleFactor: 1, windowRects: []), initialMouseLocation: .zero)
            defer { overlay.releaseHeavyResources() }
            let selection = CGRect(x: 200, y: 300, width: 700, height: 500)
            overlay.setSelectionRectForTesting(selection)
            overlay.toolbarDidToggleAnnotationDrag(true)
            overlay.toolbar.selectTool(.rectangle)
            let asset = ImageAnnotationAsset(cgImage: makeCanvas(width: 200, height: 100, fill: .red))
            expect(overlay.insertImageAnnotation(asset))
            expectEqual(overlay.currentActiveTool, .none)
            let original = AnnotationItem.image(rect: CGRect(x: 450, y: 500, width: 200, height: 100), asset: asset)
            expectEqual(overlay.currentAnnotations, [original])
            expect(overlay.committedAnnotationsLayer.contents != nil)

            func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            let center = CGPoint(x: 550, y: 550)
            let destination = CGPoint(x: 620, y: 580)
            overlay.mouseDown(with: event(.leftMouseDown, center))
            overlay.mouseDragged(with: event(.leftMouseDragged, destination))
            overlay.mouseUp(with: event(.leftMouseUp, destination))
            let moved = original.translated(by: 70, dy: 30)
            expectEqual(overlay.currentAnnotations, [moved])

            let handle = CGPoint(x: 720, y: 630)
            let larger = CGPoint(x: 820, y: 680)
            overlay.mouseDown(with: event(.leftMouseDown, handle))
            overlay.mouseDragged(with: event(.leftMouseDragged, larger))
            overlay.mouseUp(with: event(.leftMouseUp, larger))
            let resized = AnnotationItem.image(rect: CGRect(x: 520, y: 530, width: 300, height: 150), asset: asset)
            expectEqual(overlay.currentAnnotations, [resized])
            let exported = try require(overlay.renderedFinalImage())
            expectPixelClose(exported, x: 400, yTop: 200, r: 255, g: 0, b: 0)

            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations, [moved])
            overlay.toolbarDidTapRedo()
            expectEqual(overlay.currentAnnotations, [resized])
            overlay.deleteAnnotation(at: 0)
            expect(overlay.currentAnnotations.isEmpty)
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations, [resized])
            overlay.toolbarDidTapRedo()
            expect(overlay.currentAnnotations.isEmpty)
        }

        r.register(.integration, "CaptureOverlayView: emoji placement, move, resize, undo and toolbar drag") {
            let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let overlay = CaptureOverlayView(captured: CapturedScreen(
                screenFrame: bounds, displayID: 0,
                cgImage: makeCanvas(width: 1440, height: 900), scaleFactor: 1, windowRects: []
            ), initialMouseLocation: .zero)
            defer { overlay.releaseHeavyResources() }
            overlay.toolbarDidToggleAnnotationDrag(true)
            let selection = CGRect(x: 200, y: 300, width: 700, height: 500)
            overlay.setSelectionRectForTesting(selection)
            let toolbar = try require(overlay.subviews.compactMap { $0 as? ToolbarView }.first)
            let emojiButton = try require(findView(in: toolbar, identifier: "toolbar.tool.emoji") as? NSButton)
            func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            let center = CGPoint(x: 350, y: 450)
            let initialMainFrame = toolbar.convert(toolbar.mainBar.frame, to: overlay)
            emojiButton.performClick(nil)
            toolbar.layoutSubtreeIfNeeded()
            expectEqual(toolbar.convert(toolbar.mainBar.frame, to: overlay), initialMainFrame,
                        "Opening insertion should preserve automatic main toolbar placement when it fits")
            expect(toolbar.visibleChromeFrames.allSatisfy { bounds.contains($0) },
                   "Every visible toolbar card must fit the display")
            expectEqual(overlay.currentActiveTool, .emoji)
            expectEqual(toolbar.selectedEmoji, nil)
            expect(toolbar.emojiButtons.allSatisfy { !$0.isEmojiSelected },
                   "Opening the emoji menu must not select a candidate")
            expectEqual(toolbar.emojiButtons.count, 60)
            expectEqual(Set(toolbar.emojiButtons.map(\.title)).count, 60)
            for button in toolbar.emojiButtons {
                expect(toolbar.emojiBar.bounds.contains(button.convert(button.bounds, to: toolbar.emojiBar)),
                       "All emoji choices must fit in their palette")
                let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: overlay)
                expectEqual(toolbar.emojiSymbol(at: point), button.title)
            }
            overlay.mouseMoved(with: event(.mouseMoved, center))
            expect(overlay.currentLastCursor === NSCursor.arrow)
            expect(!overlay.isShowingEmojiPlacementPreview)
            overlay.mouseDown(with: event(.leftMouseDown, center))
            overlay.mouseUp(with: event(.leftMouseUp, center))
            expect(overlay.currentAnnotations.isEmpty, "Clicking the canvas before choosing an emoji must do nothing")

            let heart = try require(findView(in: toolbar, identifier: "toolbar.emoji.❤️") as? ToolbarEmojiButton)
            let fire = try require(findView(in: toolbar, identifier: "toolbar.emoji.🔥") as? ToolbarEmojiButton)
            @MainActor func centerOf(_ button: ToolbarEmojiButton) -> CGPoint {
                button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: overlay)
            }
            heart.mouseMoved(with: event(.mouseMoved, centerOf(heart)))
            expect(overlay.currentLastCursor === NSCursor.pointingHand)
            heart.performClick(nil)
            expectEqual(toolbar.selectedEmoji, "❤️")
            expect(heart.isEmojiSelected && !fire.isEmojiSelected)
            expect(overlay.currentLastCursor === NSCursor.pointingHand)
            fire.mouseMoved(with: event(.mouseMoved, centerOf(fire)))
            expect(overlay.currentLastCursor === overlay.emojiSwitchCursor,
                   "Hovering another candidate must show the switch cursor")
            expectEqual(toolbar.selectedEmoji, "❤️", "Hovering must not change the chosen emoji")
            fire.performClick(nil)
            expectEqual(toolbar.selectedEmoji, "🔥")
            expect(fire.isEmojiSelected && !heart.isEmojiSelected)
            heart.mouseMoved(with: event(.mouseMoved, centerOf(heart)))
            expect(overlay.currentLastCursor === overlay.emojiSwitchCursor)
            heart.performClick(nil)
            let paddingPoint = toolbar.emojiBar.convert(CGPoint(x: 2, y: 2), to: overlay)
            overlay.mouseMoved(with: event(.mouseMoved, paddingPoint))
            expect(overlay.currentLastCursor === NSCursor.arrow,
                   "Palette padding must use the normal arrow")

            let outsidePoint = CGPoint(x: 1350, y: 850)
            overlay.mouseMoved(with: event(.mouseMoved, outsidePoint))
            expect(overlay.currentLastCursor === overlay.emojiStampCursor(for: "❤️"),
                   "Moving outside selection while emoji tool is armed must show the custom emoji stamp cursor")
            expect(!overlay.isShowingEmojiPlacementPreview, "Placement preview must stay hidden outside selection")

            overlay.mouseMoved(with: event(.mouseMoved, center))
            expect(overlay.currentLastCursor === overlay.emojiStampCursor(for: "❤️"),
                   "The emoji itself must remain the cursor inside the selection")
            expectEqual(overlay.emojiStampCursor(for: "❤️").image.size, CGSize(width: 44, height: 44))
            expectEqual(overlay.emojiStampCursor(for: "❤️").hotSpot, CGPoint(x: 22, y: 22))
            expectEqual(overlay.emojiSwitchCursor.image.size, CGSize(width: 36, height: 36))
            expectEqual(overlay.emojiSwitchCursor.hotSpot, CGPoint(x: 10.4, y: 4))
            let switchCursorData = try require(overlay.emojiSwitchCursor.image.tiffRepresentation)
            let switchCursorBitmap = try require(NSBitmapImageRep(data: switchCursorData))
            let fingerX = Int(CGFloat(switchCursorBitmap.pixelsWide) * 10.4 / 36)
            expect((0..<switchCursorBitmap.pixelsHigh).contains { y in
                (switchCursorBitmap.colorAt(x: fingerX, y: y)?.alphaComponent ?? 0) > 0.9
            }, "Switch cursor must render an opaque hand outside the arrow badge")
            expect(overlay.isShowingEmojiPlacementPreview, "Placement outline must appear inside selection")

            overlay.mouseDown(with: event(.leftMouseDown, center))
            overlay.mouseUp(with: event(.leftMouseUp, center))
            let original = AnnotationItem.emoji(rect: CGRect(x: 328, y: 428, width: 44, height: 44), symbol: "❤️")
            expectEqual(overlay.currentAnnotations, [original])
            expectEqual(overlay.currentActiveTool, .none,
                        "Placing an emoji must automatically reset the active tool to .none")
            expectEqual(toolbar.activeTool, .none,
                        "Toolbar must reflect unselected state immediately after placing an emoji")
            expect(toolbar.emojiBar.isHidden,
                   "Emoji bar must hide immediately after placing an emoji")
            expectEqual(toolbar.selectedEmoji, nil)
            expect(!overlay.isShowingEmojiPlacementPreview,
                   "Placement outline must clear after placing an emoji")

            // Verify drag-to-size emoji placement also commits and resets back to .none.
            emojiButton.performClick(nil)
            expectEqual(toolbar.selectedEmoji, nil, "Reopening the menu must start unselected")
            fire.performClick(nil)
            let dragAnchor = CGPoint(x: 650, y: 600)
            let dragEdge = CGPoint(x: 690, y: 600) // radius 40 -> 80x80
            overlay.mouseDown(with: event(.leftMouseDown, dragAnchor))
            overlay.mouseDragged(with: event(.leftMouseDragged, dragEdge))
            overlay.mouseUp(with: event(.leftMouseUp, dragEdge))
            let sizedFire = AnnotationItem.emoji(rect: CGRect(x: 610, y: 560, width: 80, height: 80), symbol: "🔥")
            expectEqual(overlay.currentAnnotations, [original, sizedFire])
            expectEqual(overlay.currentActiveTool, .none,
                        "Drag-sizing an emoji must also return to unselected (.none) state")
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations, [original])

            let movedCenter = CGPoint(x: 420, y: 500)
            overlay.mouseDown(with: event(.leftMouseDown, center))
            overlay.mouseDragged(with: event(.leftMouseDragged, movedCenter))
            overlay.mouseUp(with: event(.leftMouseUp, movedCenter))
            let moved = original.translated(by: 70, dy: 50)
            expectEqual(overlay.currentAnnotations, [moved])
            let handle = CGPoint(x: 442, y: 522)
            let destination = CGPoint(x: 486, y: 566)
            overlay.mouseDown(with: event(.leftMouseDown, handle))
            overlay.mouseDragged(with: event(.leftMouseDragged, destination))
            overlay.mouseUp(with: event(.leftMouseUp, destination))
            let resized = moved.adjustingHandle(.rectTopRight, to: destination)
            expectEqual(overlay.currentAnnotations, [resized])
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations, [moved])
            overlay.toolbarDidTapRedo()
            expectEqual(overlay.currentAnnotations, [resized])

            toolbar.layoutSubtreeIfNeeded()
            let grip = try require(findView(in: toolbar, identifier: "toolbar.dragGrip"))
            let start = grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: overlay)
            overlay.mouseMoved(with: event(.mouseMoved, start))
            expect(overlay.currentLastCursor === NSCursor.openHand,
                   "Hovering the toolbar drag grip must keep openHand cursor")
            expect(overlay.hitTest(start) === toolbar, "Grip clicks must target the toolbar drag handler")
            let beforeDrag = toolbar.frame
            let end = CGPoint(x: start.x + 60, y: start.y + 30)
            toolbar.mouseDown(with: event(.leftMouseDown, start))
            toolbar.mouseDragged(with: event(.leftMouseDragged, end))
            toolbar.mouseUp(with: event(.leftMouseUp, end))
            expectEqual(toolbar.frame.origin, CGPoint(x: beforeDrag.minX + 60, y: beforeDrag.minY + 30))
            expectEqual(overlay.currentSelectionRect, selection)
            let mainBar = try require(findView(in: toolbar, identifier: "toolbar.mainBar"))
            let mainOrigin = mainBar.convert(CGPoint.zero, to: overlay)
            emojiButton.performClick(nil)
            expectEqual(mainBar.convert(CGPoint.zero, to: overlay), mainOrigin,
                        "Showing emoji choices must preserve manually positioned main toolbar")
            emojiButton.performClick(nil)
            expectEqual(mainBar.convert(CGPoint.zero, to: overlay), mainOrigin,
                        "Hiding emoji choices must preserve manually positioned main toolbar")
            emojiButton.performClick(nil)
            var finished = false
            overlay.onFinish = { finished = true }
            overlay.cancelOperation(nil)
            expect(!finished && toolbar.emojiBar.isHidden,
                   "Escape must close insertion before dismissing the capture")
            expectEqual(overlay.currentActiveTool, .none)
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

        r.register(.integration, "CaptureOverlayView: open main window from edit options keeps unsaved content until confirmed") {
            let bounds = CGRect(x: 0, y: 0, width: 1000, height: 650)
            let overlay = CaptureOverlayView(captured: CapturedScreen(
                screenFrame: bounds, displayID: 0, cgImage: makeCanvas(width: 1000, height: 650),
                scaleFactor: 1, windowRects: []
            ), initialMouseLocation: .zero)
            defer { overlay.releaseHeavyResources() }
            overlay.setSelectionRectForTesting(CGRect(x: 100, y: 150, width: 750, height: 400))
            var events: [String] = []
            overlay.onFinish = { events.append("finish") }
            overlay.onOpenPreferences = { events.append("open") }
            let item = try require(overlay.toolbar.makeOptionsMenu().items.last)
            let action = try require(item.action)

            let annotation = AnnotationItem.rectangle(rect: CGRect(x: 160, y: 230, width: 100, height: 60),
                                                       color: .red, lineWidth: 3)
            overlay.commitAnnotationForTesting(annotation)
            NSApp.sendAction(action, to: item.target, from: item)
            expect(events.isEmpty, "An edited capture must stay open without confirmation")
            expectEqual(overlay.currentAnnotations, [annotation])
            overlay.toolbarDidTapUndo()
            expect(overlay.currentAnnotations.isEmpty)

            NSApp.sendAction(action, to: item.target, from: item)
            expectEqual(events, ["finish"], "The capture must finish before the main window opens")
            expectEventually("Opening the main window must run after capture dismissal") { events == ["finish", "open"] }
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
            @MainActor func watermarkItem() throws -> NSMenuItem {
                try require(overlay.toolbar.makeOptionsMenu().items.first { $0.action == #selector(ToolbarView.watermarkEditClicked) })
            }
            let disabledItem = try watermarkItem()
            expect(!disabledItem.isEnabled, "All formats disabled: watermark menu item must be disabled")
            overlay.toolbarDidToggleWatermarkEdit(true)
            expect(!overlay.isWatermarkEditActive)
            expect(!overlay.hasWatermarkContent, "Disabled watermark must never render a placeholder")

            var invalidWatermark = WatermarkConfig.default
            invalidWatermark.enabledForScreenshot = true
            invalidWatermark.kind = .image
            invalidWatermark.imagePath = ""
            AppSettings.shared.watermarkConfig = invalidWatermark
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            let invalidItem = try watermarkItem()
            expect(!invalidItem.isEnabled, "An image watermark without an image is not editable")
            overlay.toolbarDidToggleWatermarkEdit(true)
            expect(!overlay.isWatermarkEditActive)
            expect(!overlay.hasWatermarkContent)

            // Tool selection <-> Watermark edit mutual exclusion with a real enabled watermark.
            var validWatermark = WatermarkConfig.default
            validWatermark.enabledForScreenshot = true
            validWatermark.text = "WeSnap test"
            AppSettings.shared.watermarkConfig = validWatermark
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            let editItem = try watermarkItem()
            expect(editItem.isEnabled, "A valid enabled watermark must enable editing")
            expect(overlay.hasWatermarkContent, "A valid enabled screenshot watermark must render")
            overlay.toolbarDidSelectTool(.rectangle)
            expectEqual(overlay.currentActiveTool, .rectangle)
            if let action = editItem.action { NSApp.sendAction(action, to: editItem.target, from: editItem) }
            expect(overlay.isWatermarkEditActive)
            expectEqual(overlay.currentActiveTool, .none, "Enabling watermark edit must deactivate active annotation tool")

            overlay.toolbarDidSelectTool(.brush)
            expectEqual(overlay.currentActiveTool, .brush)
            expect(!overlay.isWatermarkEditActive, "Selecting an annotation tool must turn off watermark edit mode")

            AppSettings.shared.watermarkConfig = .default
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 320, height: 240))
            let resetItem = try watermarkItem()
            expect(!resetItem.isEnabled, "Disabling all watermark formats must reset the edit control")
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

            // Right-click on empty area with active selection is strictly disabled (must not clear selection/annotations or exit).
            if let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1.0) {
                let prevCount = overlay.currentAnnotations.count
                overlay.rightMouseDown(with: rightClick)
                expect(overlay.currentSelectionRect != nil, "Right-click on empty space must keep active selection")
                expectEqual(overlay.currentAnnotations.count, prevCount, "Right-click on empty space must preserve annotations")
                expectEqual(finishCount, 2, "Right-click on empty space must not dismiss overlay")

                // When no selection exists yet, right-click still cancels and dismisses the overlay.
                overlay.setSelectionRectForTesting(nil)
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

        r.register(.integration, "CaptureOverlayView: handle hover cursor, arrow/text handle drag, text double-click re-edit & context menu") {
            AppSettings.shared.doubleClickCompletesCapture = false // Text editing is independent of capture completion.
            let img = makeCanvas(width: 800, height: 600, fill: .white)
            let captured = CapturedScreen(
                screenFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
                displayID: 0,
                cgImage: img,
                scaleFactor: 2.0,
                windowRects: []
            )
            let overlay = CaptureOverlayView(captured: captured, initialMouseLocation: CGPoint(x: 100, y: 100))
            defer { overlay.releaseHeavyResources() }
            overlay.toolbarDidToggleAnnotationDrag(true)
            overlay.setSelectionRectForTesting(CGRect(x: 20, y: 20, width: 360, height: 260))

            let arrow = AnnotationItem.arrow(start: CGPoint(x: 60, y: 80), end: CGPoint(x: 160, y: 80), color: .red, lineWidth: 3)
            let text = AnnotationItem.text(origin: CGPoint(x: 100, y: 160), text: "原始文字", color: .blue, fontSize: 20)
            overlay.commitAnnotationForTesting(arrow)
            overlay.commitAnnotationForTesting(text)

            func mouseEvent(_ type: NSEvent.EventType, at pt: CGPoint, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: pt, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1.0
                )!
            }

            // 1. Hovering arrow shaft -> openHand; moving onto arrow head -> crosshair & handle hit
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 110, y: 80)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expect(overlay.currentHoveredAnnotationHandle == nil)
            expect(overlay.currentLastCursor === NSCursor.openHand, "Hovering arrow shaft must show openHand cursor")

            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 160, y: 80)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expectEqual(overlay.currentHoveredAnnotationHandle, .arrowEnd)
            expect(overlay.currentLastCursor === NSCursor.crosshair, "Hovering arrow handle must switch cursor to crosshair")

            // 2. Dragging arrow head handle directly updates endpoint & supports Undo/Redo
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 160, y: 80)))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 220, y: 120)))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 220, y: 120)))
            if case .arrow(let s, let e, _, _) = overlay.currentAnnotations[0] {
                expectEqual(s, CGPoint(x: 60, y: 80), "Arrow tail must stay anchored")
                expectEqual(e, CGPoint(x: 220, y: 120), "Arrow head must move to dragged position")
            } else {
                expect(false, "Item 0 must remain .arrow")
            }
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations[0], arrow, "Undo must restore original arrow endpoints")
            overlay.toolbarDidTapRedo()
            if case .arrow(_, let e, _, _) = overlay.currentAnnotations[0] {
                expectEqual(e, CGPoint(x: 220, y: 120), "Redo must reapply adjusted arrow head")
            }

            // 3. Hovering text corner -> crosshair, dragging corner scales fontSize freely & supports Undo/Redo
            let textTopRight = try require(overlay.currentAnnotations[1].editableHandles().first(where: { $0.handle == .textTopRight })?.point)
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: textTopRight))
            expectEqual(overlay.currentHoveredAnnotationIndex, 1)
            expectEqual(overlay.currentHoveredAnnotationHandle, .textTopRight)
            expect(overlay.currentLastCursor === NSCursor.crosshair, "Hovering text corner handle must switch cursor to crosshair")

            let dragOut = CGPoint(x: textTopRight.x + 80, y: textTopRight.y + 40)
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: textTopRight))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: dragOut))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: dragOut))
            var scaledFontSize: CGFloat = 0
            if case .text(_, _, _, let fs) = overlay.currentAnnotations[1] {
                scaledFontSize = fs
                expect(fs > 22, "Corner drag must enlarge text fontSize beyond initial 20pt (got \(fs))")
            } else {
                expect(false, "Item 1 must remain .text")
            }
            overlay.toolbarDidTapUndo()
            if case .text(_, _, _, let fs) = overlay.currentAnnotations[1] {
                expectClose(fs, 20, accuracy: 0.1, "Undo must restore original text fontSize")
            }
            overlay.toolbarDidTapRedo()
            if case .text(_, _, _, let fs) = overlay.currentAnnotations[1] {
                expectClose(fs, scaledFontSize, accuracy: 0.1, "Redo must reapply scaled text fontSize")
            }

            // 4. Double-clicking text body re-edits in-place preserving scaled fontSize, with Undo/Redo
            let textBox = overlay.currentAnnotations[1].boundingRect()
            let textCenter = CGPoint(x: textBox.midX, y: textBox.midY)
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: textCenter, clicks: 2))
            let tv = try require(overlay.currentActiveTextView, "Double-clicking text must open inline editor")
            expectEqual(tv.string, "原始文字")
            tv.string = "修改后的文字"
            tv.didChangeText()
            overlay.commitActiveTextEditor()
            expect(overlay.currentActiveTextView == nil)
            expectEqual(overlay.currentAnnotations.count, 2, "Re-editing text must update in place instead of appending")
            if case .text(_, let updatedText, _, let preservedSize) = overlay.currentAnnotations[1] {
                expectEqual(updatedText, "修改后的文字")
                expectClose(preservedSize, scaledFontSize, accuracy: 0.1, "Re-editing must preserve custom scaled fontSize")
            }
            overlay.toolbarDidTapUndo()
            if case .text(_, let revertedText, _, _) = overlay.currentAnnotations[1] {
                expectEqual(revertedText, "原始文字", "Undo must revert re-edited text")
            }

            // 5. Context menu exposes Copy & Delete, and both actions support Undo/Redo
            let menu = overlay.makeAnnotationContextMenu(for: 0)
            expectEqual(menu.items.map(\.title), ["复制", "删除"])

            overlay.duplicateAnnotation(at: 0)
            expectEqual(overlay.currentAnnotations.count, 3, "Duplicate must append a cloned annotation")
            expectEqual(overlay.currentAnnotationBoundsCache.count, 3)
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations.count, 2, "Undo duplicate must remove cloned annotation")

            overlay.deleteAnnotation(at: 0)
            expectEqual(overlay.currentAnnotations.count, 1, "Delete must remove targeted annotation")
            expectEqual(overlay.currentAnnotationBoundsCache.count, 1)
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations.count, 2, "Undo delete must restore removed annotation at original index")
            expectEqual(overlay.currentAnnotationBoundsCache.count, 2)
            overlay.toolbarDidTapRedo()
            expectEqual(overlay.currentAnnotations.count, 1, "Redo delete must remove annotation again")

            // 6. Rectangle corner handle & Ellipse cardinal handle hover cursor, drag resize & Undo/Redo
            let rectItem = AnnotationItem.rectangle(rect: CGRect(x: 40, y: 120, width: 80, height: 60), color: .red, lineWidth: 3)
            let ellipseItem = AnnotationItem.ellipse(rect: CGRect(x: 200, y: 120, width: 80, height: 60), color: .green, lineWidth: 3)
            overlay.setAnnotationsForTesting([rectItem, ellipseItem])

            // Hover rect edge -> openHand; hover rect top-right corner -> crosshair; drag expands rect
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 80, y: 120)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expect(overlay.currentHoveredAnnotationHandle == nil)
            expect(overlay.currentLastCursor === NSCursor.openHand, "Hovering rectangle edge must show openHand cursor")

            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 120, y: 180)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expectEqual(overlay.currentHoveredAnnotationHandle, .rectTopRight)
            expect(overlay.currentLastCursor === NSCursor.crosshair, "Hovering rectangle corner must switch cursor to crosshair")

            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 120, y: 180)))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 170, y: 220)))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 170, y: 220)))
            expectEqual(overlay.currentAnnotations[0].boundingRect(), CGRect(x: 40, y: 120, width: 130, height: 100))
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations[0], rectItem, "Undo must restore original rectangle geometry")

            // Hover ellipse right midpoint -> crosshair; drag widens ellipse
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 280, y: 150)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 1)
            expectEqual(overlay.currentHoveredAnnotationHandle, .ellipseRight)
            expect(overlay.currentLastCursor === NSCursor.crosshair, "Hovering ellipse handle must switch cursor to crosshair")

            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 280, y: 150)))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 330, y: 150)))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 330, y: 150)))
            expectEqual(overlay.currentAnnotations[1].boundingRect(), CGRect(x: 200, y: 120, width: 130, height: 60))
            overlay.toolbarDidTapUndo()
            expectEqual(overlay.currentAnnotations[1], ellipseItem, "Undo must restore original ellipse geometry")
        }

        r.register(.integration, "CaptureOverlayView: straight line & polyline interactive drawing, hover cursors, whole drag & vertex drag") {
            let img = makeCanvas(width: 2000, height: 1400, fill: .white)
            let captured = CapturedScreen(
                screenFrame: CGRect(x: 0, y: 0, width: 1000, height: 700),
                displayID: 0,
                cgImage: img,
                scaleFactor: 2.0,
                windowRects: []
            )
            let overlay = CaptureOverlayView(captured: captured, initialMouseLocation: CGPoint(x: 200, y: 300))
            defer { overlay.releaseHeavyResources() }
            overlay.toolbarDidToggleAnnotationDrag(true)
            overlay.setSelectionRectForTesting(CGRect(x: 100, y: 200, width: 600, height: 400))

            func mouseEvent(_ type: NSEvent.EventType, at pt: CGPoint, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: pt, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1.0
                )!
            }

            // 1. Horizontal straight line: body hover -> openHand, endpoint hover -> crosshair, endpoint drag locks Y
            let hLine = AnnotationItem.line(start: CGPoint(x: 160, y: 300), end: CGPoint(x: 280, y: 300), orientation: .horizontal, color: .red, lineWidth: 3)
            overlay.setAnnotationsForTesting([hLine])
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 220, y: 300)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expect(overlay.currentHoveredAnnotationHandle == nil)
            expect(overlay.currentLastCursor === NSCursor.openHand, "Hovering line body must show openHand cursor")

            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 280, y: 300)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expectEqual(overlay.currentHoveredAnnotationHandle, .lineEnd)
            expect(overlay.currentLastCursor === NSCursor.crosshair, "Hovering line endpoint circle must switch to crosshair")

            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 280, y: 300)))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 360, y: 365)))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 360, y: 365)))
            if case .line(let s, let e, .horizontal, _, _) = overlay.currentAnnotations[0] {
                expectEqual(s, CGPoint(x: 160, y: 300))
                expectEqual(e, CGPoint(x: 360, y: 300), "Dragging horizontal line endpoint must keep Y strictly locked")
            } else {
                expect(false, "Adjusted horizontal line must remain .line(.horizontal)")
            }

            // 2. Polyline interactive point-by-point drawing, double-click commit, whole move & single vertex drag
            overlay.setAnnotationsForTesting([])
            overlay.toolbarDidSelectTool(.line)
            var polyStyle = AnnotationStyle.default
            polyStyle.lineOrientation = .polyline
            overlay.toolbarDidUpdateStyle(polyStyle)

            // Click 3 points, double-click on 3rd point to commit
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 150, y: 260)))
            expect(overlay.isDrawingPolyline)
            expectEqual(overlay.currentPolylineDraftPoints.count, 1)
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 230, y: 340)))
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 230, y: 340)))
            expectEqual(overlay.currentPolylineDraftPoints.count, 2)
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 330, y: 280)))
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 330, y: 280), clicks: 2))
            expect(!overlay.isDrawingPolyline, "Double-click must finish and commit active polyline")
            try requireTrue(overlay.currentAnnotations.count == 1, "Committed polyline must appear in annotations")
            if case .polyline(let pts, _, _) = overlay.currentAnnotations[0] {
                expectEqual(pts, [CGPoint(x: 150, y: 260), CGPoint(x: 230, y: 340), CGPoint(x: 330, y: 280)])
            } else {
                expect(false, "Committed annotation must be .polyline")
            }

            // Hover polyline segment -> openHand; drag body moves all vertices
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 190, y: 300)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expect(overlay.currentHoveredAnnotationHandle == nil)
            expect(overlay.currentLastCursor === NSCursor.openHand, "Hovering polyline segment must show openHand cursor")

            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 190, y: 300)))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 210, y: 310)))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 210, y: 310)))
            if case .polyline(let pts, _, _) = overlay.currentAnnotations[0] {
                expectEqual(pts, [CGPoint(x: 170, y: 270), CGPoint(x: 250, y: 350), CGPoint(x: 350, y: 290)], "Dragging polyline body must translate all vertices")
            }

            // Hover middle vertex circle -> crosshair; drag single vertex moves only that vertex + Undo restores
            overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 250, y: 350)))
            expectEqual(overlay.currentHoveredAnnotationIndex, 0)
            expectEqual(overlay.currentHoveredAnnotationHandle, .polylineVertex(1))
            expect(overlay.currentLastCursor === NSCursor.crosshair, "Hovering polyline vertex circle must switch to crosshair")

            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 250, y: 350)))
            overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 265, y: 410)))
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 265, y: 410)))
            if case .polyline(let pts, _, _) = overlay.currentAnnotations[0] {
                expectEqual(pts, [CGPoint(x: 170, y: 270), CGPoint(x: 265, y: 410), CGPoint(x: 350, y: 290)], "Dragging single vertex must update only that vertex")
            }
            overlay.toolbarDidTapUndo()
            if case .polyline(let pts, _, _) = overlay.currentAnnotations[0] {
                expectEqual(pts, [CGPoint(x: 170, y: 270), CGPoint(x: 250, y: 350), CGPoint(x: 350, y: 290)], "Undo must restore previous vertex position")
            }
        }
    }
}
