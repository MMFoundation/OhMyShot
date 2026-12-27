import Accelerate
import CoreMedia
import CoreVideo
import Foundation

/// Produces dedicated camera surfaces. A receiver never gets a source buffer or a previous frame's letterboxing.
final class CameraRenderer {
    static let maximumBuffers = CameraMedia.queueDepth + 3
    private let pool: CVPixelBufferPool
    private let threshold = [kCVPixelBufferPoolAllocationThresholdKey: maximumBuffers] as CFDictionary

    init() throws {
        var created: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, CameraMedia.attributes, &created) == kCVReturnSuccess,
              let created else { throw CameraMediaError.buffer }
        pool = created
    }

    func render(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(source) == CameraMedia.pixelFormat else {
            throw CameraMediaError.format
        }
        var allocated: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, threshold, &allocated) == kCVReturnSuccess,
              let result = allocated else { throw CameraMediaError.buffer }
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { throw CameraMediaError.buffer }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(result, []) == kCVReturnSuccess else { throw CameraMediaError.buffer }
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        guard let pixels = CVPixelBufferGetBaseAddress(source), let target = CVPixelBufferGetBaseAddress(result) else {
            throw CameraMediaError.buffer
        }

        let scale = min(Double(CameraMedia.width) / Double(width), Double(CameraMedia.height) / Double(height))
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))
        let x = (CameraMedia.width - w) / 2
        let y = (CameraMedia.height - h) / 2
        let stride = CVPixelBufferGetBytesPerRow(result)
        if w * 4 != stride || h != CameraMedia.height {
            target.initializeMemory(as: UInt32.self, repeating: 0xff00_0000, count: stride * CameraMedia.height / 4)
        }
        var input = vImage_Buffer(
            data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width),
            rowBytes: CVPixelBufferGetBytesPerRow(source)
        )
        var output = vImage_Buffer(
            data: target.advanced(by: y * stride + 4 * x), height: vImagePixelCount(h), width: vImagePixelCount(w),
            rowBytes: stride
        )
        // Scaling interpolates each channel independently and preserves BGRA order.
        let status = w == width && h == height
            ? vImageCopyBuffer(&input, &output, 4, vImage_Flags(kvImageNoFlags))
            : vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags))
        guard status == kvImageNoError else { throw CameraMediaError.buffer }
        return result
    }
}

protocol CameraSink: AnyObject {
    var hasCapacity: Bool { get }
    func send(_ sample: CMSampleBuffer)
    func stop()
}

/// The caller only replaces the pending frame. A slow camera can never block the movie or network output.
/// The lock guards just this mailbox. The connection, pool and clock live on the serial delivery queue.
final class CameraSender: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (frame: LiveFrame, time: CMTime)?
    private var active = false
    private let delivery = DispatchQueue(label: "OhMyShot.camera.delivery", qos: .userInitiated)
    private var sink: CameraSink?
    private var renderer: CameraRenderer?
    private var timer: DispatchSourceTimer?

    func start(connect: () throws -> CameraSink) throws {
        try delivery.sync {
            guard sink == nil else { return }
            let renderer = try CameraRenderer()
            sink = try connect()
            self.renderer = renderer
            let timer = DispatchSource.makeTimerSource(queue: delivery)
            timer.schedule(deadline: .now(), repeating: CameraMedia.timerInterval, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.deliver() }
            self.timer = timer
            lock.withLock { active = true }
            timer.resume()
        }
    }

    func submit(_ frame: LiveFrame) {
        lock.withLock {
            if active { pending = (frame, CameraMedia.now) }
        }
    }

    private func deliver() {
        guard let sink, sink.hasCapacity, let renderer else { return }
        let next = lock.withLock {
            defer { pending = nil }
            return pending
        }
        guard let next, CameraMedia.now.seconds - next.time.seconds <= CameraFeed.maximumAge,
              let image = try? renderer.render(next.frame.buffer),
              let sample = try? CameraMedia.sample(image, at: next.time) else { return }
        sink.send(sample)
    }

    func stop() {
        delivery.sync {
            lock.withLock {
                active = false
                pending = nil
            }
            timer?.cancel()
            timer = nil
            sink?.stop()
            sink = nil
            renderer = nil
        }
    }
}
