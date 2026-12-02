import CoreGraphics
import Foundation

public struct ScreenCanvasToolbarFrame {
    let rect: CGRect

    init(_ rect: CGRect) {
        self.rect = rect
    }
}

enum ScreenCanvasToolbarPlacement {
    static func avoidingOverlap(
        frame: ScreenCanvasToolbarFrame,
        occupied: ScreenCanvasToolbarFrame,
        visibleFrame: ScreenCanvasToolbarFrame
    ) -> ScreenCanvasToolbarFrame {
        let gap: CGFloat = 12
        let frameRect = frame.rect
        let occupiedRect = occupied.rect
        guard frameRect.intersects(occupiedRect.insetBy(dx: -gap, dy: -gap)) else { return frame }

        let candidates = [
            CGRect(x: occupiedRect.maxX + gap, y: frameRect.minY, width: frameRect.width, height: frameRect.height),
            CGRect(x: occupiedRect.minX - gap - frameRect.width, y: frameRect.minY, width: frameRect.width, height: frameRect.height),
            CGRect(x: frameRect.minX, y: occupiedRect.minY - gap - frameRect.height, width: frameRect.width, height: frameRect.height),
            CGRect(x: frameRect.minX, y: occupiedRect.maxY + gap, width: frameRect.width, height: frameRect.height),
        ]
        guard let target = candidates.first(where: { visibleFrame.rect.contains($0) }) else { return frame }
        return ScreenCanvasToolbarFrame(target)
    }
}
