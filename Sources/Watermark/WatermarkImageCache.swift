import Cocoa
import ImageIO

/// Thread-safe, mtime + file-size validated cache for user-selected watermark images.
/// Decodes via `CGImageSourceCreateThumbnailAtIndex` capped at 1024 px (orientation-normalized),
/// preventing multi-megapixel images from retaining 100+ MB of static RAM.
final class WatermarkImageCache: @unchecked Sendable {
    static let shared = WatermarkImageCache()
    private static let maxCachedPixelDimension = 1024

    private let lock = NSLock()
    private var path: String?
    private var mtime: Date?
    private var fileSize: Int64?
    private var image: CGImage?

    private init() {}

    func loadImage(path: String) -> CGImage? {
        guard !path.isEmpty else { return nil }
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        let mtime = attrs[.modificationDate] as? Date
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value

        if let mtime, let fileSize {
            if let cached = get(path: path, mtime: mtime, fileSize: fileSize) {
                return cached
            }
        }

        let url = URL(fileURLWithPath: path) as CFURL
        let loadedCG: CGImage? = {
            if let src = CGImageSourceCreateWithURL(url, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
                let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                let maxDim = max(pixelWidth, pixelHeight)
                let needsDownscale = maxDim > Self.maxCachedPixelDimension

                if orientation != 1 || needsDownscale {
                    let targetMax = max(1, min(Self.maxCachedPixelDimension, maxDim > 0 ? maxDim : Self.maxCachedPixelDimension))
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: targetMax
                    ]
                    if let oriented = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) {
                        return oriented
                    }
                } else if let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    return cg
                }
            }
            guard let nsImage = NSImage(contentsOfFile: path) else { return nil }
            var rect = CGRect(origin: .zero, size: nsImage.size)
            return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }()
        guard let cg = loadedCG else { return nil }

        if let mtime, let fileSize {
            set(path: path, mtime: mtime, fileSize: fileSize, image: cg)
        }
        return cg
    }

    func invalidate() {
        lock.withLock {
            path = nil
            mtime = nil
            fileSize = nil
            image = nil
        }
    }

    private func get(path: String, mtime: Date, fileSize: Int64) -> CGImage? {
        lock.withLock {
            if self.path == path && self.mtime == mtime && self.fileSize == fileSize {
                return image
            }
            return nil
        }
    }

    private func set(path: String, mtime: Date, fileSize: Int64, image: CGImage) {
        lock.withLock {
            self.path = path
            self.mtime = mtime
            self.fileSize = fileSize
            self.image = image
        }
    }
}
