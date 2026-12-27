// Keep the app’s existing OMSCore imports for the primitives also used by headless Studio.
@_exported import OMSMedia
import CoreGraphics

extension MediaColorAdjustments {
    /// Render off the main actor while inheriting cancellation from the inspector.
    @concurrent
    package static func loadFilterThumbnails(from source: CGImage, maxSide: Int = 96) async -> [MediaImageFilter: CGImage] {
        filterThumbnails(from: source, maxSide: maxSide)
    }
}
