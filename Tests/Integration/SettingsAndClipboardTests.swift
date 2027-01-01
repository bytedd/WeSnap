import Cocoa
import ImageIO

@MainActor
private final class MenuBarVisibilityEvents {
    var values: [Bool] = []
}

private final class FakePasteboardClient: PasteboardClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount = 1
    var declineLazyItem = false
    var declineData = false
    private(set) var lastWrittenItem: NSPasteboardItem?
    private(set) var storedData: [NSPasteboard.PasteboardType: Data] = [:]
    private(set) var storedImages: [NSImage] = []

    var changeCount: Int {
        lock.withLock { _changeCount }
    }

    func simulateExternalUserCopy(text: String) {
        lock.withLock {
            _changeCount += 1
            lastWrittenItem = nil
            storedData = [.string: Data(text.utf8)]
        }
    }

    func clearContents() {
        lock.withLock {
            _changeCount += 1
            lastWrittenItem = nil
            storedData.removeAll()
            storedImages.removeAll()
        }
    }

    func writeItem(_ item: NSPasteboardItem) -> Bool {
        lock.withLock {
            if declineLazyItem { return false }
            _changeCount += 1
            lastWrittenItem = item
            return true
        }
    }

    @discardableResult
    func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
        lock.withLock {
            _changeCount += 1
            if declineData { return false }
            storedData[type] = data
            return true
        }
    }

    @discardableResult
    func writeImage(_ image: NSImage) -> Bool {
        lock.withLock {
            _changeCount += 1
            storedImages.append(image)
            return true
        }
    }
}

enum SettingsAndClipboardTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.integration, "Clipboard: rejected lazy and direct writes report failure") {
            let fake = FakePasteboardClient()
            fake.declineLazyItem = true
            fake.declineData = true
            ImageExportHelper.configurePasteboardForTesting(fake)
            defer { ImageExportHelper.configurePasteboardForTesting(nil) }
            let img = makeCanvas(width: 16, height: 16, fill: .white)
            expect(!ImageExportHelper.copyToClipboard(img), "Copy must not return success when pasteboard rejects writes")
        }

        r.register(.integration, "AppSettings: defaults, persistence round-trip, corrupt JSON recovery, notifications & thread safety") {
            let suiteName = "com.wesnap.settings.int.\(UUID().uuidString)"
            let defaults = try require(UserDefaults(suiteName: suiteName))
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

            AppSettings.shared.configureStorageForTesting(defaults)
            expect(!AppSettings.shared.recordSystemAudio, "recordSystemAudio must default OFF")
            expect(AppSettings.shared.doubleClickCompletesCapture && AppSettings.shared.returnCompletesCapture,
                   "Completion shortcuts must default ON")
            AppSettings.shared.doubleClickCompletesCapture = false
            AppSettings.shared.returnCompletesCapture = true
            AppSettings.shared.configureStorageForTesting(defaults)
            expect(!AppSettings.shared.doubleClickCompletesCapture && AppSettings.shared.returnCompletesCapture,
                   "Double-click preference persists independently")
            AppSettings.shared.returnCompletesCapture = false
            AppSettings.shared.configureStorageForTesting(defaults)
            expect(!AppSettings.shared.doubleClickCompletesCapture && !AppSettings.shared.returnCompletesCapture,
                   "Both completion preferences survive a cache reload")
            expect(!AppSettings.shared.recordMicrophone, "recordMicrophone must default OFF")
            expect(AppSettings.shared.microphoneDeviceID == nil, "Default input device follows system")
            expect(!AppSettings.shared.solidMosaicMode, "solidMosaicMode must default OFF")
            expect(AppSettings.shared.isAnnotationDragEnabled, "isAnnotationDragEnabled must default ON")
            expect(AppSettings.shared.showMainWindowOnLaunch, "showMainWindowOnLaunch must default ON")
            expect(AppSettings.shared.showMenuBarIcon, "showMenuBarIcon must default ON")

            // Notification emission on watermark change
            final class AtomicCounter: @unchecked Sendable {
                private let lock = NSLock()
                private var value = 0
                func increment() { lock.withLock { value += 1 } }
                var count: Int { lock.withLock { value } }
            }
            let notifCounter = AtomicCounter()
            let token = NotificationCenter.default.addObserver(
                forName: AppSettings.watermarkConfigDidChangeNotification,
                object: nil,
                queue: nil
            ) { _ in
                notifCounter.increment()
            }
            defer { NotificationCenter.default.removeObserver(token) }

            var customWM = WatermarkConfig.default
            customWM.enabledForScreenshot = true
            customWM.kind = .emoji
            customWM.emoji = "🚀"
            AppSettings.shared.watermarkConfig = customWM
            AppSettings.shared.solidMosaicMode = true
            AppSettings.shared.recordSystemAudio = true
            AppSettings.shared.recordMicrophone = true
            AppSettings.shared.microphoneDeviceID = "test-device"
            expectEqual(notifCounter.count, 1, "Updating watermarkConfig must post watermarkConfigDidChangeNotification")

            // Reload from same UserDefaults suite verifies persistence round-trip
            AppSettings.shared.configureStorageForTesting(defaults)
            expect(AppSettings.shared.solidMosaicMode)
            expect(AppSettings.shared.recordSystemAudio)
            expect(AppSettings.shared.recordMicrophone)
            expectEqual(AppSettings.shared.microphoneDeviceID, "test-device")
            AppSettings.shared.recordMicrophone = false
            AppSettings.shared.microphoneDeviceID = nil
            expectEqual(AppSettings.shared.recordingAudioSelection, .systemOnly)
            expectEqual(AppSettings.shared.watermarkConfig.kind, .emoji)
            expectEqual(AppSettings.shared.watermarkConfig.emoji, "🚀")

            // The menu-bar OFF->ON format memory must survive relaunch, not just the live all-off config.
            let remembered = WatermarkFormatMask(screenshot: true, gif: false, video: true)
            AppSettings.shared.rememberedWatermarkFormatMask = remembered
            AppSettings.shared.configureStorageForTesting(defaults)
            expectEqual(AppSettings.shared.rememberedWatermarkFormatMask, remembered,
                        "Granular watermark selection must survive restart while the global toggle is off")
            AppSettings.shared.rememberedWatermarkFormatMask = nil
            AppSettings.shared.configureStorageForTesting(defaults)
            expect(AppSettings.shared.rememberedWatermarkFormatMask == nil)

            // Corrupt watermark JSON must gracefully fall back to .default
            defaults.set(Data("{invalid-json".utf8), forKey: "WeSnap.WatermarkConfig")
            AppSettings.shared.configureStorageForTesting(defaults)
            expectEqual(AppSettings.shared.watermarkConfig, .default, "Corrupt watermark JSON must recover to .default")

            // Menu bar visibility callback fires from both main & background thread
            let visibilityEvents = MenuBarVisibilityEvents()
            AppSettings.shared.onMenuBarVisibilityChanged = { visibilityEvents.values.append($0) }
            AppSettings.shared.showMenuBarIcon = false
            expectEqual(visibilityEvents.values, [false])
            DispatchQueue.global(qos: .userInitiated).async {
                AppSettings.shared.showMenuBarIcon = true
            }
            expectEventually(timeout: 1.0, "Background showMenuBarIcon update must deliver callback on MainActor") {
                visibilityEvents.values == [false, true]
            }

            // Concurrent read/write stress verifies NSLock thread safety without data race.
            let group = DispatchGroup()
            for i in 0..<8 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    for j in 0..<50 {
                        AppSettings.shared.isAnnotationDragEnabled = ((i + j) % 2 == 0)
                        _ = AppSettings.shared.isAnnotationDragEnabled
                        _ = AppSettings.shared.watermarkConfig
                    }
                    group.leave()
                }
            }
            let waitResult = group.wait(timeout: .now() + 5.0)
            expectEqual(waitResult, .success, "Concurrent AppSettings read/write must complete cleanly")
        }

        r.register(.integration, "ImageExportHelper: PNG/TIFF encoding, deterministic lazy clipboard, quit flush & no-clobber guard") {
            // 1. Direct ImageIO PNG encode/decode round-trip
            let img = makeCanvas(width: 120, height: 80, fill: .systemGreen)
            let pngData = try require(ImageExportHelper.pngData(from: img))
            expect(pngData.count > 100)
            let expectedMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            expectEqual(Array(pngData.prefix(8)), expectedMagic, "PNG output must start with valid PNG magic bytes")
            let src = try require(CGImageSourceCreateWithData(pngData as CFData, nil))
            let decoded = try require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            expectEqual(decoded.width, 120)
            expectEqual(decoded.height, 80)

            // 2. LazyPNGClipboardProvider delivers both PNG and TIFF cleanly
            let provider = LazyPNGClipboardProvider(cgImage: img)
            let item = NSPasteboardItem()
            provider.pasteboard(nil, item: item, provideDataForType: .png)
            provider.pasteboard(nil, item: item, provideDataForType: .tiff)
            let lazyPNG = try require(item.data(forType: .png))
            let lazyTIFF = try require(item.data(forType: .tiff))
            expectEqual(Array(lazyPNG.prefix(8)), expectedMagic)
            expect(lazyTIFF.count > 100, "TIFF provider must populate valid TIFF bytes")
            let tiffSrc = try require(CGImageSourceCreateWithData(lazyTIFF as CFData, nil))
            let tiffDecoded = try require(CGImageSourceCreateImageAtIndex(tiffSrc, 0, nil))
            expectEqual(tiffDecoded.width, 120)
            expectEqual(tiffDecoded.height, 80)

            // 3. Deterministic copyToClipboard + flushPendingClipboardIfNeeded via FakePasteboardClient (0 pboard XPC flakiness!)
            let fakePB = FakePasteboardClient()
            ImageExportHelper.configurePasteboardForTesting(fakePB)

            ImageExportHelper.copyToClipboard(img, scaleFactor: 2.0)
            expect(fakePB.lastWrittenItem != nil, "Lazy copyToClipboard must register NSPasteboardItem")
            expect(fakePB.storedData[.png] == nil, "Lazy copy must defer eager PNG bytes until requested or flushed")

            ImageExportHelper.flushPendingClipboardIfNeeded()
            let flushedPNG = try require(fakePB.storedData[.png], "flushPendingClipboardIfNeeded must materialize PNG data when changeCount matches")
            let flushedSrc = try require(CGImageSourceCreateWithData(flushedPNG as CFData, nil))
            let flushedImg = try require(CGImageSourceCreateImageAtIndex(flushedSrc, 0, nil))
            expectEqual(flushedImg.width, 120)
            expectEqual(flushedImg.height, 80)

            // 4. Must NOT clobber newer user pasteboard contents when changeCount advanced
            ImageExportHelper.copyToClipboard(img, scaleFactor: 2.0)
            fakePB.simulateExternalUserCopy(text: "newer-user-text")
            ImageExportHelper.flushPendingClipboardIfNeeded()
            expectEqual(fakePB.storedData[.string], Data("newer-user-text".utf8), "Flush must not overwrite newer user clipboard content")
            expect(fakePB.storedData[.png] == nil, "Flush must skip PNG write after external clipboard change")

            // 5. Fallback to synchronous write when pasteboard declines lazy provider
            fakePB.declineLazyItem = true
            ImageExportHelper.copyToClipboard(img, scaleFactor: 2.0)
            expect(fakePB.storedData[.png] != nil, "Declined lazy item must fall back to synchronous PNG write")

            // 6. Encoding failure must not report success or destroy the existing clipboard.
            fakePB.declineLazyItem = false
            fakePB.simulateExternalUserCopy(text: "keep-my-clipboard")
            let changeCountBeforeFailure = fakePB.changeCount
            let failedCopy = ImageExportHelper.copyToClipboard(
                img, scaleFactor: 2.0, pngEncoder: { _ in nil }
            )
            expect(!failedCopy, "PNG encoding failure must return false")
            expectEqual(fakePB.changeCount, changeCountBeforeFailure, "Failed copy must not clear or rewrite the clipboard")
            expectEqual(fakePB.storedData[.string], Data("keep-my-clipboard".utf8))

            // 6b. The non-blocking UI copy reports success/failure on the main actor and
            // preserves the previous clipboard when background encoding fails.
            var asyncResult: Bool?
            ImageExportHelper.copyToClipboardWhenReady(img, scaleFactor: 2.0) { asyncResult = $0 }
            expectEventually(timeout: 2.0, "Non-blocking clipboard copy must complete") {
                asyncResult == true && fakePB.lastWrittenItem != nil
            }
            asyncResult = nil
            let changeCountBeforeAsyncFailure = fakePB.changeCount
            ImageExportHelper.copyToClipboardWhenReady(
                img, scaleFactor: 2.0, pngEncoder: { _ in nil }
            ) { asyncResult = $0 }
            expectEventually(timeout: 2.0, "Failed non-blocking copy must report failure") { asyncResult == false }
            expectEqual(fakePB.changeCount, changeCountBeforeAsyncFailure,
                        "Failed non-blocking copy must leave the clipboard untouched")

            // 7. The shared save helper surfaces real write errors instead of swallowing them.
            try withTempDirectory { dir in
                var didThrow = false
                do {
                    try ImageExportHelper.writePNG(img, to: dir)
                } catch {
                    didThrow = true
                }
                expect(didThrow, "Writing PNG over a directory must throw a readable error to the save panel path")
            }
        }

        r.register(.integration, "LazyPNGClipboardProvider: rapid alloc & early dealloc (0 DispatchGroup crash)") {
            let img = makeCanvas(width: 320, height: 180, fill: .systemIndigo)
            var weakRefs: [WeakProviderRef] = []
            for _ in 0..<15 {
                autoreleasepool {
                    let p = LazyPNGClipboardProvider(cgImage: img)
                    weakRefs.append(WeakProviderRef(p))
                }
            }
            expectEventually(timeout: 2.0, "All early-deallocated LazyPNGClipboardProvider instances must release cleanly") {
                weakRefs.allSatisfy { $0.value == nil }
            }
        }
    }
}

private final class WeakProviderRef {
    weak var value: LazyPNGClipboardProvider?
    init(_ value: LazyPNGClipboardProvider) { self.value = value }
}
