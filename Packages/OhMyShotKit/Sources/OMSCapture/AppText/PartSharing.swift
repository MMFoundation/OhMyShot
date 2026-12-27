import AppKit
import ApplicationServices
import OMSCore
import os
import Synchronization

/// Apps built on Chromium (Chrome, Arc, Electron apps) share only their window until something asks for the rest. An
/// area that snaps to parts asks the app under the pointer, and `restore` puts each one back when the overlay goes.
nonisolated final class PartSharing: Sendable {
    static let shared = PartSharing()

    /// One overlay, from its start to its end: what is asked for it is put back with it, and nothing is asked after.
    final class Session: Sendable {
        fileprivate let isOver = Atomic(false)
    }

    /// How apps are asked; tests put in their own.
    struct Access: Sendable {
        var isAllowed: @Sendable () -> Bool = { AppText.isAllowed }
        /// The attributes that have app `pid` share its parts; none for one that shares them anyway.
        var attributes: @Sendable (pid_t) -> [String] = { PartSharing.attributes(of: $0) }
        /// Whether an attribute is on; nil when the app gave no answer, so that what it has stays as it is.
        var isOn: @Sendable (String, pid_t) -> Bool? = { PartSharing.isOn($0, in: $1) }
        var set: @Sendable (String, Bool, pid_t) -> Void = { PartSharing.set($0, to: $1, in: $2) }
    }

    private struct Asked {
        /// The last overlay to use the app's parts, which puts them back.
        var session: Session
        /// The attributes turned on here, and nothing that VoiceOver or another tool already had on.
        let attributes: [String]
    }

    private let access: Access
    private let asked = Mutex<[pid_t: Asked]>([:])

    init(access: Access = Access()) {
        self.access = access
    }

    /// Asks app `pid` to share its parts; true when it was asked just now, so they are still on their way.
    func ask(_ pid: pid_t, for session: Session) -> Bool {
        guard access.isAllowed() else { return false }
        return asked.withLock { asked in
            // A read still under way as its overlay goes gets here after `restore`.
            guard !session.isOver.load(ordering: .acquiring) else { return false }
            guard asked[pid] == nil else {
                asked[pid]?.session = session
                return false
            }
            let wanted = access.attributes(pid)
            guard !wanted.isEmpty else { return false }
            let states = wanted.map { ($0, access.isOn($0, pid)) }
            // An app too busy to say is asked again at the next read.
            guard states.allSatisfy({ $0.1 != nil }) else { return false }
            let off = states.filter { $0.1 == false }.map(\.0)
            for attribute in off { access.set(attribute, true, pid) }
            asked[pid] = Asked(session: session, attributes: off)
            Log.capture.notice("Asked app \(pid, privacy: .public) to share its parts")
            return !off.isEmpty
        }
    }

    /// Turns off again what `ask` turned on for `session`, which is over.
    func restore(_ session: Session) {
        session.isOver.store(true, ordering: .releasing)
        asked.withLock { asked in
            for (pid, app) in asked where app.session === session {
                for attribute in app.attributes { access.set(attribute, false, pid) }
                asked[pid] = nil
            }
        }
    }

    enum Engine { case electron, chromium }

    /// What `bundle` draws its windows with, told by the helpers it carries; nil for an app not built on Chromium.
    static func engine(of bundle: URL) -> Engine? {
        let frameworks = bundle.appending(path: "Contents/Frameworks")
        let names = contents(of: frameworks)
        if names.contains("Electron Framework.framework") { return .electron }
        let helpers = names.filter { $0.hasSuffix(".framework") }.flatMap {
            contents(of: frameworks.appending(path: "\($0)/Versions/Current/Helpers")) + contents(of: frameworks.appending(path: "\($0)/Helpers"))
        }
        return (names + helpers).contains { $0.hasSuffix("Helper (Renderer).app") } ? .chromium : nil
    }

    private static func contents(of folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    }

    private static func attributes(of pid: pid_t) -> [String] {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL, let engine = engine(of: bundle) else { return [] }
        return engine == .electron ? ["AXManualAccessibility"] : ["AXManualAccessibility", "AXEnhancedUserInterface"]
    }

    private static func isOn(_ attribute: String, in pid: pid_t) -> Bool? {
        var value: AnyObject?
        switch AXUIElementCopyAttributeValue(application(pid), attribute as CFString, &value) {
        case .success: return value as? Bool == true
        case .cannotComplete, .invalidUIElement, .apiDisabled: return nil
        // Chromium takes attributes it does not list: one it has no value for is off.
        default: return false
        }
    }

    private static func set(_ attribute: String, to isOn: Bool, in pid: pid_t) {
        // Chromium can answer with an error and still do it, so the answer says nothing.
        AXUIElementSetAttributeValue(application(pid), attribute as CFString, isOn ? kCFBooleanTrue : kCFBooleanFalse)
    }

    private static func application(_ pid: pid_t) -> AXUIElement {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, SystemAppText.timeout)
        return application
    }
}
