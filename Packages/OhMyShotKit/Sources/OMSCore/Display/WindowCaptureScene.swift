import CoreGraphics
import Foundation

/// One WindowServer observation of a window, in global Quartz points.
public struct WindowCaptureScene: Equatable, Sendable {
    public let frame: CGRect
    public let pid: pid_t
    public let isOnScreen: Bool
    public init(frame: CGRect, pid: pid_t, isOnScreen: Bool) {
        self.frame = frame
        self.pid = pid
        self.isOnScreen = isOnScreen
    }

    public static func read(windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        reader(windowID: windowID, expectedPID: expectedPID)()
    }

    /// Reuse just the immutable list of requested IDs. Every call obtains new
    /// visibility, ownership and geometry directly from WindowServer.
    package static func reader(windowID: CGWindowID, expectedPID: pid_t?) -> @Sendable () -> Self? {
        guard windowID != kCGNullWindowID else { return { nil } }
        // This is an immutable CFArray of raw IDs without object callbacks.
        // Never bridge the IDs to NSArray. Only the returned descriptions are objects.
        var value = UnsafeRawPointer(bitPattern: UInt(windowID))
        nonisolated(unsafe) let ids = CFArrayCreate(nil, &value, 1, nil)
        return {
            read(windowID: windowID, expectedPID: expectedPID, describe: { _ in
                guard let ids else { return nil }
                return CGWindowListCreateDescriptionFromArray(ids) as? [NSDictionary]
            }, list: { option in
                CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [NSDictionary]
            })
        }
    }

    static func read(
        windowID: CGWindowID, expectedPID: pid_t?, describe: (CGWindowID) -> [NSDictionary]?,
        list: (CGWindowListOption) -> [NSDictionary]?
    ) -> Self? {
        guard windowID != kCGNullWindowID else { return nil }
        if let rows = describe(windowID), !rows.isEmpty {
            // A different owner or malformed geometry must block this frame immediately.
            return scene(in: rows, windowID: windowID, expectedPID: expectedPID)
        }
        // Retain the visibility-aware fallback when the targeted query has no description.
        for option: CGWindowListOption in [.optionOnScreenOnly, .optionAll] {
            if let rows = list(option), let match = scene(in: rows, windowID: windowID, expectedPID: expectedPID) { return match }
        }
        return nil
    }

    static func scene(in rows: [NSDictionary], windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        guard let index = rows.firstIndex(where: { $0[kCGWindowNumber] as? CGWindowID == windowID }),
              let pid = rows[index][kCGWindowOwnerPID] as? pid_t, expectedPID == nil || expectedPID == pid,
              let frame = bounds(of: rows[index]), !frame.isEmpty else { return nil }
        let visible = rows[index][kCGWindowIsOnscreen] as? Bool == true
        return Self(frame: frame, pid: pid, isOnScreen: visible)
    }

    private static func bounds(of row: NSDictionary) -> CGRect? {
        guard let data = row[kCGWindowBounds] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: data), frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
        return frame
    }
}
