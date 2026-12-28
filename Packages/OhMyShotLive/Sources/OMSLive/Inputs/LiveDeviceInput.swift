import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// AVFoundation's synchronous setup and teardown run off main. Only this instance's serial
/// queue touches the session, observers and converter. Camera and microphone have separate lives.
final class LiveDeviceInput: NSObject, LiveInputDriver, AVCaptureVideoDataOutputSampleBufferDelegate,
                             AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let device: AVCaptureDevice
    private let format: LiveFormat?
    private let lease: LiveInputLease
    private let queue = DispatchQueue(label: "OhMyShot.live.device", qos: .userInitiated)
    private let converter = LivePCMConverter()
    private var session: AVCaptureSession?
    private var observers: [NSObjectProtocol] = []

    init(device: AVCaptureDevice, format: LiveFormat?, lease: LiveInputLease) {
        self.device = device
        self.format = format
        self.lease = lease
    }

    @MainActor var microphoneName: String? { format == nil ? device.localizedName : nil }

    @MainActor func start() async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    try run()
                    continuation.resume()
                } catch {
                    shutdown()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor func update(format: LiveFormat) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard self.format != nil, lease.active, device.isConnected, let session, session.isRunning else {
                    completion.resume(throwing: LiveInputError.unavailable)
                    return
                }
                Self.configureCamera(session, for: format)
                completion.resume()
            }
        }
    }

    @MainActor func stop() {
        queue.async { [self] in shutdown() }
    }

    private func run() throws {
        guard lease.active, device.isConnected else { throw LiveInputError.unavailable }
        let capture = AVCaptureSession()
        self.session = capture
        let input = try AVCaptureDeviceInput(device: device)
        guard capture.canAddInput(input) else { throw LiveInputError.unavailable }
        capture.addInput(input)
        if let format {
            Self.configureCamera(capture, for: format)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            guard capture.canAddOutput(output) else { throw LiveInputError.unavailable }
            output.setSampleBufferDelegate(self, queue: queue)
            capture.addOutput(output)
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        } else {
            let output = AVCaptureAudioDataOutput()
            guard capture.canAddOutput(output) else { throw LiveInputError.unavailable }
            output.setSampleBufferDelegate(self, queue: queue)
            capture.addOutput(output)
        }
        observe(AVCaptureDevice.wasDisconnectedNotification, object: device)
        observe(AVCaptureSession.runtimeErrorNotification, object: capture)
        observe(AVCaptureSession.wasInterruptedNotification, object: capture)
        observe(AVCaptureSession.didStopRunningNotification, object: capture)
        guard lease.active, device.isConnected else { throw LiveInputError.unavailable }
        capture.startRunning()
        guard capture.isRunning, lease.active else { throw LiveInputError.startFailed }
    }

    private static func configureCamera(_ capture: AVCaptureSession, for format: LiveFormat) {
        var candidates: [AVCaptureSession.Preset] = []
        if format.width > 1920 || format.height > 1080 { candidates.append(.hd4K3840x2160) }
        if format.width > 1280 || format.height > 720 { candidates.append(.hd1920x1080) }
        candidates.append(.hd1280x720)
        if let preset = candidates.first(where: { capture.canSetSessionPreset($0) }), preset != capture.sessionPreset {
            capture.sessionPreset = preset
        }
    }

    private func observe(_ event: Notification.Name, object: AnyObject) {
        observers.append(NotificationCenter.default.addObserver(forName: event, object: object, queue: nil) { [lease] _ in
            lease.fail()
        })
    }

    private func shutdown() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        guard let session else { return }
        self.session = nil
        for output in session.outputs {
            (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
            (output as? AVCaptureAudioDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
        }
        if session.isRunning { session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard lease.active, let session, sample.isValid else { return }
        if format != nil {
            guard let buffer = sample.imageBuffer, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
                lease.fail()
                return
            }
            lease.publish(LiveFrame(buffer))
        } else if sample.numSamples > 0 {
            do {
                try lease.deliver(sample, using: converter, clock: session.synchronizationClock)
            } catch { lease.fail() }
        }
    }
}
