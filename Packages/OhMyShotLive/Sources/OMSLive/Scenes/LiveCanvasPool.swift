import CoreVideo
import Foundation

/// A slow output may retain a few frames. Never reuse one that the encoder, camera or preview still owns.
struct LiveCanvasPool {
    static let limit = 8

    private let pool: CVPixelBufferPool
    private let auxiliary: CFDictionary
    let size: CGSize

    init(width: Int, height: Int, pixelFormat: OSType = kCVPixelFormatType_32BGRA,
         maximumBuffers: Int = Self.limit) throws {
        size = CGSize(width: width, height: height)
        auxiliary = [kCVPixelBufferPoolAllocationThresholdKey as String: maximumBuffers] as CFDictionary
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var created: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        guard status == kCVReturnSuccess, let created else { throw LiveCompositorError.allocation(status) }
        pool = created
    }

    func take() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, auxiliary, &buffer)
        if status == kCVReturnWouldExceedAllocationThreshold { throw LiveCompositorError.busy }
        guard status == kCVReturnSuccess, let buffer else { throw LiveCompositorError.allocation(status) }
        return buffer
    }
}
