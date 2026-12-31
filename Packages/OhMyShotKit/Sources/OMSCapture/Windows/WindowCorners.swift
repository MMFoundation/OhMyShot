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
    private typealias CornerRadii = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?

    private struct Calls: Sendable {
        let connection: MainConnection
        let query: QueryWindows
        let copy: CopyWindows
        let advance: Advance
        let id: WindowID
        let radii: CornerRadii

        init?() {
            // Symbol names alone cannot tell us whether the private ABI changed across OS releases.
            guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
                  let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return nil }
            guard let connection = dlsym(library, "SLSMainConnectionID"),
                  let query = dlsym(library, "SLSWindowQueryWindows"),
                  let copy = dlsym(library, "SLSWindowQueryResultCopyWindows"),
                  let advance = dlsym(library, "SLSWindowIteratorAdvance"),
                  let id = dlsym(library, "SLSWindowIteratorGetWindowID"),
                  let radii = dlsym(library, "SLSWindowIteratorGetCornerRadii") else {
                dlclose(library)
                return nil
            }
            self.connection = unsafeBitCast(connection, to: MainConnection.self)
            self.query = unsafeBitCast(query, to: QueryWindows.self)
            self.copy = unsafeBitCast(copy, to: CopyWindows.self)
            self.advance = unsafeBitCast(advance, to: Advance.self)
            self.id = unsafeBitCast(id, to: WindowID.self)
            self.radii = unsafeBitCast(radii, to: CornerRadii.self)
        }
    }

    private static let calls = Calls()

    /// Only selection outlines need this data. Stacking and capture validation use the unmodified catalog.
    static func applying(to targets: [WindowTarget], read: ([CGWindowID]) -> [CGWindowID: CGFloat] = radii) -> [WindowTarget] {
        guard !targets.isEmpty else { return targets }
        let values = read(targets.map(\.id))
        guard !values.isEmpty else { return targets }
        return targets.map { target in
            var result = target
            if let radius = values[target.id] { result.cornerRadius = radius }
            return result
        }
    }

    /// The path has a single radius. Use the standard shape if the four corners disagree.
    static func uniformRadius(_ values: [NSNumber]) -> CGFloat? {
        guard values.count == 4, let first = values.first?.doubleValue, first.isFinite, first >= 0,
              values.allSatisfy({ CFGetTypeID($0) == CFNumberGetTypeID() && $0.doubleValue == first }) else { return nil }
        return CGFloat(first)
    }

    /// The corner radius, in points, of each of `ids` the WindowServer knows.
    static func radii(of ids: [CGWindowID]) -> [CGWindowID: CGFloat] {
        guard !ids.isEmpty, let calls,
              let result = calls.query(calls.connection(), ids.map { NSNumber(value: $0) } as CFArray, 0)?.takeRetainedValue(),
              let windows = calls.copy(result)?.takeRetainedValue() else { return [:] }
        var radii: [CGWindowID: CGFloat] = [:]
        for _ in ids {
            guard calls.advance(windows) else { break }
            // Despite the Get name, macOS 27 returns an owned array per window. A borrowed read
            // kept every array alive after both the iterator and the autorelease pool were gone.
            guard let corners = calls.radii(windows)?.takeRetainedValue() as? [NSNumber],
                  let radius = uniformRadius(corners) else { continue }
            radii[calls.id(windows)] = radius
        }
        return radii
    }
}
