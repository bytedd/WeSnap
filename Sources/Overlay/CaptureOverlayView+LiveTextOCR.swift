import Cocoa

extension CaptureOverlayView {
    // MARK: - Live-Text Background OCR & Direct Image Selection

    /// Starts a single background full-screen Vision OCR pass when the overlay is presented
    /// so subsequent selection moves/resizes reuse the cached lines in O(N) (<0.2 ms).
    func startFullScreenBackgroundOCRIfNeeded() {
        guard !fullScreenOCRStarted, !isDismissed else { return }
        fullScreenOCRStarted = true
        cleanupTokens.fullScreenOCRToken = OCREngine.shared.recognizeTextLayout(
            in: captured.cgImage,
            priority: .background
        ) { [weak self] result in
            guard let self = self, !self.isDismissed else { return }
            if case .success(let lines) = result {
                self.fullScreenOCRLines = lines
                self.fullScreenOCRCompleted = true
                if let rect = self.selectionRect?.standardized, !self.liveTextCompleted, self.privacyMasks.isEmpty {
                    self.applyFullScreenOCRCache(for: rect)
                }
            }
        }
    }

    func safeOCRImage() -> CGImage? {
        guard let rect = selectionRect?.standardized else { return nil }
        // OCR must never read behind a privacy mask. An empty mosaic cache makes
        // the renderer use its opaque fail-closed fallback, even for pixel mosaic.
        return AnnotationRenderer.renderCroppedImage(
            baseImage: captured.cgImage,
            viewSize: bounds.size,
            scaleFactor: captured.scaleFactor,
            selectionRect: rect,
            annotations: privacyMasks,
            pixelatedCache: [:]
        )
    }

    func refreshOCRForPrivacyChange() {
        dismissOCRSidePanel()
        resetLiveTextLayout()
        if privacyMasks.isEmpty {
            triggerBackgroundLiveTextOCR()
        }
    }

    func normalizedPoint(for viewPt: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: max(0, min(1, (viewPt.x - rect.minX) / max(1, rect.width))),
            y: max(0, min(1, (viewPt.y - rect.minY) / max(1, rect.height)))
        )
    }

    func viewRect(for normRect: CGRect, in rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX + normRect.minX * rect.width,
            y: rect.minY + normRect.minY * rect.height,
            width: normRect.width * rect.width,
            height: normRect.height * rect.height
        )
    }

    func isHoveringLiveText(at pt: CGPoint, in rect: CGRect) -> Bool {
        guard activeTool == .none, !liveTextLines.isEmpty, rect.contains(pt) else { return false }
        let normPt = normalizedPoint(for: pt, in: rect)
        return OCRTextSelectionHelper.hitTestLine(at: normPt, in: liveTextLines) != nil
    }

    func clearLiveTextSelection() {
        liveTextSelectedText = ""
        liveTextHighlightRects.removeAll()
        copyTextPillButton?.removeFromSuperview()
        copyTextPillButton = nil
    }

    func resetLiveTextLayout() {
        liveTextDebounceWorkItem?.cancel()
        liveTextDebounceWorkItem = nil
        cleanupTokens.liveTextOCRToken?.cancel()
        cleanupTokens.liveTextOCRToken = nil
        liveTextRequestID = UUID()
        liveTextCompleted = false
        liveTextPending = false
        liveTextLines.removeAll()
        clearLiveTextSelection()
    }

    func applyFullScreenOCRCache(for rect: CGRect) {
        liveTextDebounceWorkItem?.cancel()
        liveTextDebounceWorkItem = nil
        cleanupTokens.liveTextOCRToken?.cancel()
        cleanupTokens.liveTextOCRToken = nil

        let normCrop = CGRect(
            x: rect.minX / max(1, bounds.width),
            y: rect.minY / max(1, bounds.height),
            width: rect.width / max(1, bounds.width),
            height: rect.height / max(1, bounds.height)
        )
        liveTextLines = OCRTextSelectionHelper.filterLines(fullScreenOCRLines, toNormalizedCrop: normCrop)
        liveTextCompleted = true
        liveTextPending = false
        if rect.contains(currentMousePoint) {
            updateCursorForSelection(at: currentMousePoint, in: rect)
        }
    }

    func triggerBackgroundLiveTextOCR() {
        resetLiveTextLayout()
        guard privacyMasks.isEmpty, let rect = selectionRect?.standardized, rect.width >= 20, rect.height >= 16 else {
            return
        }

        // O(N) (<0.2 ms) spatial reuse when full-screen OCR cache is ready.
        if fullScreenOCRCompleted {
            applyFullScreenOCRCache(for: rect)
            return
        }

        // 150 ms debounce + cooperative cancellation if full-screen OCR is still running.
        let reqID = liveTextRequestID
        liveTextPending = true
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isDismissed, self.liveTextRequestID == reqID else { return }
            guard self.privacyMasks.isEmpty else {
                self.liveTextPending = false
                return
            }
            guard let currentRect = self.selectionRect?.standardized,
                  currentRect.width >= 20, currentRect.height >= 16 else {
                self.liveTextPending = false
                return
            }
            if self.fullScreenOCRCompleted {
                self.applyFullScreenOCRCache(for: currentRect)
                return
            }
            // Background OCR must not commit/interrupt an in-progress text annotation.
            guard let cleanImage = self.renderedFinalImage(includeAnnotations: false, commitActiveText: false) else {
                self.liveTextPending = false
                return
            }
            self.cleanupTokens.liveTextOCRToken = OCREngine.shared.recognizeTextLayout(in: cleanImage) { [weak self] result in
                guard let self = self, !self.isDismissed, self.liveTextRequestID == reqID else { return }
                self.liveTextPending = false
                if case .success(let lines) = result {
                    self.liveTextLines = lines
                    self.liveTextCompleted = true
                    if let r = self.selectionRect?.standardized, r.contains(self.currentMousePoint) {
                        self.updateCursorForSelection(at: self.currentMousePoint, in: r)
                    }
                }
            }
        }
        liveTextDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    func showCopyTextPill(near rects: [CGRect]) {
        copyTextPillButton?.removeFromSuperview()
        copyTextPillButton = nil
        guard let lastRect = rects.last else { return }

        let btn = NSButton(title: "复制文字", target: self, action: #selector(copySelectedLiveTextTapped))
        btn.isBordered = false
        btn.wantsLayer = true
        btn.appearance = NSAppearance(named: .aqua)
        btn.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        btn.attributedTitle = NSAttributedString(
            string: "复制文字",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        btn.layer?.backgroundColor = weChatGreen.cgColor
        btn.layer?.cornerRadius = 14
        btn.shadow = {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowBlurRadius = 8
            s.shadowColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.25)
            return s
        }()

        let pillW: CGFloat = 84
        let pillH: CGFloat = 28
        var px = lastRect.maxX - pillW
        px = max(10, min(px, bounds.width - pillW - 10))
        var py = lastRect.minY - pillH - 6
        if py < 10 || toolbar.visibleChromeFrames.contains(where: { $0.intersects(CGRect(x: px, y: py, width: pillW, height: pillH)) }) {
            py = min(bounds.height - pillH - 10, (rects.first?.maxY ?? lastRect.maxY) + 6)
        }
        btn.frame = NSRect(x: px, y: py, width: pillW, height: pillH)
        addSubview(btn, positioned: .below, relativeTo: toolbar)
        copyTextPillButton = btn
    }

    @objc private func copySelectedLiveTextTapped() {
        let text = liveTextSelectedText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
            clearLiveTextSelection()
            invalidateInteractiveOverlay()
        }
    }

    func showOCRSidePanel(beside rect: CGRect, precomputedLines: [OCRRecognizedLine]?, fallbackImage: CGImage?) {
        dismissOCRSidePanel()

        let frame = CaptureOverlayGeometry.ocrSidePanelFrame(
            beside: rect,
            bounds: bounds,
            avoiding: toolbar.visibleChromeFrames
        )
        let panel = OCRSidePanelView(frame: frame)
        panel.onClose = { [weak self] in
            self?.dismissOCRSidePanel()
        }
        addSubview(panel, positioned: .below, relativeTo: toolbar)
        ocrSidePanel = panel
        if let precomputed = precomputedLines {
            panel.displayPrecomputedLines(precomputed)
        } else if let image = fallbackImage {
            panel.runOCR(on: image)
        }
    }

    func dismissOCRSidePanel() {
        ocrSidePanel?.cancelActiveOCR()
        ocrSidePanel?.removeFromSuperview()
        ocrSidePanel = nil
        window?.makeFirstResponder(self)
    }
}
