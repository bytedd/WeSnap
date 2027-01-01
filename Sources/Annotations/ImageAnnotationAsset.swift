import Cocoa
import ImageIO

/// Decoded, immutable bitmap owned by the annotation, not a reference to its source file.
/// Undo/redo, duplicate, preview and recording can all reuse the same pixel storage.
struct ImageAnnotationAsset: Equatable {
    let cgImage: CGImage
    private let identity = UUID()

    init(cgImage: CGImage) { self.cgImage = cgImage }

    static func == (lhs: ImageAnnotationAsset, rhs: ImageAnnotationAsset) -> Bool {
        lhs.identity == rhs.identity
    }

    var size: CGSize {
        CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
    }

    /// Decode locally with ImageIO; preserve alpha and orientation, and bound the memory
    /// spent on exceptionally large images. Animated images contribute their first frame.
    static func load(from url: URL) -> ImageAnnotationAsset? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let maxDimension = max(pixelWidth, pixelHeight)
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let image: CGImage?
        if orientation == 1, maxDimension <= 4096 {
            // Avoid resampling small images and retain their original alpha channel.
            let decodeOptions: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            image = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary)
        } else {
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxDimension, 4096),
                kCGImageSourceShouldCacheImmediately: true
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
        }
        guard let image, image.width > 0, image.height > 0,
              let ctx = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: WeSnapTheme.sRGBColorSpace,
                                  bitmapInfo: AnnotationRenderer.bitmapInfo) else { return nil }
        // Materialize the file-backed provider now. A renamed, deleted or overwritten
        // source file cannot change an annotation or any subsequent undo/redo/export.
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.clear(rect)
        ctx.draw(image, in: rect)
        guard let decoded = ctx.makeImage() else { return nil }
        return ImageAnnotationAsset(cgImage: decoded)
    }
}

/// Aspect-ratio preserving image placement and manipulation in AppKit view coordinates.
enum ImageAnnotationGeometry {
    static func initialRect(imageSize: CGSize, selection: CGRect) -> CGRect? {
        let clip = selection.standardized
        guard imageSize.width > 0, imageSize.height > 0,
              !clip.isNull, !clip.isInfinite, clip.width >= 1, clip.height >= 1 else { return nil }
        let cap = min(320, max(imageSize.width, imageSize.height))
        let preferred = max(24, cap)
        let scale = min(preferred / max(imageSize.width, imageSize.height),
                        min(clip.width * 0.6 / imageSize.width, clip.height * 0.6 / imageSize.height))
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: clip.midX - size.width / 2, y: clip.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func clampedRect(_ proposed: CGRect, within selection: CGRect?) -> CGRect {
        let rect = proposed.standardized
        guard let clip = selection?.standardized, !clip.isNull, !clip.isInfinite,
              clip.width > 0, clip.height > 0, rect.width > 0, rect.height > 0 else { return rect }
        // The user may have shrunk the selection since placing the image. In that case
        // fit it back inside proportionally before clamping the new position.
        let scale = min(1, min(clip.width / rect.width, clip.height / rect.height))
        let width = rect.width * scale, height = rect.height * scale
        return CGRect(x: max(clip.minX, min(rect.midX - width / 2, clip.maxX - width)),
                      y: max(clip.minY, min(rect.midY - height / 2, clip.maxY - height)),
                      width: width, height: height)
    }

    static func resizedRect(_ rawRect: CGRect, handle: AnnotationHandle,
                            dragPoint: CGPoint, within selection: CGRect?) -> CGRect {
        let rect = clampedRect(rawRect, within: selection)
        guard rect.width > 0, rect.height > 0 else { return rawRect }
        let anchor: CGPoint
        let direction: CGPoint
        switch handle {
        case .rectTopLeft:
            anchor = CGPoint(x: rect.maxX, y: rect.minY)
            direction = CGPoint(x: -1, y: 1)
        case .rectTopRight:
            anchor = CGPoint(x: rect.minX, y: rect.minY)
            direction = CGPoint(x: 1, y: 1)
        case .rectBottomRight:
            anchor = CGPoint(x: rect.minX, y: rect.maxY)
            direction = CGPoint(x: 1, y: -1)
        case .rectBottomLeft:
            anchor = CGPoint(x: rect.maxX, y: rect.maxY)
            direction = CGPoint(x: -1, y: -1)
        default: return rawRect
        }
        // Project the cursor onto the diagonal from the opposite corner. This avoids
        // distorted rectangles and flipping when the cursor crosses the anchor.
        let diagonalX = rect.width * direction.x
        let diagonalY = rect.height * direction.y
        let denominator = diagonalX * diagonalX + diagonalY * diagonalY
        let projected = ((dragPoint.x - anchor.x) * diagonalX +
                         (dragPoint.y - anchor.y) * diagonalY) / denominator
        let minScale = min(1, 16 / max(rect.width, rect.height))
        var maxScale = CGFloat.greatestFiniteMagnitude
        if let clip = selection?.standardized, !clip.isNull, !clip.isInfinite {
            let availableX = direction.x < 0 ? anchor.x - clip.minX : clip.maxX - anchor.x
            let availableY = direction.y < 0 ? anchor.y - clip.minY : clip.maxY - anchor.y
            maxScale = max(0, min(availableX / rect.width, availableY / rect.height))
        }
        let scale = min(maxScale, max(minScale, projected))
        guard scale.isFinite, scale > 0 else { return rect }
        let width = rect.width * scale, height = rect.height * scale
        return CGRect(x: direction.x < 0 ? anchor.x - width : anchor.x,
                      y: direction.y < 0 ? anchor.y - height : anchor.y,
                      width: width, height: height)
    }
}
