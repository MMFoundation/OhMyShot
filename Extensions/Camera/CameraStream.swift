import CoreMedia
import CoreMediaIO
import Foundation

/// The source is the selectable virtual camera. The sink accepts the program from one verified host.
final class CameraStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private weak var owner: CameraDevice?
    private let direction: CMIOExtensionStream.Direction
    let formats: [CMIOExtensionStreamFormat]

    init(name: String, id: UUID, direction: CMIOExtensionStream.Direction, format: CMFormatDescription, owner: CameraDevice) {
        self.owner = owner
        self.direction = direction
        formats = [
            CMIOExtensionStreamFormat(
                formatDescription: format, maxFrameDuration: CameraMedia.frameDuration,
                minFrameDuration: CameraMedia.frameDuration, validFrameDurations: nil
            ),
        ]
        super.init()
        stream = CMIOExtensionStream(localizedName: name, streamID: id, direction: direction, clockType: .hostTime, source: self)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        var result: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        if direction == .sink { result.formUnion([.streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]) }
        return result
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { result.frameDuration = CameraMedia.frameDuration }
        if direction == .sink {
            if properties.contains(.streamSinkBufferQueueSize) { result.sinkBufferQueueSize = CameraMedia.queueDepth }
            if properties.contains(.streamSinkBuffersRequiredForStartup) { result.sinkBuffersRequiredForStartup = 1 }
        }
        return result
    }

    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {
        if let index = properties.activeFormatIndex, index != 0 { throw CameraExtensionError.unsupportedFormat }
        if let duration = properties.frameDuration, duration != CameraMedia.frameDuration {
            throw CameraExtensionError.unsupportedFormat
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        // CMIO enforces camera access permission on the source supplied to viewing applications.
        if direction == .source { return true }
        return owner?.authorizeSender(client) == true
    }

    func startStream() throws {
        guard let owner else { throw CameraExtensionError.unauthorized }
        try owner.start(direction)
    }

    func stopStream() throws { owner?.stop(direction) }
}
