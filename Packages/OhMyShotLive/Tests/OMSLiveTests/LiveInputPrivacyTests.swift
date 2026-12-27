import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import OMSLive

func inputTestPixels(_ format: OSType = kCVPixelFormatType_32BGRA) throws -> CVPixelBuffer {
    var result: CVPixelBuffer?
    try #require(CVPixelBufferCreate(nil, 32, 16, format, nil, &result) == kCVReturnSuccess)
    return try #require(result)
}

struct LiveInputPrivacyTests {
    @Test func excludesBothVirtualCameraBuildsWithoutBlockingOtherDevices() {
        #expect(!LiveInputHub.allowsCamera(id: "e6c4b395-f359-45c0-af5e-fc857b470100", model: "", name: ""))
        #expect(!LiveInputHub.allowsCamera(id: "device:E6C4B395-F359-45C0-AF5E-FC857B470101", model: "", name: ""))
        #expect(!LiveInputHub.allowsCamera(id: "", model: "OhMyShot Virtual Camera", name: ""))
        #expect(!LiveInputHub.allowsCamera(id: "", model: "", name: "OhMyShot Camera"))
        #expect(LiveInputHub.allowsCamera(id: "camera-id", model: "Webcam", name: "Camera"))
    }

    @Test func aMissingMinimizedInvisibleOrReassignedWindowCannotPass() {
        let selection = LiveWindowIdentity(id: 42, owner: getpid() + 1)
        let row: [String: Any] = [
            kCGWindowNumber as String: selection.id,
            kCGWindowOwnerPID as String: selection.owner,
            kCGWindowLayer as String: 0,
            kCGWindowIsOnscreen as String: true,
            kCGWindowAlpha as String: 1.0,
            kCGWindowSharingState as String: CGWindowSharingType.readOnly.rawValue,
            kCGWindowBounds as String: CGRect(x: -50, y: 20, width: 240, height: 100).dictionaryRepresentation,
        ]
        #expect(selection.allows(row as NSDictionary))
        for key in row.keys {
            var missing = row
            missing[key] = nil
            #expect(!selection.allows(missing as NSDictionary))
        }
        let invalid: [String: Any] = [
            kCGWindowNumber as String: 43,
            kCGWindowOwnerPID as String: getpid(),
            kCGWindowLayer as String: 4,
            kCGWindowIsOnscreen as String: false,
            kCGWindowAlpha as String: 0.0,
            kCGWindowSharingState as String: CGWindowSharingType.none.rawValue,
            kCGWindowBounds as String: CGRect.zero.dictionaryRepresentation,
        ]
        for (key, value) in invalid {
            var changed = row
            changed[key] = value
            #expect(!selection.allows(changed as NSDictionary))
        }
        let own = LiveWindowIdentity(id: selection.id, owner: getpid())
        var privateRow = row
        privateRow[kCGWindowOwnerPID as String] = getpid()
        #expect(!own.allows(privateRow as NSDictionary))
    }

    @Test(arguments: [SCFrameStatus.suspended, .blank, .stopped])
    func idleMayKeepAPictureButSuspensionClearsItPermanently(_ status: SCFrameStatus) throws {
        let failures = Mutex(0)
        let lease = LiveInputLease(key: .video(UUID()), policy: .image) { _ in failures.withLock { $0 += 1 } }
        let samples = LiveScreenSamples(lease: lease)
        let pixels = try inputTestPixels()
        samples.accept(status: .complete, pixels: pixels)
        samples.accept(status: .idle, pixels: nil)
        #expect(lease.frame()?.buffer === pixels)
        samples.accept(status: status, pixels: nil)
        #expect(lease.frame() == nil)
        samples.accept(status: .complete, pixels: pixels)
        samples.accept(status: .stopped, pixels: nil)
        #expect(lease.frame() == nil && !lease.active)
        #expect(failures.withLock { $0 } == 1)
    }

    @Test func malformedFrameClearsThePreviousPicture() throws {
        let lease = LiveInputLease(key: .video(UUID()), policy: .image) { _ in }
        let samples = LiveScreenSamples(lease: lease)
        samples.accept(status: .complete, pixels: try inputTestPixels())
        samples.accept(status: .complete, pixels: try inputTestPixels(kCVPixelFormatType_OneComponent8))
        #expect(lease.frame() == nil && !lease.active)
    }

    @Test func aCameraThatStopsSendingFramesDoesNotFreezeOnAir() throws {
        let lease = LiveInputLease(key: .video(UUID()), policy: .camera) { _ in }
        lease.started(at: 100)
        lease.publish(LiveFrame(try inputTestPixels()), at: 100.25)
        #expect(lease.frame(at: 101) != nil)
        #expect(lease.frame(at: 103) == nil)
        #expect(!lease.active)
        #expect(!LiveInputPolicy.window(LiveWindowIdentity(id: 42, owner: getpid() + 1)).stalled(since: 0, lastSample: 1, now: 500))
        #expect(LiveInputPolicy.camera.stalled(since: 0, lastSample: nil, now: 9))
    }

    @Test func aStalledMicrophoneReportsOnlyOnceAndCannotDeliverLateAudio() {
        let received = Mutex(0)
        let failures = Mutex(0)
        let lease = LiveInputLease(key: .audio(.microphone), policy: .microphone, receive: { _ in
            received.withLock { $0 += 1 }
        }, failure: { _ in failures.withLock { $0 += 1 } })
        lease.started(at: 10)
        let block = LivePCM(samples: [0, 0], hostTime: 11)
        lease.deliver(block, at: 11)
        lease.validate(at: 15.5)
        #expect(lease.active)
        lease.validate(at: 17)
        lease.validate(at: 18)
        lease.deliver(block, at: 18)
        #expect(!lease.active)
        #expect(received.withLock { $0 } == 1)
        #expect(failures.withLock { $0 } == 1)
    }

    @MainActor @Test func screenAndSystemAudioAreIndependent() {
        let frame = CGSize(width: 1000, height: 1000)
        let video = LiveScreenInput.configuration(source: frame, scale: 2, format: LiveFormat())
        #expect(video.width == 720 && video.height == 720)
        #expect(!video.includeChildWindows && !video.capturesAudio && !video.captureMicrophone)
        #expect(video.pixelFormat == kCVPixelFormatType_32BGRA && video.preservesAspectRatio)
        let audio = LiveScreenInput.configuration(source: frame, scale: 2, format: nil)
        #expect(audio.width == 2 && audio.height == 2)
        #expect(audio.capturesAudio && audio.excludesCurrentProcessAudio && !audio.captureMicrophone)
        #expect(audio.sampleRate == 48_000 && audio.channelCount == 2)
    }

    @MainActor @Test func boundedCaptureSizePreservesSourceAspect() {
        let format = LiveFormat()
        let landscape = LiveScreenInput.fittedSize(CGSize(width: 1920, height: 1080), scale: 2, format: format)
        let portrait = LiveScreenInput.fittedSize(CGSize(width: 500, height: 1000), scale: 2, format: format)
        #expect(landscape == CGSize(width: 1280, height: 720))
        #expect(portrait == CGSize(width: 360, height: 720))
        #expect(LiveScreenInput.fittedSize(CGSize(width: 220, height: 120), scale: 1, format: format) == CGSize(width: 220, height: 120))
    }

    @MainActor @Test func aStillKeepsItsOwnPixelsUntilStopAndNeverReopens() async throws {
        let hub = LiveInputHub()
        let id = UUID()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        try await hub.startImage(at: url, id: id)
        try FileManager.default.removeItem(at: url)
        let frame = try #require(hub.frames()[id])
        #expect(CVPixelBufferGetWidth(frame.buffer) == 16 && CVPixelBufferGetHeight(frame.buffer) == 8)
        #expect(CVPixelBufferGetPixelFormatType(frame.buffer) == kCVPixelFormatType_32BGRA)
        try #require(CVPixelBufferLockBaseAddress(frame.buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(frame.buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(frame.buffer)).assumingMemoryBound(to: UInt8.self)
        #expect(base[2] > 240 && base[3] == 255)
        hub.stop(id)
        #expect(hub.frames().isEmpty)
        hub.stopAll()
        #expect(hub.frames().isEmpty)
    }

    @MainActor @Test func failedReplacementCannotLeaveTheOldImageOrFetchARemoteURL() async throws {
        let hub = LiveInputHub()
        let id = UUID()
        try await hub.activate(.video(id), policy: .image) { lease in
            lease.publish(LiveFrame(try inputTestPixels()))
            return nil
        }
        #expect(hub.frames()[id] != nil)
        let url = try #require(URL(string: "https://example.invalid/a.png"))
        await #expect(throws: LiveInputError.self) { try await hub.startImage(at: url, id: id) }
        #expect(hub.frames().isEmpty)
    }
}
