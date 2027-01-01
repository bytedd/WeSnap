import Cocoa

extension CaptureOverlayView {
    // MARK: - Handle & Toolbar Geometry

    func point(for handle: ResizeHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .top: return CGPoint(x: r.midX, y: r.maxY)
        case .topRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.minY)
        case .bottom: return CGPoint(x: r.midX, y: r.minY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.minY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    func hitHandle(at pt: CGPoint, in rect: CGRect) -> ResizeHandle? {
        for h in ResizeHandle.allCases {
            let hp = point(for: h, in: rect)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 10 {
                return h
            }
        }
        return nil
    }

    func positionAndShowToolbar() {
        guard let rect = selectionRect?.standardized else {
            toolbar.isHidden = true
            return
        }
        refreshWatermarkAvailability(forceRevalidate: true)
        let placement = CaptureOverlayGeometry.toolbarPlacement(
            selectionRect: rect,
            toolbarSize: toolbar.preferredSize,
            bounds: bounds
        )
        toolbar.place(at: placement.frame, styleBarBelow: placement.styleBarBelow)
        toolbar.isHidden = false
        syncWatermarkLayer(allowRasterize: true)
    }

    func renderedFinalImage(includeAnnotations: Bool = true, commitActiveText: Bool = true) -> CGImage? {
        if commitActiveText {
            commitActiveTextEditor()
            commitActivePolyline()
        }
        guard let rect = selectionRect?.standardized else { return nil }
        refreshWatermarkAvailability(forceRevalidate: true)
        let wmActive = includeAnnotations && isWatermarkAvailable &&
            AppSettings.shared.watermarkConfig.enabledForScreenshot
        return AnnotationRenderer.renderCroppedImage(
            baseImage: captured.cgImage,
            viewSize: bounds.size,
            scaleFactor: captured.scaleFactor,
            selectionRect: rect,
            annotations: annotationStore.annotations,
            pixelatedCache: pixelatedCache,
            includeAnnotations: includeAnnotations,
            watermarkConfig: wmActive ? AppSettings.shared.watermarkConfig : nil,
            watermarkOverride: wmActive ? watermarkOverride : nil
        )
    }

    // MARK: - ToolbarViewDelegate

    func toolbarDidSelectTool(_ tool: AnnotationTool) {
        cancelActiveDragIfNeeded()
        commitActiveTextEditor()
        commitActivePolyline()
        if tool != .none {
            clearLiveTextSelection()
            if isWatermarkEditMode {
                isWatermarkEditMode = false
                toolbar.setWatermarkEditEnabled(false)
            }
        }
        activeTool = tool
        if tool != .emoji {
            isShowingEmojiPlacementPreview = false
        }
        if tool == .mosaic {
            ensureMosaicCache(for: style.mosaicBlockSize)
        }
        positionAndShowToolbar()
        if let rect = selectionRect, !isPointInChrome(currentMousePoint) {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        } else if isPointInChrome(currentMousePoint) {
            updateCursorForChrome(at: currentMousePoint)
        }
        invalidateInteractiveOverlay()
    }

    func toolbarDidSelectEmoji(_ symbol: String) {
        guard activeTool == .emoji else { return }
        if isPointInChrome(currentMousePoint) {
            updateCursorForChrome(at: currentMousePoint)
        } else if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        } else {
            setCursorIfNeeded(emojiStampCursor(for: symbol))
        }
        invalidateInteractiveOverlay()
    }

    func toolbarDidUpdateStyle(_ newStyle: AnnotationStyle) {
        let prevStyle = self.style
        if newStyle.lineOrientation != .polyline {
            commitActivePolyline()
        }
        self.style = newStyle
        if activeTool == .mosaic {
            ensureMosaicCache(for: newStyle.mosaicBlockSize)
        }
        if let tv = activeTextView {
            // Only apply the property that actually changed so changing color on a
            // corner-scaled text annotation never clobbers its custom font size.
            if abs(newStyle.fontSize - prevStyle.fontSize) > 0.01 {
                activeTextFontSize = newStyle.fontSize
            }
            if newStyle.color != prevStyle.color {
                activeTextColor = newStyle.color
            }
            tv.font = NSFont.systemFont(ofSize: activeTextFontSize, weight: .semibold)
            tv.textColor = activeTextColor
            tv.insertionPointColor = activeTextColor
            applyTextEditorContrastBackground(to: tv, textColor: activeTextColor)
            resizeActiveTextViewToFit()
        }
    }

    func toolbarDidToggleAnnotationDrag(_ enabled: Bool) {
        AppSettings.shared.isAnnotationDragEnabled = enabled
        toolbar.setAnnotationDragEnabled(enabled)
        if !enabled {
            hoveredAnnotationIndex = nil
            hoveredAnnotationHandle = nil
            cancelActiveDragIfNeeded()
        }
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    func toolbarDidToggleWatermarkEdit(_ enabled: Bool) {
        refreshWatermarkAvailability(forceRevalidate: true)
        guard !enabled || isWatermarkAvailable else {
            syncWatermarkLayer(allowRasterize: true)
            invalidateInteractiveOverlay()
            return
        }
        isWatermarkEditMode = enabled
        toolbar.setWatermarkEditEnabled(enabled)
        if enabled, activeTool != .none {
            toolbar.selectTool(.none)
        }
        syncWatermarkLayer(allowRasterize: true)
        if let rect = selectionRect {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
        invalidateInteractiveOverlay()
    }

    func toolbarDidStartRecording(format: RecordingFormat, captureAudio: Bool) {
        cancelActiveDragIfNeeded()
        commitActiveTextEditor()
        commitActivePolyline()
        guard let rawRect = selectionRect?.standardized else {
            presentRecordingStartError(.invalidSelection)
            return
        }
        // Clamp against display bounds to match RecordingCaptureGeometry so normalized
        // privacy masks and overlay annotations never drift when selection touches screen edges.
        let rect = bounds.intersection(rawRect).standardized
        guard !rect.isNull, rect.width >= 16, rect.height >= 16 else {
            presentRecordingStartError(.invalidSelection)
            return
        }
        if let issue = ScreenRecordingController.preflight() {
            presentRecordingStartError(issue)
            return
        }

        let maskRegions = CaptureOverlayGeometry.buildRecordingMaskRegions(
            from: annotationStore.annotations,
            selectionRect: rect,
            solidMosaicMode: AppSettings.shared.solidMosaicMode
        )
        let overlayAnnotations = CaptureOverlayGeometry.buildRecordingOverlayAnnotations(
            from: annotationStore.annotations,
            selectionRect: rect
        )

        refreshWatermarkAvailability(forceRevalidate: true)
        let options = RecordingOptions(
            format: format,
            captureSystemAudio: captureAudio,
            maskRegions: maskRegions,
            overlayAnnotations: overlayAnnotations,
            selectionSize: rect.size,
            watermarkConfig: AppSettings.shared.watermarkConfig,
            watermarkOverride: watermarkOverride
        )
        let displayID = captured.displayID
        let screenFrame = captured.screenFrame
        let scaleFactor = captured.scaleFactor
        // Keep the capture overlay alive until the recorder has accepted the session.
        if let issue = ScreenRecordingController.start(
            displayID: displayID,
            screenFrame: screenFrame,
            selectionRectLocal: rect,
            scaleFactor: scaleFactor,
            options: options
        ) {
            presentRecordingStartError(issue)
            return
        }
        onFinish?()
    }

    @MainActor
    private func presentRecordingStartError(_ error: RecordingStartError) {
        let alert = NSAlert()
        alert.messageText = "无法开始录制"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func toolbarDidTapUndo() {
        cancelActiveDragIfNeeded()
        if !polylineDraftPoints.isEmpty {
            polylineDraftPoints.removeLast()
            if polylineDraftPoints.isEmpty {
                polylinePreviewPoint = nil
                if let rect = selectionRect {
                    updateCursorForSelection(at: currentMousePoint, in: rect)
                }
            }
            invalidateInteractiveOverlay()
            return
        }
        if let tv = activeTextView {
            if let um = tv.undoManager, um.canUndo {
                um.undo()
                resizeActiveTextViewToFit()
                return
            }
            if tv.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discardActiveTextEditor()
            } else {
                commitActiveTextEditor()
            }
        }
        guard let cmd = annotationStore.undo() else { return }
        if cmd.affectsSolidMask { invalidateSanitizedMosaicCache() }
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        rebuildCommittedAnnotationsLayer()
        if cmd.affectsPrivacyMask { refreshOCRForPrivacyChange() }
        invalidateInteractiveOverlay()
    }

    func toolbarDidTapRedo() {
        cancelActiveDragIfNeeded()
        if let tv = activeTextView {
            if let um = tv.undoManager, um.canRedo {
                um.redo()
                resizeActiveTextViewToFit()
                return
            }
            if tv.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discardActiveTextEditor()
            } else {
                // Avoid committing non-empty text into undoStack, which would wipe redoStack.
                return
            }
        }
        guard let cmd = annotationStore.redo() else { return }
        if cmd.affectsSolidMask { invalidateSanitizedMosaicCache() }
        hoveredAnnotationIndex = nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        rebuildCommittedAnnotationsLayer()
        if cmd.affectsPrivacyMask { refreshOCRForPrivacyChange() }
        invalidateInteractiveOverlay()
    }

    func toolbarDidTapOCR() {
        cancelActiveDragIfNeeded()
        commitActiveTextEditor()
        commitActivePolyline()
        guard let rect = selectionRect?.standardized else { return }
        if privacyMasks.isEmpty && liveTextCompleted {
            showOCRSidePanel(beside: rect, precomputedLines: liveTextLines, fallbackImage: nil)
            return
        }
        guard let cleanImage = safeOCRImage() else { return }
        showOCRSidePanel(beside: rect, precomputedLines: nil, fallbackImage: cleanImage)
    }

    func toolbarDidTapPin() {
        cancelActiveDragIfNeeded()
        guard let rect = selectionRect?.standardized,
              let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        let globalRect = NSRect(
            x: captured.screenFrame.origin.x + rect.origin.x,
            y: captured.screenFrame.origin.y + rect.origin.y,
            width: rect.width,
            height: rect.height
        )
        onFinish?()
        PinnedWindow.pin(cgImage: finalImg, scaleFactor: captured.scaleFactor, at: globalRect)
    }

    func toolbarDidTapSave() {
        cancelActiveDragIfNeeded()
        guard let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        window?.orderOut(nil)
        if ImageExportHelper.saveWithPanel(finalImg, scaleFactor: captured.scaleFactor) {
            onFinish?()
        } else if !isDismissed {
            lastCursor = nil
            window?.makeKeyAndOrderFront(nil)
            window?.makeFirstResponder(self)
        }
    }

    func toolbarDidTapCancel() {
        cancelActiveDragIfNeeded()
        discardActiveTextEditor()
        discardActivePolyline()
        onFinish?()
    }

    func toolbarDidTapDone() {
        cancelActiveDragIfNeeded()
        guard !isCompletingCopy else { return }
        guard let finalImg = renderedFinalImage(includeAnnotations: true) else { return }
        isCompletingCopy = true
        toolbar.setDoneEnabled(false)
        cleanupTokens.activeCopyTask?.cancel()
        cleanupTokens.activeCopyTask = ImageExportHelper.copyToClipboardWhenReady(
            finalImg,
            scaleFactor: captured.scaleFactor,
            shouldCommit: { [weak self] in
                guard let self else { return false }
                return !self.isDismissed
            }
        ) { [weak self] success in
            guard let self else { return }
            self.cleanupTokens.activeCopyTask = nil
            guard !self.isDismissed else { return }
            self.isCompletingCopy = false
            self.toolbar.setDoneEnabled(true)
            if success {
                self.onFinish?()
            } else {
                let alert = NSAlert()
                alert.messageText = "复制到剪贴板失败"
                alert.informativeText = "无法生成截图图像，原剪贴板内容已保留。请重试。"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "好")
                alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    func toolbarDidTapOpenSettings() {
        cancelActiveDragIfNeeded()
        commitActiveTextEditor()
        commitActivePolyline()
        let openSettings = onOpenPreferences
        onFinish?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            openSettings?()
        }
    }
}
