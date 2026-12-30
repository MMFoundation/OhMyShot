import CoreGraphics
import Foundation

/// The corners windows are really drawn with, which differ from one app to the next and which no public call tells.
/// Asked of the WindowServer through SkyLight where it still answers; otherwise every window has the usual radius.
nonisolated enum WindowCorners {
    static let usualRadius: CGFloat = 12

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias QueryWindows = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    private typealias CopyWindows = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias Advance = @convention(c) (CFTypeRef) -> Bool
    private typealias WindowID = @convention(c) (CFTypeRef) -> UInt32
    private typealias CornerRadii = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?

    private struct Calls: Sendable {
        let connection: MainConnection
        let query: QueryWindows
        let copy: CopyWindows
        let advance: Advance
        let id: WindowID
        let radii: CornerRadii

        init?() {
            guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
                  let connection = dlsym(library, "SLSMainConnectionID"),
                  let query = dlsym(library, "SLSWindowQueryWindows"),
                  let copy = dlsym(library, "SLSWindowQueryResultCopyWindows"),
                  let advance = dlsym(library, "SLSWindowIteratorAdvance"),
                  let id = dlsym(library, "SLSWindowIteratorGetWindowID"),
                  let radii = dlsym(library, "SLSWindowIteratorGetCornerRadii") else { return nil }
            self.connection = unsafeBitCast(connection, to: MainConnection.self)
            self.query = unsafeBitCast(query, to: QueryWindows.self)
            self.copy = unsafeBitCast(copy, to: CopyWindows.self)
            self.advance = unsafeBitCast(advance, to: Advance.self)
            self.id = unsafeBitCast(id, to: WindowID.self)
            self.radii = unsafeBitCast(radii, to: CornerRadii.self)
        }
    }

    private static let calls = Calls()

    /// The corner radius, in points, of each of `ids` the WindowServer knows.
    static func radii(of ids: [CGWindowID]) -> [CGWindowID: CGFloat] {
        guard !ids.isEmpty, let calls,
              let result = calls.query(calls.connection(), ids.map { NSNumber(value: $0) } as CFArray, 0)?.takeRetainedValue(),
              let windows = calls.copy(result)?.takeRetainedValue() else { return [:] }
        var radii: [CGWindowID: CGFloat] = [:]
        while calls.advance(windows) {
            guard let corners = calls.radii(windows)?.takeUnretainedValue() as? [NSNumber],
                  let radius = corners.map(\.doubleValue).max(), radius.isFinite, radius >= 0 else { continue }
            radii[calls.id(windows)] = radius
        }
        return radii
    }
}
