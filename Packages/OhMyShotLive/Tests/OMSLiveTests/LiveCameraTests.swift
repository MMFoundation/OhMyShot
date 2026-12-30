import AVFoundation
import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import Testing
@testable import OMSLive

@Suite(.serialized)
struct LiveCameraTests {
    private static let black: UInt32 = 0xff00_0000
    private static let red: UInt32 = 0xffff_0000
    private static let blue: UInt32 = 0xff00_00ff

    private static func image(_ width: Int, _ height: Int, color: UInt32) throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &image)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(image)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let address = try #require(CVPixelBufferGetBaseAddress(buffer))
        address.initializeMemory(as: UInt32.self, repeating: color, count: CVPixelBufferGetBytesPerRow(buffer) * height / 4)
        return buffer
    }

    private static func pixel(_ image: CVPixelBuffer, x: Int, y: Int) -> UInt32? {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let address = CVPixelBufferGetBaseAddress(image)
        return address?.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(image) + 4 * x, as: UInt32.self)
    }

    /// Read-only acceptance on a Mac where the user has already activated a signed camera.
    /// Resolve only the camera belonging to this host. Never open a stream or submit a picture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMS_LIVE_CAMERA_HOST"] != nil))
    func installedCameraHasTheSignedHostsOutputEndpoint() throws {
        let path = try #require(ProcessInfo.processInfo.environment["OMS_LIVE_CAMERA_HOST"])
        let app = URL(filePath: path, directoryHint: .isDirectory)
        let host = try #require(CameraIdentity.bundled(at: app))
        let bundle = app.appending(path: "Contents/Library/SystemExtensions/\(host.cameraIdentifier).systemextension")
        let camera = try #require(CameraIdentity.bundled(at: bundle))
        try #require(camera.identifier == host.cameraIdentifier && camera.team == host.team)
        let endpoint = try #require(CameraEndpoint.find(uid: host.deviceUID))
        var address = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIOStreamPropertyFormatDescription),
                                                 mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
                                                 mElement: UInt32(kCMIOObjectPropertyElementMain))
        var value: Unmanaged<CMFormatDescription>?
        let size = UInt32(MemoryLayout.size(ofValue: value))
        var used: UInt32 = 0
        let code = CMIOObjectGetPropertyData(endpoint.stream, &address, 0, nil, size, &used, &value)
        try #require(code == 0 && used == size)
        let format = try #require(value?.takeRetainedValue())
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        #expect(Int(dimensions.width) == CameraMedia.width && Int(dimensions.height) == CameraMedia.height)
        #expect(CMFormatDescriptionGetMediaSubType(format) == CameraMedia.pixelFormat)

        // Check the other side of the device through the API used by a camera client.
        // Never fall back to a default camera, request access, or create a capture session.
        let source = try #require(AVCaptureDevice(uniqueID: host.deviceUID))
        #expect(source.uniqueID == host.deviceUID && source.isConnected && source.hasMediaType(.video))
        let compatible = source.formats.contains { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let fps = Double(CameraMedia.fps)
            return Int(size.width) == CameraMedia.width && Int(size.height) == CameraMedia.height
                && CMFormatDescriptionGetMediaSubType(format.formatDescription) == CameraMedia.pixelFormat
                && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= fps && $0.maxFrameRate >= fps }
        }
        #expect(compatible)
    }

    @Test func dedicatedSurfacesPreserveAspectRatioAndClearEveryBar() throws {
        let renderer = try CameraRenderer()
        let original = try Self.image(1280, 720, color: Self.red)
        let copy = try renderer.render(original)
        #expect(copy !== original)
        #expect(CameraMedia.matches(copy))
        #expect(Self.pixel(copy, x: 1279, y: 719) == Self.red)
        let square = try renderer.render(Self.image(100, 100, color: Self.blue))
        #expect(Self.pixel(square, x: 279, y: 360) == Self.black)
        #expect(Self.pixel(square, x: 280, y: 360) == Self.blue)
        #expect(Self.pixel(square, x: 999, y: 360) == Self.blue)
        #expect(Self.pixel(square, x: 1000, y: 360) == Self.black)
        let wide = try renderer.render(Self.image(2560, 720, color: Self.red))
        #expect(Self.pixel(wide, x: 600, y: 179) == Self.black)
        #expect(Self.pixel(wide, x: 600, y: 180) == Self.red)
        #expect(Self.pixel(wide, x: 600, y: 539) == Self.red)
        #expect(Self.pixel(wide, x: 600, y: 540) == Self.black)
    }

    @Test func invalidInputFailsBeforeRenderingOrPublishing() throws {
        let renderer = try CameraRenderer()
        var monochrome: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_OneComponent8, nil, &monochrome)
        try #require(status == kCVReturnSuccess)
        let image = try #require(monochrome)
        #expect(throws: CameraMediaError.format) { try renderer.render(image) }
        #expect(throws: CameraMediaError.format) { try CameraMedia.sample(image, at: CameraMedia.now) }
    }

    @Test func bufferPoolIsBoundedAndRecoversAfterBackpressure() throws {
        let renderer = try CameraRenderer()
        let source = try CameraMedia.black()
        var held = try (0..<CameraRenderer.maximumBuffers).map { _ in try renderer.render(source) }
        #expect(throws: CameraMediaError.buffer) { try renderer.render(source) }
        held.removeAll()
        #expect(try CameraMedia.matches(renderer.render(source)))
    }

    @Test func blackOutputAndSamplesHaveThePromisedFormatAndClock() throws {
        let blank = try CameraMedia.black()
        #expect(Self.pixel(blank, x: 0, y: 0) == Self.black)
        #expect(Self.pixel(blank, x: 1279, y: 719) == Self.black)
        let now = CMTime(value: 11, timescale: 2)
        let sample = try CameraMedia.sample(blank, at: now)
        #expect(sample.presentationTimeStamp == now)
        #expect(sample.duration == CMTime(value: 1, timescale: 30))
        #expect(CameraMedia.nanoseconds(now) == 5_500_000_000)
        #expect(sample.imageBuffer === blank)
        let wrongSize = try Self.image(64, 64, color: Self.red)
        #expect(throws: CameraMediaError.format) { try CameraMedia.sample(wrongSize, at: now) }
    }

    @Test func stoppedStalledAndSupersededSendersCannotRevealOldPixels() throws {
        let image = try Self.image(1280, 720, color: Self.blue)
        func input(_ time: Double) throws -> CameraImage {
            let sample = try CameraMedia.sample(image, at: CMTime(seconds: time, preferredTimescale: 1_000_000))
            return try #require(CameraImage(sample: sample))
        }
        var feed = CameraFeed()
        feed.start(at: 10)
        let first = try #require(feed.session)
        feed.receive(try input(9.9), session: first, at: 10)
        feed.receive(try input(11.1), session: first, at: 10)
        let empty = feed.current(at: 10)
        #expect(empty == nil)
        feed.receive(try input(10.1), session: first, at: 10.2)
        let held = feed.current(at: 11.1)
        #expect(held === image)
        let expired = feed.current(at: 11.4)
        #expect(expired == nil)
        feed.receive(try input(11.5), session: first, at: 11.6)
        feed.stop()
        let stopped = feed.current(at: 11.61)
        #expect(stopped == nil)
        feed.start(at: 12)
        let second = try #require(feed.session)
        feed.receive(try input(12.1), session: first, at: 12.2)
        let previousClient = feed.current(at: 12.3)
        #expect(previousClient == nil)
        feed.receive(try input(12.1), session: second, at: 12.3)
        let current = feed.current(at: 12.4)
        #expect(current === image)
    }

    @Test func aFullSystemQueueRejectsNewSamplesAndCanBeDrained() throws {
        var queue: CMSimpleQueue?
        let status = CMSimpleQueueCreate(allocator: nil, capacity: 1, queueOut: &queue)
        try #require(status == noErr)
        let samples = CameraSampleQueue(queue: try #require(queue))
        let frame = try CameraMedia.sample(CameraMedia.black(), at: CameraMedia.now)
        #expect(samples.hasCapacity)
        samples.send(frame)
        #expect(!samples.hasCapacity)
        samples.send(frame)
        #expect(CMSimpleQueueGetCount(samples.queue) == 1)
        samples.drain()
        #expect(samples.hasCapacity)
        #expect(CMSimpleQueueGetCount(samples.queue) == 0)
    }

    @Test func onlyTheMatchingSignedHostCanSupplyFrames() {
        let host = CameraIdentity(identifier: "org.example.host", team: "A")
        let otherTeam = CameraIdentity(identifier: host.identifier, team: "B")
        let otherApp = CameraIdentity(identifier: "org.example.other", team: "A")
        #expect(host.accepts(signingID: host.identifier, guest: host))
        #expect(!host.accepts(signingID: host.identifier, guest: nil))
        #expect(!host.accepts(signingID: nil, guest: host))
        #expect(!host.accepts(signingID: host.identifier, guest: otherTeam))
        #expect(!host.accepts(signingID: host.identifier, guest: otherApp))
        #expect(!host.accepts(signingID: otherApp.identifier, guest: host))
        let developer = CameraIdentity(identifier: "org.example.host.dev", team: "A")
        #expect(developer.deviceUID != host.deviceUID)
        #expect(host.group == "A.org.example.host.camera")
    }

    @MainActor
    @Test func ordinaryBuildDoesNotActivateOrOpenAnyDevice() async throws {
        let camera = LiveVirtualCamera()
        try #require(!camera.isAvailable)
        #expect(camera.availability == .missingExtension)
        #expect(!camera.isInstalled)
        #expect(throws: LiveCameraError.unavailable) { try camera.start() }
        await #expect(throws: LiveCameraError.unavailable) { try await camera.install() }
        await #expect(throws: LiveCameraError.unavailable) { try await camera.uninstall() }
        camera.send(LiveFrame(try CameraMedia.black()))
        camera.stop()
        camera.stop()
    }

    private final class Probe: CameraSink, @unchecked Sendable {
        private let lock = NSLock()
        private var ready = false
        private var frames: [UInt32] = []
        private var stops = 0

        var hasCapacity: Bool { lock.withLock { ready } }
        func resume() { lock.withLock { ready = true } }
        var values: [UInt32] { lock.withLock { frames } }
        var stopCount: Int { lock.withLock { stops } }

        func send(_ sample: CMSampleBuffer) {
            guard let buffer = sample.imageBuffer, let value = LiveCameraTests.pixel(buffer, x: 640, y: 360) else { return }
            lock.withLock { frames.append(value) }
        }

        func stop() { lock.withLock { stops += 1 } }
    }

    @Test func deliveryKeepsOnlyTheNewestPendingFrameAndStopsIdempotently() async throws {
        let sender = CameraSender()
        defer { sender.stop() }
        let sink = Probe()
        let old = LiveFrame(try Self.image(640, 360, color: Self.red))
        let latest = LiveFrame(try Self.image(640, 360, color: Self.blue))
        sender.submit(old)
        try sender.start { sink }
        try sender.start { throw LiveCameraError.connection }
        for _ in 0..<1_000 { sender.submit(old) }
        sender.submit(latest)
        sink.resume()
        for _ in 0..<200 where sink.values.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        sender.stop()
        sender.stop()
        sender.submit(old)
        #expect(sink.values == [Self.blue])
        #expect(sink.stopCount == 1)
    }
}
