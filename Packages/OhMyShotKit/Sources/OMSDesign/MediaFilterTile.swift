import AppKit
import CoreGraphics
import SwiftUI

/// The preview and selection affordance shared by the image and movie inspectors.
package struct MediaFilterTile: View {
    @Environment(\.colorSchemeContrast) private var contrast
    private let title: String
    private let thumbnail: CGImage?
    private let selected: Bool
    private let height: CGFloat
    private let action: () -> Void

    package init(title: String, thumbnail: CGImage?, selected: Bool, height: CGFloat, action: @escaping () -> Void) {
        self.title = title
        self.thumbnail = thumbnail
        self.selected = selected
        self.height = height
        self.action = action
    }

    private static let swatchEdge = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.35) : NSColor(white: 0, alpha: 0.16)
    })
    private static let swatchEdgeStrong = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.6) : NSColor(white: 0, alpha: 0.4)
    })

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 2)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(nsColor: .quaternaryLabelColor)
                    }
                }
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        selected ? Color.accentColor : (contrast == .increased ? Self.swatchEdgeStrong : Self.swatchEdge),
                        lineWidth: selected ? 2 : 1
                    )
                )
                Text(verbatim: title)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
