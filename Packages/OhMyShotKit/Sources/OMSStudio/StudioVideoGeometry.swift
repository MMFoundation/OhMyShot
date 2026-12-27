import AVFoundation
import CoreGraphics
import Foundation

/// Track metadata describes positions from the top left. The compositor reads unrotated
/// pixel buffers in Core Image, whose origin is at the bottom left.
nonisolated public struct StudioVideoGeometry: Sendable {
    public let displaySize: CGSize
    public let transform: CGAffineTransform
    let imageTransform: CGAffineTransform
    /// Normalized encoded coordinates to normalized display coordinates, both from the top left.
    let normalizedTransform: CGAffineTransform

    public init(naturalSize: CGSize, preferredTransform: CGAffineTransform) throws {
        let t = preferredTransform
        let determinant = t.a * t.d - t.b * t.c
        guard naturalSize.width > 0, naturalSize.height > 0,
              naturalSize.width.isFinite, naturalSize.height.isFinite,
              t.tx.isFinite, t.ty.isFinite, determinant.isFinite, determinant != 0
        else { throw CocoaError(.fileReadCorruptFile) }
        let bounds = CGRect(origin: .zero, size: naturalSize).applying(t)
        guard bounds.minX.isFinite, bounds.minY.isFinite,
              (1...CGFloat(Int32.max)).contains(bounds.width), (1...CGFloat(Int32.max)).contains(bounds.height)
        else { throw CocoaError(.fileReadCorruptFile) }
        displaySize = bounds.size
        transform = t.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        normalizedTransform = CGAffineTransform(
            a: transform.a * naturalSize.width / bounds.width, b: transform.b * naturalSize.width / bounds.height,
            c: transform.c * naturalSize.height / bounds.width, d: transform.d * naturalSize.height / bounds.height,
            tx: transform.tx / bounds.width, ty: transform.ty / bounds.height
        )
        func flip(_ height: CGFloat) -> CGAffineTransform {
            CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        }
        imageTransform = flip(naturalSize.height).concatenating(transform).concatenating(flip(bounds.height))
    }

    public static func load(from track: AVAssetTrack) async throws -> Self {
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        return try Self(naturalSize: size, preferredTransform: transform)
    }

    public static func displaySize(of track: AVAssetTrack) async throws -> CGSize {
        try await load(from: track).displaySize
    }
}
