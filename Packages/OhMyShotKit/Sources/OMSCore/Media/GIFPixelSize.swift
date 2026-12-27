/// The encoder and its preview both start with the dimensions as shown after rotation.
@usableFromInline
package enum GIFPixelSize {
    @usableFromInline package static let defaultMaxPixelSide = 1920

    package static func fit(
        width: Int, height: Int, scale: Double, maxPixelSide: Int = defaultMaxPixelSide
    ) -> (width: Int, height: Int) {
        let width = max(width, 1), height = max(height, 1)
        var factor = scale.isFinite ? min(max(scale, 0.01), 1) : 1
        let longest = Double(max(width, height)) * factor
        let limit = Double(min(max(maxPixelSide, 1), Int(UInt16.max)))
        if longest > limit { factor *= limit / longest }
        // GIF frame edges have no even-pixel restriction.
        return (max(1, Int((Double(width) * factor).rounded())), max(1, Int((Double(height) * factor).rounded())))
    }
}
