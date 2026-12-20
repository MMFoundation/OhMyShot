import AppKit
import CoreText

/// The Studio renderer and on-screen readouts use the same number spacing.
public enum MediaTypeface {
    /// Readings such as "1200 × 720": the rounded system face with fixed-width figures, so numbers
    /// stay put as they change.
    public static func reading(size: CGFloat = 12, weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let descriptor = rounded.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}
