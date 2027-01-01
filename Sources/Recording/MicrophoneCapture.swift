import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

struct RecordingMicrophoneDevice: Equatable, Identifiable {
    let id: String
    let name: String
}

/// Owns only microphone capture. Configuration/start/stop use a dedicated serial
/// queue; samples arrive on the recorder's serial writer queue, never the main thread.
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.wesnap.recording.microphone")
    private let output = AVCaptureAudioDataOutput()
    private let sampleQueue: DispatchQueue
    private let handleSample: (CMSampleBuffer, CMTime) -> Void
    private let handleError: @Sendable (String) -> Void
    private var observers: [NSObjectProtocol] = []

    init(sampleQueue: DispatchQueue, handleSample: @escaping (CMSampleBuffer, CMTime) -> Void, handleError: @escaping @Sendable (String) -> Void) {
        self.sampleQueue = sampleQueue
        self.handleSample = handleSample
        self.handleError = handleError
    }

    static var devices: [RecordingMicrophoneDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices.map {
            RecordingMicrophoneDevice(id: $0.uniqueID, name: $0.localizedName)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static var needsPermissionPrompt: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in continuation.resume(returning: granted) }
            }
        default: return false
        }
    }

    static let permissionMessage = "WeSnap 无法使用麦克风。请前往「系统设置 → 隐私与安全性 → 麦克风」授权，或者选择不录制麦克风。"

    static func error(_ message: String) -> NSError {
        NSError(domain: "WeSnap.Microphone", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func start(deviceID: String?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                        throw Self.error(Self.permissionMessage)
                    }
                    let device: AVCaptureDevice?
                    if let deviceID {
                        device = AVCaptureDevice(uniqueID: deviceID)
                    } else {
                        device = AVCaptureDevice.default(for: .audio)
                    }
                    guard let device, device.isConnected else {
                        throw Self.error("所选麦克风不可用或已断开，请在水印与录制设置中重新选择输入设备。")
                    }
                    let input = try AVCaptureDeviceInput(device: device)
                    self.session.beginConfiguration()
                    guard self.session.canAddInput(input) else {
                        self.session.commitConfiguration()
                        throw Self.error("无法建立麦克风输入。")
                    }
                    self.session.addInput(input)
                    guard self.session.canAddOutput(self.output) else {
                        self.session.commitConfiguration()
                        throw Self.error("无法建立麦克风采集输出。")
                    }
                    self.session.addOutput(self.output)
                    self.output.setSampleBufferDelegate(self, queue: self.sampleQueue)
                    self.session.commitConfiguration()
                    let center = NotificationCenter.default
                    self.observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: self.session, queue: nil) { [weak self] _ in
                        self?.handleError("麦克风采集发生错误，录制已停止。")
                    })
                    self.observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
                        self?.handleError("麦克风已断开，录制已停止。")
                    })
                    self.session.startRunning()
                    guard self.session.isRunning else { throw Self.error("麦克风没有成功启动。") }
                    continuation.resume()
                } catch {
                    self.stopOnQueue()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async {
                self.stopOnQueue()
                continuation.resume()
            }
        }
    }

    private func stopOnQueue() {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let clock = session.synchronizationClock else { return }
        let pts = CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), from: clock, to: CMClockGetHostTimeClock())
        guard pts.isNumeric else { return }
        handleSample(sampleBuffer, pts)
    }
}
