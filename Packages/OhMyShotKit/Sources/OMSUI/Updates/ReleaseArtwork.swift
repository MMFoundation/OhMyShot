import AppKit
import OMSDesign
import SwiftUI

/// An area capture of the coast. Keep the selection, handles and pointer legible at the header's actual size.
struct ReleaseArtwork: View {
    let artwork: NSImage?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                coast
            }
        }
        .frame(width: 134, height: 82)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay { selection }
        .rotationEffect(.degrees(-5))
        .shadow(color: .black.opacity(0.16), radius: 6, y: 4)
        .padding(.horizontal, 6)
        .frame(height: 90)
    }

    private var coast: some View {
        let dark = scheme == .dark
        return Canvas { context, _ in
            func color(_ hex: UInt32) -> Color { Color(cgColor: Theme.Brand.color(hex)) }
            func layer(_ points: [(CGFloat, CGFloat)], _ colors: [UInt32], from: CGFloat, to: CGFloat) {
                var path = Path()
                path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
                path.closeSubpath()
                context.fill(path, with: .linearGradient(Gradient(colors: colors.map(color)),
                                                          startPoint: CGPoint(x: 0, y: from), endPoint: CGPoint(x: 0, y: to)))
            }
            let sky = dark ? [0x192B63, 0x7761AA, 0xF48F89, 0xFFD390] : [Theme.Brand.groundStart, 0xA6DDF8, 0xFFDFBC]
            layer([(0, 0), (134, 0), (134, 50), (0, 50)], sky, from: 0, to: 46)
            let sun = color(0xFFFADE)
            context.fill(Path(ellipseIn: CGRect(x: 72, y: 22, width: 18, height: 18)), with: .color(sun))
            // Distant headlands, water and the narrow reflection below the sun.
            layer([(0, 40), (29, 26), (40, 34), (48, 32), (61, 41), (69, 43), (81, 47),
                   (96, 41), (102, 42), (122, 30), (134, 35), (134, 50), (0, 50)],
                  dark ? [0x555292, 0xBA829A] : [0x6297DA, 0xC1CEF0], from: 28, to: 48)
            layer([(0, 47), (134, 47), (134, 82), (0, 82)],
                  dark ? [0xB78DA9, 0x506DA7, 0x213C79] : [0xA3E4F3, Theme.Brand.groundEnd, 0x1088AD], from: 47, to: 82)
            for (x, y, w) in [(74, 48, 14), (77, 50, 8), (72, 52, 12), (80, 55, 6), (75, 58, 5)] {
                context.fill(Path(CGRect(x: x, y: y, width: w, height: 1)), with: .color(sun.opacity(0.75)))
            }
            layer([(0, 31), (12, 33), (28, 42), (38, 43), (60, 52), (68, 54), (41, 54),
                   (36, 56), (13, 58), (37, 62), (42, 64), (0, 68)],
                  [0x275297, 0x266AB6], from: 31, to: 68)
            layer([(0, 82), (47, 75), (67, 67), (89, 64), (99, 55), (112, 51), (134, 34), (134, 82)],
                  [0x337CAC, 0x112D61], from: 39, to: 82)
            layer([(56, 82), (87, 74), (104, 64), (116, 62), (134, 50), (134, 82)],
                  [0x145779, 0x0D2045], from: 50, to: 82)
        }
    }

    private var selection: some View {
        let frame = CGRect(x: 23, y: 14, width: 89, height: 53)
        return Canvas { context, size in
            var shade = Path(CGRect(origin: .zero, size: size))
            shade.addRect(frame)
            context.fill(shade, with: .color(.black.opacity(0.22)), style: FillStyle(eoFill: true))
            context.stroke(Path(frame), with: .color(.white), lineWidth: 1.5)
            for x in [frame.minX, frame.maxX] {
                for y in [frame.minY, frame.maxY] {
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(.white))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(alignment: .topLeading) {
            Image(nsImage: NSCursor.arrow.image)
                .resizable().scaledToFit().frame(height: 33)
                .offset(x: frame.maxX - 5, y: frame.maxY - 5)
        }
    }
}
