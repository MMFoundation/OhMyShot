import CoreGraphics
import Testing
@testable import OMSCapture

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ScreenshotRequestTests {
    private func pixel() throws -> CGImage {
        try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    }

    @Test func losingTheCallbackEndsTheWaitWithoutAnImage() async {
        await #expect(throws: CaptureError.emptyResult) {
            _ = try await ScreenshotRequest.receive { _ in }
        }
        await #expect(throws: CaptureError.emptyResult) {
            _ = try await ScreenshotRequest.receive { reply in reply(nil, nil, nil) }
        }
    }

    @Test func aReplyPreservesBothImagesAndIgnoresFurtherCompletions() async throws {
        let sdr = try pixel(), hdr = try pixel()
        let result = try await ScreenshotRequest.receive { reply in
            reply(sdr, hdr, nil)
            reply(nil, nil, CaptureError.permissionDenied)
        }
        #expect(result.sdrImage === sdr && result.hdrImage === hdr)
        await #expect(throws: CaptureError.permissionDenied) {
            _ = try await ScreenshotRequest.receive { reply in reply(nil, nil, CaptureError.permissionDenied) }
        }
    }

    @Test func cancellingWhileTheServiceHasTheCallbackDoesNotWaitForItsReply() async throws {
        let (pending, submitted) = AsyncStream<ScreenshotRequest.Completion>.makeStream()
        let request = Task {
            try await ScreenshotRequest.receive { reply in
                submitted.yield(reply)
                submitted.finish()
            }
        }
        var iterator = pending.makeAsyncIterator()
        let completion = try #require(await iterator.next())
        request.cancel()
        await #expect(throws: CancellationError.self) { _ = try await request.value }
        completion(try pixel(), nil, nil)
    }
}
