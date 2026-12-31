import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// Lazy clipboard PNG/TIFF provider backed by immediate `.userInitiated` background PNG encoding.
/// Eliminates the 70–530 ms main-thread PNG compression stall when tapping Done while guaranteeing
/// the PNG is already ready (or nearly ready) by the time the user presses Cmd+V.
final class LazyPNGClipboardProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let cgImage: CGImage
    private let scaleFactor: CGFloat
    private let lock = NSLock()
    private let tiffLock = NSLock()
    private var encodedPNG: Data?
    private var encodedTIFF: Data?
    private let encodeGroup = DispatchGroup()

    init(
        cgImage: CGImage,
        scaleFactor: CGFloat = 1.0,
        pngEncoder: (@Sendable (CGImage) -> Data?)? = nil
    ) {
        self.cgImage = cgImage
        self.scaleFactor = scaleFactor
        super.init()
        let effectiveScale = scaleFactor
        let encoder: @Sendable (CGImage) -> Data? = pngEncoder ?? { ImageExportHelper.pngData(from: $0, scaleFactor: effectiveScale) }
        let group = encodeGroup
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { group.leave() }
            guard let self = self else { return }
            let data = encoder(cgImage)
            self.lock.lock()
            self.encodedPNG = data
            self.lock.unlock()
        }
    }

    func resolvedPNGData() -> Data? {
        encodeGroup.wait()
        lock.lock()
        defer { lock.unlock() }
        return encodedPNG
    }

    /// Suspends the caller until background PNG encoding settles without blocking a thread.
    func encodedPNGData() async -> Data? {
        await withCheckedContinuation { continuation in
            encodeGroup.notify(queue: .global(qos: .userInitiated)) { [self] in
                continuation.resume(returning: resolvedPNGData())
            }
        }
    }

    func resolvedTIFFData() -> Data? {
        lock.lock()
        if let existing = encodedTIFF {
            lock.unlock()
            return existing
        }
        lock.unlock()

        // Single-flight TIFF generation prevents concurrent pasteboard queries from double-encoding 4K TIFFs.
        tiffLock.lock()
        defer { tiffLock.unlock() }

        lock.lock()
        if let existing = encodedTIFF {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.tiff.identifier as CFString, 1, nil) else {
            return nil
        }
        let dpi = max(1.0, scaleFactor.isFinite ? scaleFactor : 1.0) * 72.0
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFCompression: 5 // LZW lossless compression
            ]
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let out = data as Data

        lock.lock()
        encodedTIFF = out
        lock.unlock()
        return out
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        switch type {
        case .png:
            if let png = resolvedPNGData() {
                item.setData(png, forType: .png)
            }
        case .tiff:
            if let tiff = resolvedTIFFData() {
                item.setData(tiff, forType: .tiff)
            }
        default:
            break
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        ImageExportHelper.clearActiveProviderIfMatches(self)
    }
}

protocol PasteboardClient: AnyObject, Sendable {
    var changeCount: Int { get }
    func clearContents()
    func writeItem(_ item: NSPasteboardItem) -> Bool
    @discardableResult
    func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool
    @discardableResult
    func writeImage(_ image: NSImage) -> Bool
}

private final class SystemPasteboardClient: PasteboardClient, @unchecked Sendable {
    var changeCount: Int { NSPasteboard.general.changeCount }
    func clearContents() { NSPasteboard.general.clearContents() }
    func writeItem(_ item: NSPasteboardItem) -> Bool { NSPasteboard.general.writeObjects([item]) }
    func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
        NSPasteboard.general.setData(data, forType: type)
    }
    func writeImage(_ image: NSImage) -> Bool { NSPasteboard.general.writeObjects([image]) }
}

enum ImageExportHelper {
    private final class ClipboardProviderStore: @unchecked Sendable {
        private let lock = NSLock()
        private var activeProvider: LazyPNGClipboardProvider?
        private var activeChangeCount: Int = -1
        private var copyGeneration: UInt64 = 0
        private var pasteboardClient: PasteboardClient = SystemPasteboardClient()

        func nextCopyGeneration() -> UInt64 {
            lock.withLock {
                copyGeneration &+= 1
                return copyGeneration
            }
        }

        func isCurrentCopyGeneration(_ gen: UInt64) -> Bool {
            lock.withLock { copyGeneration == gen }
        }

        func client() -> PasteboardClient {
            lock.withLock { pasteboardClient }
        }

        func configureClient(_ client: PasteboardClient?) {
            lock.withLock {
                pasteboardClient = client ?? SystemPasteboardClient()
                activeProvider = nil
                activeChangeCount = -1
            }
        }

        func set(provider: LazyPNGClipboardProvider, changeCount: Int) {
            lock.lock()
            activeProvider = provider
            activeChangeCount = changeCount
            lock.unlock()
        }

        func take() -> (LazyPNGClipboardProvider?, Int) {
            lock.lock()
            let result = (activeProvider, activeChangeCount)
            activeProvider = nil
            activeChangeCount = -1
            lock.unlock()
            return result
        }

        func clearIfMatches(_ provider: LazyPNGClipboardProvider) {
            lock.lock()
            if activeProvider === provider {
                activeProvider = nil
                activeChangeCount = -1
            }
            lock.unlock()
        }
    }

    private static let providerStore = ClipboardProviderStore()

    static func installStagedFile(_ stagingURL: URL, at destinationURL: URL) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: stagingURL)
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: destinationURL)
        }
    }

    static func configurePasteboardForTesting(_ client: PasteboardClient?) {
        providerStore.configureClient(client)
    }

    private static func formattedTimestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    /// Starts PNG encoding off-main, but only replaces the pasteboard after valid bytes
    /// exist. This preserves the previous clipboard and truthful success reporting if
    /// encoding fails; the pasteboard itself is still populated lazily on paste.
    @discardableResult
    static func copyToClipboard(
        _ cgImage: CGImage,
        scaleFactor: CGFloat = 2.0,
        pngEncoder: (@Sendable (CGImage) -> Data?)? = nil
    ) -> Bool {
        _ = providerStore.nextCopyGeneration()
        let pb = providerStore.client()
        let provider = LazyPNGClipboardProvider(
            cgImage: cgImage,
            scaleFactor: scaleFactor,
            pngEncoder: pngEncoder
        )
        // Do not clear the user's pasteboard or report success until encoding has
        // actually produced bytes. The encode still starts off-main in the provider;
        // this gate only waits for that already-running work to settle.
        guard let pngData = provider.resolvedPNGData() else { return false }
        let item = NSPasteboardItem()
        let registered = item.setDataProvider(provider, forTypes: [.png, .tiff])
        pb.clearContents()

        if registered && pb.writeItem(item) {
            providerStore.set(provider: provider, changeCount: pb.changeCount)
            return true
        }

        // Fallback to the already encoded bytes if the pasteboard declined the lazy item.
        return pb.setData(pngData, forType: .png)
    }

    /// Non-blocking UI entry point: encodes off-main, then writes the pasteboard and reports
    /// success only after bytes actually exist. Cancelled or superseded tasks never touch the clipboard.
    @MainActor
    @discardableResult
    static func copyToClipboardWhenReady(
        _ cgImage: CGImage,
        scaleFactor: CGFloat = 2.0,
        pngEncoder: (@Sendable (CGImage) -> Data?)? = nil,
        shouldCommit: (@MainActor () -> Bool)? = nil,
        completion: @escaping @MainActor (Bool) -> Void
    ) -> Task<Void, Never> {
        let generation = providerStore.nextCopyGeneration()
        let provider = LazyPNGClipboardProvider(
            cgImage: cgImage,
            scaleFactor: scaleFactor,
            pngEncoder: pngEncoder
        )
        return Task { @MainActor in
            let pngData = await provider.encodedPNGData()
            guard !Task.isCancelled,
                  providerStore.isCurrentCopyGeneration(generation),
                  shouldCommit?() ?? true else {
                return
            }
            guard let pngData else {
                completion(false)
                return
            }
            let pb = providerStore.client()
            let item = NSPasteboardItem()
            let registered = item.setDataProvider(provider, forTypes: [.png, .tiff])
            pb.clearContents()
            if registered, pb.writeItem(item) {
                providerStore.set(provider: provider, changeCount: pb.changeCount)
                completion(true)
            } else {
                completion(pb.setData(pngData, forType: .png))
            }
        }
    }

    /// Materializes any pending lazy PNG into the system pasteboard before app termination
    /// so quitting WeSnap never loses the most recently copied screenshot.
    static func flushPendingClipboardIfNeeded() {
        let (provider, expectedChangeCount) = providerStore.take()
        guard let provider = provider else { return }
        let pb = providerStore.client()
        guard pb.changeCount == expectedChangeCount else { return }
        if let pngData = provider.resolvedPNGData() {
            pb.clearContents()
            pb.setData(pngData, forType: .png)
        }
    }

    fileprivate static func clearActiveProviderIfMatches(_ provider: LazyPNGClipboardProvider) {
        providerStore.clearIfMatches(provider)
    }

    /// Direct ImageIO PNG encoding with proper DPI / pHYs metadata so Retina captures paste and open at 1× logical size.
    static func pngData(from cgImage: CGImage, scaleFactor: CGFloat = 1.0) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let safeScale = (scaleFactor.isFinite && scaleFactor > 0) ? scaleFactor : 1.0
        let dpi = 72.0 * safeScale
        let ppm = Int((dpi / 0.0254).rounded())
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGXPixelsPerMeter: ppm,
                kCGImagePropertyPNGYPixelsPerMeter: ppm
            ]
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    enum SaveError: LocalizedError {
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .encodingFailed:
                return "无法将截图编码为 PNG，请重试或释放部分内存。"
            }
        }
    }

    /// Testable PNG file write shared by every save-panel entry point.
    static func writePNG(_ cgImage: CGImage, scaleFactor: CGFloat = 1.0, to url: URL) throws {
        guard let data = pngData(from: cgImage, scaleFactor: scaleFactor) else { throw SaveError.encodingFailed }
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    private static func showSaveError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "保存图片失败"
        alert.informativeText = "\(error.localizedDescription)\n请检查目标目录权限和可用磁盘空间。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @MainActor
    @discardableResult
    static func saveWithPanel(_ cgImage: CGImage, scaleFactor: CGFloat = 2.0, defaultPrefix: String = "WeSnap") -> Bool {
        let defaultName = "\(defaultPrefix)_\(formattedTimestamp()).png"

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try writePNG(cgImage, scaleFactor: scaleFactor, to: url)
                return true
            } catch {
                showSaveError(error)
                return false
            }
        }
        return false
    }
}
