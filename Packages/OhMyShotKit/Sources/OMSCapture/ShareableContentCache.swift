import CoreGraphics
import Foundation
import OMSCore
import OSLog
import ScreenCaptureKit

/// The list of capturable displays and this app's own entry, fetched off the hotkey path.
///
/// Every fetch is a round trip through the privacy daemon, and fetching per capture has been seen to
/// exhaust it (macOS 26.6.2). The cache refreshes at launch, when displays change, and on a miss.
public final class ShareableContentCache {
    private var content: SCShareableContent?
    private var generation = 0
    private let fetch: () async throws -> SCShareableContent

    public convenience init() {
        // Off-screen windows keep this app listed even while its overlay panels are hidden.
        self.init { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
    }

    init(fetch: @escaping () async throws -> SCShareableContent) {
        self.fetch = fetch
    }

    private func invalidate() -> Int {
        content = nil
        generation &+= 1
        return generation
    }

    /// Drops the cached copy and fetches a fresh one in the background.
    public func refresh() {
        let generation = invalidate()
        Task {
            guard self.generation == generation else { return }
            _ = try? await load(generation: generation)
        }
    }

    /// Content fetched now, in one round trip, for windows that change without telling the cache.
    public func fresh() async throws -> SCShareableContent {
        try await load(generation: invalidate())
    }

    /// The cached content, fetching it if there is none yet.
    public func current() async throws -> SCShareableContent {
        if let content { return content }
        return try await fresh()
    }

    private func load(generation: Int) async throws -> SCShareableContent {
        let probe = LatencyProbe("capture.content")
        defer { probe.discard() }
        let fetched = try await fetch()
        probe.end()
        // A display change or another miss can supersede this fetch while it is suspended.
        if self.generation == generation { content = fetched }
        return content ?? fetched
    }

    /// This app, so captures can exclude its own windows. An app is listed only once it has a window,
    /// so a miss refetches once in case the overlay panels were created after the last fetch.
    public func ownApplication() async throws -> SCRunningApplication? {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let own = try await current().applications.first(where: { $0.processID == pid }) {
            return own
        }
        let own = try await fresh().applications.first { $0.processID == pid }
        if own == nil {
            Log.capture.error("This app is missing from the shareable content; its windows cannot be excluded")
        }
        return own
    }

    /// The Dock, for a capture that leaves it out, and the windows of its to keep: any it draws beneath the desktop's
    /// icons (the wallpaper, where the Dock draws it), so only the Dock itself goes. Nil when the Dock isn't listed.
    public func dock() async throws -> (application: SCRunningApplication, kept: [SCWindow])? {
        let content = try await current()
        guard let dock = content.applications.first(where: { $0.bundleIdentifier == Self.dockBundleID }) else { return nil }
        let kept = content.windows.filter {
            $0.owningApplication?.processID == dock.processID && Self.dockKeeps(layer: $0.windowLayer)
        }
        return (dock, kept)
    }

    static let dockBundleID = "com.apple.dock"

    /// Whether a window of the Dock's at `layer` stays in a capture that leaves the Dock out: what it draws beneath the
    /// desktop's icons does.
    nonisolated static func dockKeeps(layer: Int) -> Bool {
        layer < Int(CGWindowLevelForKey(.desktopIconWindow))
    }

    /// The windows among `ids`, fetching once more when one is missing: a pin opened since the last fetch.
    public func windows(withIDs ids: Set<CGWindowID>) async throws -> [SCWindow] {
        let found = try await current().windows.filter { ids.contains($0.windowID) }
        guard found.count < ids.count else { return found }
        return try await fresh().windows.filter { ids.contains($0.windowID) }
    }

    public func display(id: CGDirectDisplayID) async throws -> SCDisplay {
        if let display = try await current().displays.first(where: { $0.displayID == id }) {
            return display
        }
        // A display attached since the last fetch: fetch once more.
        guard let display = try await fresh().displays.first(where: { $0.displayID == id }) else {
            throw CaptureError.displayNotFound(id)
        }
        return display
    }
}
