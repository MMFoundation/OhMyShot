import CoreMedia
import CoreMediaIO
import Foundation
import IOKit.audio

enum CameraExtensionError: Error {
    case signingIdentity, unsupportedFormat, unauthorized
}

final class CameraProvider: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private let camera: CameraDevice

    init(bundle: Bundle) throws {
        guard let id = bundle.object(forInfoDictionaryKey: "OMSHostBundleIdentifier") as? String,
              let identity = CameraIdentity.current(), identity.identifier == id + ".camera"
        else { throw CameraExtensionError.signingIdentity }
        let queue = DispatchQueue(label: "OhMyShot.camera.clients", qos: .userInitiated)
        camera = try CameraDevice(host: CameraIdentity(identifier: id, team: identity.team), queue: queue)
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: queue)
        try provider.addDevice(camera.device)
    }

    func connect(to client: CMIOExtensionClient) throws {}

    func disconnect(from client: CMIOExtensionClient) {
        camera.disconnect(client)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { result.manufacturer = "OhMyShot" }
        return result
    }

    func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}
}

/// macOS calls all provider, device and stream methods on the provider's serial client queue.
/// The timer and consumption completions use that queue too. No timer runs without a sender or a viewer.
final class CameraDevice: NSObject, CMIOExtensionDeviceSource, @unchecked Sendable {
    private(set) var device: CMIOExtensionDevice!
    private let host: CameraIdentity
    private let queue: DispatchQueue
    private let black: CVPixelBuffer
    private var source: CameraStream!
    private var sink: CameraStream!
    private var timer: DispatchSourceTimer?
    private var viewers = 0
    private var sender: CMIOExtensionClient?
    private var consuming = false
    private var feed = CameraFeed()

    init(host: CameraIdentity, queue: DispatchQueue) throws {
        self.host = host
        self.queue = queue
        black = try CameraMedia.black()
        let description = try CameraMedia.description(for: black)
        let development = host.identifier.hasSuffix(".dev")
        let ids = CameraMedia.identifiers(development: development)
        let name = development ? "OhMyShot Camera Dev" : "OhMyShot Camera"
        super.init()
        // The host looks the sink up by UID through the Core Media I/O C API.
        device = CMIOExtensionDevice(
            localizedName: name, deviceID: ids.device, legacyDeviceID: ids.device.uuidString, source: self
        )
        source = CameraStream(name: name, id: ids.source, direction: .source, format: description, owner: self)
        sink = CameraStream(name: "OhMyShot Program", id: ids.sink, direction: .sink, format: description, owner: self)
        try device.addStream(source.stream)
        try device.addStream(sink.stream)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceModel, .deviceTransportType] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceModel) { result.model = "OhMyShot Virtual Camera" }
        if properties.contains(.deviceTransportType) { result.transportType = kIOAudioDeviceTransportTypeVirtual }
        return result
    }

    func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}

    func authorizeSender(_ client: CMIOExtensionClient) -> Bool {
        guard sender == nil || sender?.clientID == client.clientID else { return false }
        guard host.accepts(signingID: client.signingID, guest: CameraIdentity.guest(pid: client.pid)) else { return false }
        sender = client
        return true
    }

    func start(_ direction: CMIOExtensionStream.Direction) throws {
        if direction == .sink {
            guard sender != nil else { throw CameraExtensionError.unauthorized }
            if feed.session == nil { feed.start(at: CameraMedia.now.seconds) }
        } else {
            viewers += 1
        }
        guard timer == nil else { return }
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now(), repeating: CameraMedia.timerInterval, leeway: .milliseconds(1))
        clock.setEventHandler { [weak self] in self?.tick() }
        timer = clock
        clock.resume()
    }

    func disconnect(_ client: CMIOExtensionClient) {
        if sender?.clientID == client.clientID { stop(.sink) }
    }

    func stop(_ direction: CMIOExtensionStream.Direction) {
        if direction == .sink {
            sender = nil
            consuming = false
            feed.stop()
        } else {
            viewers = max(0, viewers - 1)
        }
        guard viewers == 0, feed.session == nil else { return }
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        autoreleasepool {
            consume(remaining: CameraMedia.queueDepth)
            let time = CameraMedia.now
            let image = feed.current(at: time.seconds) ?? black
            guard viewers > 0, let sample = try? CameraMedia.sample(image, at: time) else { return }
            source.stream.send(sample, discontinuity: [], hostTimeInNanoseconds: CameraMedia.nanoseconds(time))
        }
    }

    /// One outstanding read at a time. Catch up by at most one queue's worth per turn.
    private func consume(remaining: Int) {
        guard !consuming, let sender, let session = feed.session else { return }
        consuming = true
        sink.stream.consumeSampleBuffer(from: sender) { [weak self] sample, sequence, _, more, error in
            let received = error == nil && sample != nil
            let image = sample.flatMap(CameraImage.init(sample:))
            self?.queue.async { [weak self] in
                guard let self, feed.session == session else { return }
                consuming = false
                guard received else { return }
                let now = CameraMedia.now
                if let image { feed.receive(image, session: session, at: now.seconds) }
                sink.stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(
                    sequenceNumber: sequence, hostTimeInNanoseconds: CameraMedia.nanoseconds(now)
                ))
                if more, remaining > 1 { consume(remaining: remaining - 1) }
            }
        }
    }
}
