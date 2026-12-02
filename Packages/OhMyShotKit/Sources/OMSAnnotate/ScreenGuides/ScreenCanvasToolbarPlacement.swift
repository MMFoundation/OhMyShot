import CoreGraphics
import Foundation

enum ScreenCanvasToolbarPlacement {
    static func avoidingOverlap(frame: CGRect, occupied: CGRect, visibleFrame: CGRect, gap: CGFloat = 12) -> CGRect {
        guard frame.intersects(occupied.insetBy(dx: -gap, dy: -gap)) else { return frame }

        let candidates = [
            CGRect(x: occupied.maxX + gap, y: frame.minY, width: frame.width, height: frame.height),
            CGRect(x: occupied.minX - gap - frame.width, y: frame.minY, width: frame.width, height: frame.height),
            CGRect(x: frame.minX, y: occupied.minY - gap - frame.height, width: frame.width, height: frame.height),
            CGRect(x: frame.minX, y: occupied.maxY + gap, width: frame.width, height: frame.height),
        ]
        return candidates.first(where: { visibleFrame.contains($0) }) ?? frame
    }
}
