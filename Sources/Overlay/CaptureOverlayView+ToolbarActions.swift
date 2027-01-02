import Cocoa
import UniformTypeIdentifiers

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
        toolbar.fitMainBar(to: max(0, bounds.width - 20))
        let placement = CaptureOverlayGeometry.toolbarPlacement(
            selectionRect: rect,
            toolbarSize: toolbar.mainPreferredSize,
            bounds: bounds
        )
        toolbar.place(mainFrame: placement.frame, styleBarBelow: placement.styleBarBelow)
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

    func toolbarDidTapInsertImage() {
        guard !isDismissed, !isCompletingCopy, let rect = selectionRect?.standardized,
              rect.width >= 1, rect.height >= 1 else { return }
        cancelActiveDragIfNeeded()
        // Like Save, hide the screen-saver-level capture window so the native file
        // picker can receive input. The frozen capture and edit state remain intact.
        window?.orderOut(nil)
        defer {
            if !isDismissed {
                lastCursor = nil
                window?.makeKeyAndOrderFront(nil)
                if let textView = activeTextView {
                    window?.makeFirstResponder(textView)
                } else {
                    window?.makeFirstResponder(self)
                }
                if let rect = selectionRect {
                    updateCursorForSelection(at: currentMousePoint, in: rect)
                }
                invalidateInteractiveOverlay()
            }
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP, .gif, .bmp]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "插入图片"
        panel.message = "选择一张本地图片作为截图标注"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, !isDismissed else { return }
        guard let asset = ImageAnnotationAsset.load(from: url), insertImageAnnotation(asset) else {
            let alert = NSAlert()
            alert.messageText = "无法插入图片"
            alert.informativeText = "图片无法读取或格式不受支持，请选择其他图片。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好")
            alert.runModal()
            return
        }
    }

    /// Shared insertion path, separate from the modal picker for deterministic tests.
    @discardableResult
    func insertImageAnnotation(_ asset: ImageAnnotationAsset) -> Bool {
        guard !isDismissed, !isCompletingCopy, let selection = selectionRect,
              let rect = ImageAnnotationGeometry.initialRect(imageSize: asset.size, selection: selection) else {
            return false
        }
        cancelActiveDragIfNeeded()
        commitActiveTextEditor()
        commitActivePolyline()
        clearLiveTextSelection()
        dismissOCRSidePanel()
        if isWatermarkEditMode { toolbarDidToggleWatermarkEdit(false) }
        if activeTool != .none { toolbar.selectTool(.none) }
        let item = AnnotationItem.image(rect: rect, asset: asset)
        guard item.isMeaningful else { return false }
        annotationStore.commitNew(item)
        hoveredAnnotationIndex = isAnnotationDragEnabled ? annotationStore.count - 1 : nil
        hoveredAnnotationHandle = nil
        toolbar.setUndoRedoEnabled(canUndo: annotationStore.canUndo, canRedo: annotationStore.canRedo)
        rebuildCommittedAnnotationsLayer()
        invalidateInteractiveOverlay()
        return true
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

    func toolbarDidStartRecording(format: RecordingFormat, audioSelection: RecordingAudioSelection) {
        guard !isDismissed, !isRequestingMicrophonePermission else { return }
        if format == .mp4 && audioSelection.microphone {
            // A screen-saver-level capture panel must not cover the system TCC
            // permission dialog. Hide it only while requesting first-time access;
            // preserve the selection and restore it if the user declines.
            isRequestingMicrophonePermission = true
            let hideForPrompt = MicrophoneCapture.needsPermissionPrompt
            if hideForPrompt { window?.orderOut(nil) }
            Task { @MainActor [weak self] in
                let granted = await MicrophoneCapture.requestPermission()
                guard let self, !self.isDismissed else { return }
                self.isRequestingMicrophonePermission = false
                guard let overlayWindow = self.window else { return }
                if hideForPrompt {
                    NSApp.activate(ignoringOtherApps: true)
                    overlayWindow.makeKeyAndOrderFront(nil)
                    if let editor = self.activeTextView {
                        overlayWindow.makeFirstResponder(editor)
                    } else {
                        overlayWindow.makeFirstResponder(self)
                    }
                }
                guard overlayWindow.isVisible else { return }
                guard granted else {
                    self.presentRecordingStartError(.microphonePermissionDenied)
                    return
                }
                self.startRecording(format: format, audioSelection: audioSelection)
            }
        } else {
            startRecording(format: format, audioSelection: audioSelection)
        }
    }

    private func startRecording(format: RecordingFormat, audioSelection: RecordingAudioSelection) {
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
            captureSystemAudio: audioSelection.system,
            captureMicrophone: audioSelection.microphone,
            microphoneDeviceID: AppSettings.shared.microphoneDeviceID,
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
        guard !isDismissed, !isCompletingCopy, !isRequestingMicrophonePermission,
              let openPreferences = onOpenPreferences, onFinish != nil else { return }

        let hasEdits = annotationStore.count > 0 || draftAnnotation != nil ||
            activeTextView != nil || !polylineDraftPoints.isEmpty ||
            watermarkOverride != WatermarkSessionOverride()
        if hasEdits {
            // Without a host window there is no safe place to request confirmation.
            guard let hostWindow = window else { return }
            let alert = NSAlert()
            alert.messageText = "打开主界面？"
            alert.informativeText = "本次截图尚未保存，结束截图后将丢失当前编辑内容。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "继续编辑").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "结束截图并打开")
            alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
            NSApp.activate(ignoringOtherApps: true)
            let result = alert.runModal()
            guard !isDismissed else { return }
            guard result == .alertSecondButtonReturn else {
                hostWindow.makeKeyAndOrderFront(nil)
                hostWindow.makeFirstResponder(activeTextView ?? self)
                lastCursor = nil
                return
            }
        }

        toolbarDidTapCancel()
        // Give the high-level capture panel and native menu time to close before
        // bringing the main window forward.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            openPreferences()
        }
    }

}
