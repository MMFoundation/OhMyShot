import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import OMSCore

/// A GIF can reuse one surface. Movie frames handed to the encoder need a fresh one from its pool.
struct RecordingExportBuffers: Sendable {
    var page: @Sendable (Int) -> PageBuffer? = { PageBuffer(byteCount: $0) }
    var bgra: @Sendable (Int, Int, CVPixelBufferPool?) -> CVPixelBuffer? = { width, height, pool in
        var buffer: CVPixelBuffer?
        if let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer {
            return buffer
        }
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    func render(
        _ pixels: CVPixelBuffer, adjustments: MediaColorAdjustments, reusing cached: CVPixelBuffer? = nil, pool: CVPixelBufferPool? = nil
    ) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let buffer: CVPixelBuffer
        if let cached, CVPixelBufferGetWidth(cached) == width, CVPixelBufferGetHeight(cached) == height {
            buffer = cached
        } else {
            guard let created = bgra(width, height, pool) else { return nil }
            buffer = created
        }
        let input = CIImage(cvPixelBuffer: pixels)
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = Self.colorSpace
        guard let task = try? MediaColorAdjustments.sharedContext.startTask(
            toRender: adjustments.apply(to: input), from: input.extent, to: destination, at: .zero
        ), (try? task.waitUntilCompleted()) != nil else { return nil }
        return buffer
    }
}
