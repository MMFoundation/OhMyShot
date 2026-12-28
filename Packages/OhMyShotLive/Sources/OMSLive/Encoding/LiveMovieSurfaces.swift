import CoreVideo
import Foundation
import VideoToolbox

/// AVAssetWriter can hold source surfaces after append returns. Give it an independent,
/// bounded pool of 4:2:0 video buffers, reserving the Program pool for current pictures.
/// Only the movie worker performs this conversion. Eight UHD surfaces are about 95 MiB
/// before alignment, versus 253 MiB for the same number of packed BGRA pictures.
final class LiveMovieSurfaces {
    static let limit = 8
    private let pool: LiveCanvasPool
    private let transfer: VTPixelTransferSession

    init(format: LiveFormat) throws {
        pool = try LiveCanvasPool(width: format.width, height: format.height,
                                  pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  maximumBuffers: Self.limit)
        var session: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr,
              let session else { throw LiveEncodingError.videoEncoder }
        let properties: [CFString: Any] = [
            kVTPixelTransferPropertyKey_DestinationColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTPixelTransferPropertyKey_DestinationTransferFunction: kCVImageBufferTransferFunction_sRGB,
            kVTPixelTransferPropertyKey_DestinationYCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            kVTPixelTransferPropertyKey_RealTime: true,
        ]
        guard VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary) == noErr else {
            VTPixelTransferSessionInvalidate(session)
            throw LiveEncodingError.videoEncoder
        }
        transfer = session
    }

    deinit { VTPixelTransferSessionInvalidate(transfer) }

    /// nil means this writer owns all of its surfaces. Skip just its picture, never the stream.
    func copy(_ source: CVPixelBuffer) throws(LiveEncodingError) -> CVPixelBuffer? {
        let result: CVPixelBuffer
        do { result = try pool.take() }
        catch LiveCompositorError.busy { return nil }
        catch { throw .videoEncoder }
        guard VTPixelTransferSessionTransferImage(transfer, from: source, to: result) == noErr else {
            throw .invalidFrame
        }
        // Some untagged BGRA sources cause the transfer session to set only a matrix.
        // Keep the three tags consistent with the movie's declared video color properties.
        CVBufferSetAttachment(result, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2,
                              .shouldPropagate)
        CVBufferSetAttachment(result, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB,
                              .shouldPropagate)
        CVBufferSetAttachment(result, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                              .shouldPropagate)
        return result
    }
}
