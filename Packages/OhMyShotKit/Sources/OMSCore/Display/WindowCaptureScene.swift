import CoreGraphics
import Foundation

/// One WindowServer observation of a window and its occluders, in global Quartz points.
public struct WindowCaptureScene: Equatable, Sendable {
    public let frame: CGRect
    public let pid: pid_t
    public let isOnScreen: Bool
    public let windowsAbove: Set<CGWindowID>
    public let intersectingWindowsAbove: Set<CGWindowID>

    public init(frame: CGRect, pid: pid_t, isOnScreen: Bool, windowsAbove: Set<CGWindowID>,
                intersectingWindowsAbove: Set<CGWindowID>) {
        self.frame = frame
        self.pid = pid
        self.isOnScreen = isOnScreen
        self.windowsAbove = windowsAbove
        self.intersectingWindowsAbove = intersectingWindowsAbove
    }

    public static func read(windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        guard windowID != kCGNullWindowID else { return nil }
        let options: CGWindowListOption = [.optionOnScreenAboveWindow, .optionIncludingWindow]
        guard let rows = CGWindowListCopyWindowInfo(options, windowID) as? [[String: Any]] else { return nil }
        if let scene = scene(in: rows, windowID: windowID, expectedPID: expectedPID) { return scene }
        guard let target = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
              let scene = scene(in: target, windowID: windowID, expectedPID: expectedPID), !scene.isOnScreen else { return nil }
        return scene
    }

    static func scene(in rows: [[String: Any]], windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        guard let index = rows.firstIndex(where: { $0[kCGWindowNumber as String] as? CGWindowID == windowID }),
              let pid = rows[index][kCGWindowOwnerPID as String] as? pid_t, expectedPID == nil || expectedPID == pid,
              let frame = bounds(of: rows[index]), !frame.isEmpty else { return nil }
        let visible = rows[index][kCGWindowIsOnscreen as String] as? Bool == true
        var above = Set<CGWindowID>(), intersecting = Set<CGWindowID>()
        for row in rows[..<index] where visible {
            guard let layer = row[kCGWindowLayer as String] as? Int else { return nil }
            guard layer >= 0 else { continue }
            guard let id = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
            above.insert(id)
            if bounds(of: row)?.intersects(frame) != false { intersecting.insert(id) }
        }
        return Self(frame: frame, pid: pid, isOnScreen: visible, windowsAbove: above, intersectingWindowsAbove: intersecting)
    }

    private static func bounds(of row: [String: Any]) -> CGRect? {
        guard let data = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: data), frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
        return frame
    }
}
