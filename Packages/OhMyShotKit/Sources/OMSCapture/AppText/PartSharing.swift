import AppKit
import ApplicationServices
import OMSCore
import os
import Synchronization

/// Apps built on Chromium (Chrome, Arc, Electron apps) share only their window until something asks for the rest. An
/// area that snaps to parts asks the app under the pointer, and `restore` puts each one back when the overlay goes.
nonisolated enum PartSharing {
    private struct Asked {
        let application: AXUIElement
        /// The attributes turned on here, and nothing that VoiceOver or another tool already had on.
        let attributes: [CFString]
    }

    private static let asked = Mutex<[pid_t: Asked]>([:])

    /// Asks app `pid` to share its parts; true when it was asked just now, so they are still on their way.
    static func ask(_ pid: pid_t) -> Bool {
        guard AppText.isAllowed else { return false }
        return asked.withLock { asked in
            guard asked[pid] == nil, let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL,
                  let engine = engine(of: bundle) else { return false }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, SystemAppText.timeout)
            let wanted = engine == .electron ? ["AXManualAccessibility"] : ["AXManualAccessibility", "AXEnhancedUserInterface"]
            let off = wanted.map { $0 as CFString }.filter { !isOn($0, in: application) }
            // Chromium can answer with an error and still do it, so the answers say nothing.
            for attribute in off { AXUIElementSetAttributeValue(application, attribute, kCFBooleanTrue) }
            asked[pid] = Asked(application: application, attributes: off)
            Log.capture.notice("Asked app \(pid, privacy: .public) to share its parts")
            return !off.isEmpty
        }
    }

    /// Turns off again what `ask` turned on.
    static func restore() {
        asked.withLock { asked in
            for app in asked.values {
                for attribute in app.attributes { AXUIElementSetAttributeValue(app.application, attribute, kCFBooleanFalse) }
            }
            asked = [:]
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

    private static func isOn(_ attribute: CFString, in application: AXUIElement) -> Bool {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(application, attribute, &value) == .success && value as? Bool == true
    }
}
