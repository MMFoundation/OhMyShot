import CoreGraphics
import Foundation
import ScreenCaptureKit

/// ScreenCaptureKit can release a screenshot completion without calling it when its service
/// disconnects. The imported async method then leaves a suspended task, even after cancellation.
/// Tie the wait to the lifetime of the callback and keep the system's error when one is supplied.
enum ScreenshotRequest {
    nonisolated struct Images: Sendable {
        let sdrImage: CGImage
        let hdrImage: CGImage?
    }

    typealias Completion = @Sendable (CGImage?, CGImage?, (any Error)?) -> Void

    nonisolated private final class Reply: Sendable {
        let stream: AsyncThrowingStream<Images, any Error>.Continuation

        init(_ stream: AsyncThrowingStream<Images, any Error>.Continuation) { self.stream = stream }

        func finish(_ image: CGImage?, _ hdr: CGImage?, _ error: (any Error)?) {
            if let error { return stream.finish(throwing: error) }
            if let image { stream.yield(Images(sdrImage: image, hdrImage: hdr)) }
            stream.finish()
        }

        deinit { stream.finish() }
    }

    static func receive(_ submit: (@escaping Completion) -> Void) async throws -> Images {
        try Task.checkCancellation()
        let stream = AsyncThrowingStream<Images, any Error>(bufferingPolicy: .bufferingOldest(1)) { continuation in
            let reply = Reply(continuation)
            submit { image, hdr, error in reply.finish(image, hdr, error) }
        }
        var iterator = stream.makeAsyncIterator()
        let images = try await iterator.next()
        try Task.checkCancellation()
        guard let images else { throw CaptureError.emptyResult }
        return images
    }

    @available(macOS 26, *)
    static func capture(_ filter: SCContentFilter, _ configuration: SCScreenshotConfiguration) async throws -> Images {
        try await receive { complete in
            SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration) { output, error in
                complete(output?.sdrImage, output?.hdrImage, error)
            }
        }
    }

    static func capture(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws -> CGImage {
        try await receive { complete in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                complete(image, nil, error)
            }
        }.sdrImage
    }
}
