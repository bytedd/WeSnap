import Cocoa

extension AnnotationRenderer {
    /// Renders the final cropped Retina CGImage, optionally with annotations and watermark composited.
    /// Uses an O(1) zero-copy `CGImage.cropping(to:)` fast path whenever no annotations or watermark need compositing.
    static func renderCroppedImage(
        baseImage: CGImage,
        viewSize: CGSize,
        scaleFactor: CGFloat,
        selectionRect: CGRect,
        annotations: [AnnotationItem],
        pixelatedCache: [Int: CGImage],
        includeAnnotations: Bool = true,
        watermarkConfig: WatermarkConfig? = nil,
        watermarkOverride: WatermarkSessionOverride? = nil
    ) -> CGImage? {
        let rect = selectionRect.standardized.intersection(CGRect(origin: .zero, size: viewSize))
        guard rect.width >= 1, rect.height >= 1 else { return nil }

        // When both mask kinds coexist, rebuild mosaic caches from a source that already
        // contains the solid cover. This prevents a block straddling a solid boundary from
        // carrying an average derived from the original protected pixels into visible output.
        var effectivePixelatedCache = pixelatedCache
        if includeAnnotations {
            let solidMasks = annotations.filter {
                if case .solidMask = $0 { return true }
                return false
            }
            let mosaicBlockSizes = Set(annotations.compactMap { item -> Int? in
                if case .mosaic(_, _, let blockSize) = item { return Int(blockSize.rounded()) }
                return nil
            }).intersection(pixelatedCache.keys)
            if !solidMasks.isEmpty, !mosaicBlockSizes.isEmpty {
                let sanitized = makeSanitizedMosaicSource(
                    from: baseImage, viewSize: viewSize, solidMasks: solidMasks
                )
                for size in mosaicBlockSizes {
                    effectivePixelatedCache[size] = sanitized.flatMap {
                        makePixelatedImage(from: $0, blockSize: CGFloat(size),
                                           scaleFactor: CGFloat(baseImage.width) / viewSize.width)
                    }
                }
            }
        }

        let pixelW = max(1, Int((rect.width * scaleFactor).rounded()))
        let pixelH = max(1, Int((rect.height * scaleFactor).rounded()))
        let shouldDrawWatermark = (watermarkConfig != nil)

        // Zero-copy fast path: when no annotations and no watermark are drawn and baseImage matches viewSize * scaleFactor,
        // crop directly from the immutable CGImage backing store (0 extra bitmap allocation, ~100x faster).
        if (!includeAnnotations || annotations.isEmpty) && !shouldDrawWatermark,
           viewSize.width > 0, viewSize.height > 0 {
            let scaleX = CGFloat(baseImage.width) / viewSize.width
            let scaleY = CGFloat(baseImage.height) / viewSize.height
            if abs(scaleX - scaleFactor) < 0.05 && abs(scaleY - scaleFactor) < 0.05 {
                let cropX = max(0, min(baseImage.width - 1, Int((rect.minX * scaleX).rounded())))
                let cropYTop = max(0, min(baseImage.height - 1, Int(((viewSize.height - rect.maxY) * scaleY).rounded())))
                let clampedW = max(1, min(baseImage.width - cropX, pixelW))
                let clampedH = max(1, min(baseImage.height - cropYTop, pixelH))
                if let cropped = baseImage.cropping(to: CGRect(x: cropX, y: cropYTop, width: clampedW, height: clampedH)) {
                    return cropped
                }
            }
        }

        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scaleFactor, y: scaleFactor)
        ctx.translateBy(x: -rect.origin.x, y: -rect.origin.y)

        let fullBounds = CGRect(origin: .zero, size: viewSize)
        ctx.draw(baseImage, in: fullBounds)

        ctx.clip(to: rect)
        if includeAnnotations {
            drawAnnotations(annotations, in: ctx, viewBounds: fullBounds, pixelatedCache: effectivePixelatedCache)
        }
        if let wmConfig = watermarkConfig {
            WatermarkRenderer.draw(config: wmConfig, override: watermarkOverride, in: ctx, canvasRect: rect)
        }

        return ctx.makeImage()
    }

    /// Pre-renders selection-local non-mask annotations (rectangle, ellipse, arrow, brush, text, emoji, image)
    /// into a tight premultiplied BGRA ROI overlay for zero-overhead per-frame compositing during GIF/MP4 recording.
    /// Computes the analytical union of item bounds first to avoid allocating a full 4K 33 MB staging buffer.
    static func makeOverlayBGRA(
        items: [AnnotationItem],
        selectionSize: CGSize,
        pixelSize: CGSize
    ) -> WatermarkRenderer.CachedBGRAOverlay? {
        guard !items.isEmpty,
              selectionSize.width >= 1, selectionSize.height >= 1,
              pixelSize.width >= 1, pixelSize.height >= 1 else { return nil }
        let w = max(1, Int(pixelSize.width.rounded()))
        let h = max(1, Int(pixelSize.height.rounded()))
        let scaleX = CGFloat(w) / selectionSize.width
        let scaleY = CGFloat(h) / selectionSize.height
        let localBounds = CGRect(origin: .zero, size: selectionSize)

        var unionLogical = CGRect.null
        for item in items {
            let pad = item.renderPadding
            let expanded = item.boundingRect().insetBy(dx: -pad, dy: -pad)
            unionLogical = unionLogical.isNull ? expanded : unionLogical.union(expanded)
        }
        let clippedLogical = unionLogical.intersection(localBounds)
        guard !clippedLogical.isNull, clippedLogical.width > 0, clippedLogical.height > 0 else {
            return WatermarkRenderer.CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }

        let stageCol0 = max(0, Int(floor(clippedLogical.minX * scaleX)) - 2)
        let stageCol1 = min(w, Int(ceil(clippedLogical.maxX * scaleX)) + 2)
        let stageRow0 = max(0, h - Int(ceil(clippedLogical.maxY * scaleY)) - 2)
        let stageRow1 = min(h, h - Int(floor(clippedLogical.minY * scaleY)) + 2)

        let stageW = stageCol1 - stageCol0
        let stageH = stageRow1 - stageRow0
        guard stageW > 0, stageH > 0 else {
            return WatermarkRenderer.CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }

        let stageBottomUserY = CGFloat(h - stageRow1)
        var stageBytes = [UInt8](repeating: 0, count: stageW * stageH * 4)
        let rendered: Bool = stageBytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: stageW,
                    height: stageH,
                    bitsPerComponent: 8,
                    bytesPerRow: stageW * 4,
                    space: WeSnapTheme.sRGBColorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.interpolationQuality = .high
            ctx.translateBy(x: -CGFloat(stageCol0), y: -stageBottomUserY)
            ctx.scaleBy(x: scaleX, y: scaleY)
            ctx.clip(to: localBounds)
            drawAnnotations(items, in: ctx, viewBounds: localBounds, pixelatedCache: [:])
            return true
        }
        guard rendered else { return nil }

        var minX = stageW, minY = stageH, maxX = -1, maxY = -1
        stageBytes.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for y in 0..<stageH {
                let rowOff = y * stageW * 4
                for x in 0..<stageW {
                    if ptr[rowOff + x * 4 + 3] != 0 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        if maxX < minX || maxY < minY {
            return WatermarkRenderer.CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }
        let roiW = maxX - minX + 1
        let roiH = maxY - minY + 1
        let roiRowBytes = roiW * 4
        let stageRowBytes = stageW * 4
        var compact = [UInt8](repeating: 0, count: roiH * roiRowBytes)
        stageBytes.withUnsafeBytes { srcRaw in
            compact.withUnsafeMutableBytes { dstRaw in
                guard let sPtr = srcRaw.baseAddress, let dPtr = dstRaw.baseAddress else { return }
                for dy in 0..<roiH {
                    let srcOff = (minY + dy) * stageRowBytes + minX * 4
                    let dstOff = dy * roiRowBytes
                    memcpy(dPtr + dstOff, sPtr + srcOff, roiRowBytes)
                }
            }
        }
        return WatermarkRenderer.CachedBGRAOverlay(
            bytes: compact,
            width: w,
            height: h,
            roiX0: stageCol0 + minX,
            roiY0: stageRow0 + minY,
            roiX1: stageCol0 + maxX + 1,
            roiY1: stageRow0 + maxY + 1
        )
    }
}
