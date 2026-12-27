import CoreAudio
import CoreMedia
import CoreMediaIO
import Foundation

/// Resolve just the extension's stable device ID. A camera's display name is neither unique nor stable.
struct CameraEndpoint {
    let device: CMIODeviceID
    let stream: CMIOStreamID

    static func find(uid: String) -> Self? {
        guard let device = deviceID(for: uid) else { return nil }
        let outputs = streams(of: device, scope: kCMIODevicePropertyScopeOutput)
        let candidates = outputs.isEmpty ? streams(of: device, scope: kCMIOObjectPropertyScopeGlobal) : outputs
        guard let stream = candidates.first(where: isOutput) else { return nil }
        return Self(device: device, stream: stream)
    }

    private static func address(_ selector: Int, scope: Int = kCMIOObjectPropertyScopeGlobal) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: UInt32(selector), mScope: UInt32(scope), mElement: UInt32(kCMIOObjectPropertyElementMain))
    }

    private static func deviceID(for uid: String) -> CMIODeviceID? {
        let name = uid as CFString
        var pointer = Unmanaged.passUnretained(name).toOpaque()
        var result = CMIODeviceID(kCMIODeviceUnknown)
        var address = address(kCMIOHardwarePropertyDeviceForUID)
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        let status = withExtendedLifetime(name) {
            withUnsafeMutablePointer(to: &pointer) { source in
                withUnsafeMutablePointer(to: &result) { target in
                    var translation = AudioValueTranslation(
                        mInputData: source, mInputDataSize: UInt32(MemoryLayout<CFString>.size),
                        mOutputData: target, mOutputDataSize: UInt32(MemoryLayout<CMIODeviceID>.size)
                    )
                    return CMIOObjectGetPropertyData(
                        CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &translation
                    )
                }
            }
        }
        guard status == noErr, result != kCMIODeviceUnknown else { return nil }
        return result
    }

    private static func streams(of device: CMIODeviceID, scope: Int) -> [CMIOStreamID] {
        var address = address(kCMIODevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<CMIOStreamID>.stride)
        guard CMIOObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size > 0, size <= stride * 32, size.isMultiple(of: stride) else { return [] }
        var streams = [CMIOStreamID](repeating: 0, count: Int(size / stride))
        var used: UInt32 = 0
        let status = streams.withUnsafeMutableBytes { buffer in
            CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, buffer.baseAddress)
        }
        guard status == noErr, used <= size, used.isMultiple(of: stride) else { return [] }
        return Array(streams.prefix(Int(used / stride)))
    }

    private static func isOutput(_ stream: CMIOStreamID) -> Bool {
        var address = address(kCMIOStreamPropertyDirection)
        var direction: UInt32 = 1
        let size = UInt32(MemoryLayout.size(ofValue: direction))
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(stream, &address, 0, nil, size, &used, &direction) == noErr
            && used == size && direction == 0
    }
}

/// A successful enqueue transfers a retained sample to CMIO. Failed enqueues keep ownership here.
struct CameraSampleQueue {
    let queue: CMSimpleQueue

    var hasCapacity: Bool { CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) }

    func send(_ sample: CMSampleBuffer) {
        let retained = Unmanaged.passRetained(sample)
        if CMSimpleQueueEnqueue(queue, element: retained.toOpaque()) != noErr {
            retained.release()
        }
    }

    /// Called only after the stream has stopped and there is no other consumer.
    func drain() {
        while let sample = CMSimpleQueueDequeue(queue) {
            Unmanaged<CMSampleBuffer>.fromOpaque(sample).release()
        }
    }
}

final class CameraDeviceSink: CameraSink {
    private let endpoint: CameraEndpoint
    private let samples: CameraSampleQueue

    init(endpoint: CameraEndpoint) throws {
        self.endpoint = endpoint
        var queue: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(endpoint.stream, nil, nil, &queue) == noErr, let queue else {
            throw LiveCameraError.connection
        }
        samples = CameraSampleQueue(queue: queue.takeRetainedValue())
        guard CMIODeviceStartStream(endpoint.device, endpoint.stream) == noErr else { throw LiveCameraError.connection }
    }

    var hasCapacity: Bool { samples.hasCapacity }

    func send(_ sample: CMSampleBuffer) {
        samples.send(sample)
    }

    func stop() {
        if CMIODeviceStopStream(endpoint.device, endpoint.stream) == noErr { samples.drain() }
    }
}
