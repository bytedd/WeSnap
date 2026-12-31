import Cocoa
import CoreML
import Vision

final class OCREngine: @unchecked Sendable {
    static let shared = OCREngine()
    /// Separate serial queues so background full-screen speculative OCR never head-of-line blocks
    /// interactive selection or side-panel OCR requests.
    private let interactiveQueue = DispatchQueue(label: "com.wesnap.ocr.interactive", qos: .userInitiated)
    private let backgroundQueue = DispatchQueue(label: "com.wesnap.ocr.background", qos: .utility)

    /// Single-slot coalescer for background speculative OCR so rapid capture open/close cycles
    /// never retain multiple queued 33 MB full-screen CGImages simultaneously.
    private struct BackgroundJob {
        let image: CGImage
        let token: OCRRequestToken?
        let completion: @Sendable (Result<[VNRecognizedTextObservation], Error>) -> Void
    }
    private let backgroundSlotLock = NSLock()
    private var pendingBackgroundJob: BackgroundJob?
    private var isBackgroundWorkerRunning = false

    private init() {}

    static func nonWhitespaceCharacterCount(in text: String) -> Int {
        OCRLayoutFormatter.nonWhitespaceCharacterCount(in: text)
    }

    static func formatLayoutPreserving(_ boxes: [OCRTextBox]) -> String {
        OCRLayoutFormatter.formatLayoutPreserving(boxes)
    }

    static func sortLinesInReadingOrder(_ lines: [OCRRecognizedLine]) -> [OCRRecognizedLine] {
        OCRLayoutFormatter.sortLinesInReadingOrder(lines)
    }

    static func mergeWrappedLines(_ text: String) -> String {
        OCRLayoutFormatter.mergeWrappedLines(text)
    }

    /// Executes Vision text recognition on `cgImage` with cooperative cancellation and CPU fallback
    /// for compute-device failures while preserving the primary error if fallback also fails.
    private func executeVisionRequest(
        on cgImage: CGImage,
        token: OCRRequestToken?,
        completion: @escaping @Sendable (Result<[VNRecognizedTextObservation], Error>) -> Void
    ) {
        guard token?.isCancelled != true else { return }

        func makeRequest(computeDevice: MLComputeDevice? = nil) -> VNRecognizeTextRequest {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            if let device = computeDevice {
                req.setComputeDevice(device, for: .main)
            }
            return req
        }

        let primaryRequest = makeRequest()
        token?.attach(primaryRequest)
        guard token?.isCancelled != true else { return }

        do {
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([primaryRequest])
            guard token?.isCancelled != true else { return }
            completion(.success(primaryRequest.results ?? []))
        } catch let primaryError {
            guard token?.isCancelled != true else { return }
            guard let cpuDevice = MLComputeDevice.allComputeDevices.first(where: {
                if case .cpu = $0 { return true }
                return false
            }) else {
                completion(.failure(primaryError))
                return
            }

            let cpuRequest = makeRequest(computeDevice: cpuDevice)
            token?.attach(cpuRequest)
            guard token?.isCancelled != true else { return }
            do {
                let fallbackHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try fallbackHandler.perform([cpuRequest])
                guard token?.isCancelled != true else { return }
                completion(.success(cpuRequest.results ?? []))
            } catch {
                guard token?.isCancelled != true else { return }
                // Preserve primary error context rather than discarding it silently.
                completion(.failure(primaryError))
            }
        }
    }

    private func performVisionTextRequest(
        on cgImage: CGImage,
        token: OCRRequestToken? = nil,
        priority: OCRPriority = .interactive,
        completion: @escaping @Sendable (Result<[VNRecognizedTextObservation], Error>) -> Void
    ) {
        if priority == .background {
            let shouldLaunch: Bool = backgroundSlotLock.withLock {
                pendingBackgroundJob?.token?.cancel()
                pendingBackgroundJob = BackgroundJob(image: cgImage, token: token, completion: completion)
                if isBackgroundWorkerRunning {
                    return false
                }
                isBackgroundWorkerRunning = true
                return true
            }
            guard shouldLaunch else { return }
            backgroundQueue.async { [self] in
                while true {
                    let job: BackgroundJob? = backgroundSlotLock.withLock {
                        if let next = pendingBackgroundJob {
                            pendingBackgroundJob = nil
                            return next
                        }
                        isBackgroundWorkerRunning = false
                        return nil
                    }
                    guard let job else { break }
                    executeVisionRequest(on: job.image, token: job.token, completion: job.completion)
                }
            }
            return
        }

        interactiveQueue.async { [self] in
            executeVisionRequest(on: cgImage, token: token, completion: completion)
        }
    }

    /// Runs offline macOS Vision OCR (Chinese Simplified/Traditional + English) on a CGImage,
    /// preserving the visual layout (indentation, line grouping, column gaps, paragraph breaks).
    @discardableResult
    func recognizeText(
        in cgImage: CGImage,
        token: OCRRequestToken? = nil,
        completion: @escaping @Sendable @MainActor (Result<String, Error>) -> Void
    ) -> OCRRequestToken {
        let activeToken = token ?? OCRRequestToken()
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !activeToken.isCancelled else { return }
                    completion(.success(""))
                }
            }
            return activeToken
        }
        performVisionTextRequest(on: cgImage, token: activeToken) { result in
            guard !activeToken.isCancelled else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.failure(error))
                    }
                }
            case .success(let observations):
                let boxes: [OCRTextBox] = observations.compactMap { obs in
                    guard let str = obs.topCandidates(1).first?.string else { return nil }
                    return OCRTextBox(text: str, boundingBox: obs.boundingBox)
                }
                let formatted = Self.formatLayoutPreserving(boxes)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.success(formatted))
                    }
                }
            }
        }
        return activeToken
    }

    /// Runs offline Vision OCR and returns lazily-indexed lines (0 upfront per-char Vision calls)
    /// sorted in natural reading order (top-to-bottom, left-to-right) for direct Live-Text drag selection.
    @discardableResult
    func recognizeTextLayout(
        in cgImage: CGImage,
        token: OCRRequestToken? = nil,
        priority: OCRPriority = .interactive,
        completion: @escaping @Sendable @MainActor (Result<[OCRRecognizedLine], Error>) -> Void
    ) -> OCRRequestToken {
        let activeToken = token ?? OCRRequestToken()
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !activeToken.isCancelled else { return }
                    completion(.success([]))
                }
            }
            return activeToken
        }
        performVisionTextRequest(on: cgImage, token: activeToken, priority: priority) { result in
            guard !activeToken.isCancelled else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.failure(error))
                    }
                }
            case .success(let observations):
                var lines: [OCRRecognizedLine] = []
                lines.reserveCapacity(observations.count)
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let str = candidate.string
                    guard !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    lines.append(OCRRecognizedLine(text: str, boundingBox: obs.boundingBox, lazyCandidate: candidate))
                }
                let orderedLines = Self.sortLinesInReadingOrder(lines)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.success(orderedLines))
                    }
                }
            }
        }
        return activeToken
    }
}
