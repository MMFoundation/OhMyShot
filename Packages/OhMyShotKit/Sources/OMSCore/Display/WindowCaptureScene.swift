import CoreGraphics
import Foundation

/// One WindowServer observation of a window and the owners sharing its footprint, in global Quartz points.
public struct WindowCaptureScene: Equatable, Sendable {
    public let frame: CGRect
    public let pid: pid_t
    public let isOnScreen: Bool
    public let intersectingPIDs: Set<pid_t>

    public init(frame: CGRect, pid: pid_t, isOnScreen: Bool, intersectingPIDs: Set<pid_t>) {
        self.frame = frame
        self.pid = pid
        self.isOnScreen = isOnScreen
        self.intersectingPIDs = intersectingPIDs
    }

    public static func read(windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        guard windowID != kCGNullWindowID else { return nil }
        guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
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
        let intersecting = visible ? Set(rows.compactMap { owner(intersecting: frame, except: windowID, row: $0) }) : []
        return Self(frame: frame, pid: pid, isOnScreen: visible, intersectingPIDs: intersecting)
    }

    private static func owner(intersecting frame: CGRect, except windowID: CGWindowID, row: [String: Any]) -> pid_t? {
        guard row[kCGWindowNumber as String] as? CGWindowID != windowID,
              (row[kCGWindowLayer as String] as? Int ?? 0) >= 0,
              bounds(of: row)?.intersects(frame) != false else { return nil }
        return row[kCGWindowOwnerPID as String] as? pid_t ?? -1
    }

    private static func bounds(of row: [String: Any]) -> CGRect? {
        guard let data = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: data), frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
        return frame
    }
}
