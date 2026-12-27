import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import QuartzCore
import Synchronization

enum MicrophoneLevelEvent: Sendable {
    case level(CGFloat)
    case failed
}

/// A temporary input-level monitor while the recording setup bar shows an authorized microphone.
protocol MicrophoneLevelMonitoring: AnyObject {
    func start(deviceID: String, onEvent: @escaping (MicrophoneLevelEvent) -> Void)
    func stop()
}

final class LiveMicrophoneLevelMonitor: MicrophoneLevelMonitoring {
    private let resources: ActiveResources
    private let prepare: MicrophoneLevelSession.Prepare
    private var runner: SessionRunner?

    init(resources: ActiveResources = .shared, prepare: @escaping MicrophoneLevelSession.Prepare = MicrophoneLevelSession.prepare) {
        self.resources = resources
        self.prepare = prepare
    }

    isolated deinit {
        stop()
    }

    func start(deviceID: String, onEvent: @escaping (MicrophoneLevelEvent) -> Void) {
        stop()
        let runner = SessionRunner { [weak self] source, event in
            guard let self, self.runner === source else { return }
            if case .failed = event { self.runner = nil }
            onEvent(event)
        }
        self.runner = runner
        runner.start(deviceID: deviceID, resources: resources, prepare: prepare)
    }

    func stop() {
        runner?.stop()
        runner = nil
    }
}

/// Configuration, startup and teardown all run on the meter queue, including for a cancelled start.
nonisolated struct MicrophoneLevelSession {
    typealias Prepare = @Sendable (String, DispatchQueue, any AVCaptureAudioDataOutputSampleBufferDelegate) -> Self?
    let startRunning: () -> Bool
    let stopRunning: () -> Void

    static func prepare(deviceID: String, queue: DispatchQueue, delegate: any AVCaptureAudioDataOutputSampleBufferDelegate) -> Self? {
        guard let device = (deviceID.isEmpty ? nil : AVCaptureDevice(uniqueID: deviceID)) ?? AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input) else { return nil }
        session.beginConfiguration()
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return nil
        }
        session.addOutput(output)
        session.commitConfiguration()
        output.setSampleBufferDelegate(delegate, queue: queue)
        return Self(startRunning: {
            session.startRunning()
            return session.isRunning
        }, stopRunning: {
            output.setSampleBufferDelegate(nil, queue: nil)
            session.stopRunning()
        })
    }
}

private nonisolated final class SessionRunner: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, Sendable {
    // A replacement microphone waits for its predecessor to finish shutting down.
    private static let queue = DispatchQueue(label: "com.ohmyshot.mic-level", qos: .utility)
    private let stopped = Atomic<Bool>(false)
    private let onEvent: @MainActor @Sendable (SessionRunner, MicrophoneLevelEvent) -> Void
    private let state = Mutex(State())

    private struct State {
        var session: MicrophoneLevelSession?
        var lease: ActiveResources.Lease?
        var lastReportTime: CFTimeInterval = 0
        var lastQuantized = -1
    }

    init(onEvent: @escaping @MainActor @Sendable (SessionRunner, MicrophoneLevelEvent) -> Void) {
        self.onEvent = onEvent
    }

    func start(deviceID: String, resources: ActiveResources, prepare: @escaping MicrophoneLevelSession.Prepare) {
        Self.queue.async { [self] in
            guard !stopped.load(ordering: .acquiring) else { return }
            state.withLock { state in
                let lease = resources.acquire(.captureStream)
                let session = prepare(deviceID, Self.queue, self)
                // stop() can cancel from the main actor while the input is being configured.
                guard !stopped.load(ordering: .acquiring), let session, session.startRunning() else {
                    session?.stopRunning()
                    lease.end()
                    report(.failed)
                    return
                }
                state.session = session
                state.lease = lease
            }
        }
    }

    func stop() {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else { return }
        Self.queue.async { [self] in
            state.withLock {
                $0.session?.stopRunning()
                $0.session = nil
                $0.lease?.end()
                $0.lease = nil
            }
        }
    }

    private func report(_ event: MicrophoneLevelEvent) {
        Task { @MainActor [weak self] in
            guard let self, !stopped.load(ordering: .acquiring) else { return }
            onEvent(self, event)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped.load(ordering: .acquiring) else { return }
        state.withLock { state in
            let now = CACurrentMediaTime()
            guard now - state.lastReportTime >= 0.05 else { return }
            let power = connection.audioChannels.map(\.averagePowerLevel).max() ?? -160
            let normalized = CGFloat(max(0, min(1, (power + 50) / 44)))
            let quantized = Int((normalized * 20).rounded())
            guard quantized != state.lastQuantized else { return }
            state.lastReportTime = now
            state.lastQuantized = quantized
            report(.level(CGFloat(quantized) / 20))
        }
    }
}
