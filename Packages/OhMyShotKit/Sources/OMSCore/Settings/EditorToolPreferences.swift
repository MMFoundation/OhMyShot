import Foundation
import Observation

/// Settings › Capture › Mark Up controls the starting tool, whether tools stay in hand, and
/// whether copying or saving a picture closes the editor window.
@MainActor
@Observable
public final class EditorToolPreferences {
    public static let shared = EditorToolPreferences()

    /// Posted after a choice changes, for the sessions and views that follow it without observing it.
    public static let didChange = Notification.Name("OhMyShot.EditorToolPreferencesDidChange")

    /// What in-place Mark Up starts with: one of the tools it offers, Select among them, or the one last in hand there.
    public enum OpeningTool: Hashable, Sendable {
        /// The tool last in hand in place; Select until there has been one.
        case lastUsed
        case tool(EditorShortcut)

        public static let `default` = OpeningTool.tool(.select)

        /// The tools in-place Mark Up offers, in its toolbar's groups: pointing, drawing, words and numbers, hiding and
        /// showing. Crop and Background are the editor's alone.
        public static let toolGroups: [[EditorShortcut]] = [
            [.select],
            [.arrow, .line, .rectangle, .ellipse, .pen, .highlighter, .highlightBox],
            [.text, .counter],
            [.redact, .spotlight, .magnifier],
        ]

        /// Whether in-place Mark Up offers `tool`.
        public static func isOffered(_ tool: EditorShortcut) -> Bool {
            toolGroups.contains { $0.contains(tool) }
        }

        /// As it is kept: "lastUsed", or the tool's own name.
        public var rawValue: String {
            switch self {
            case .lastUsed: "lastUsed"
            case .tool(let tool): tool.rawValue
            }
        }

        /// Nil for anything but "lastUsed" or a tool in-place Mark Up offers.
        public init?(rawValue: String) {
            if rawValue == "lastUsed" {
                self = .lastUsed
            } else if let tool = EditorShortcut(rawValue: rawValue), Self.isOffered(tool) {
                self = .tool(tool)
            } else {
                return nil
            }
        }
    }

    /// The tool in-place Mark Up starts with: Select, as it always has, until another is chosen.
    public var inPlaceOpeningTool: OpeningTool {
        didSet {
            guard inPlaceOpeningTool != oldValue else { return }
            defaults.set(inPlaceOpeningTool.rawValue, forKey: Self.openingToolKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// Whether a tool that is put down after one mark stays in hand, in place and in the editor's window, as a
    /// double-click on its chip keeps it: off until chosen, each such tool then put down after its mark.
    public var keepsToolsInHand: Bool {
        didSet {
            guard keepsToolsInHand != oldValue else { return }
            defaults.set(keepsToolsInHand, forKey: Self.keepsToolsKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// The tool last in hand in place, the one Mark Up started with or one picked up since, which Mark Up starts with
    /// when the last one used is chosen. Kept, not chosen: Restore Defaults leaves it.
    public var lastInPlaceTool: EditorShortcut? {
        didSet {
            guard lastInPlaceTool != oldValue else { return }
            defaults.set(lastInPlaceTool?.rawValue, forKey: Self.lastToolKey)
        }
    }

    /// The tool in-place Mark Up starts with now: the one chosen, or the one last in hand in place.
    public var inPlaceStartingTool: EditorShortcut {
        switch inPlaceOpeningTool {
        case .tool(let tool): tool
        case .lastUsed: lastInPlaceTool ?? .select
        }
    }

    /// Whether the editor's window closes once ⌘C or Save has the picture out of it, as its Copy & Close does.
    public var closesAfterCopyOrSave: Bool {
        didSet {
            guard closesAfterCopyOrSave != oldValue else { return }
            defaults.set(closesAfterCopyOrSave, forKey: Self.closesKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// Whether ⌘C and Save on a capture both write over its saved copy and copy the picture.
    public var replacesSavedCopy: Bool {
        didSet {
            guard replacesSavedCopy != oldValue else { return }
            defaults.set(replacesSavedCopy, forKey: Self.replacesKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    private static let closesKey = "annotation.closesAfterCopyOrSave"
    private static let replacesKey = "annotation.replacesSavedCopy"
    private static let openingToolKey = "annotation.inPlaceOpeningTool"
    private static let keepsToolsKey = "annotation.keepsToolsInHand"
    private static let lastToolKey = "annotation.lastInPlaceTool"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        inPlaceOpeningTool = defaults.string(forKey: Self.openingToolKey).flatMap(OpeningTool.init(rawValue:)) ?? .default
        keepsToolsInHand = defaults.bool(forKey: Self.keepsToolsKey)
        closesAfterCopyOrSave = defaults.bool(forKey: Self.closesKey)
        replacesSavedCopy = defaults.bool(forKey: Self.replacesKey)
        lastInPlaceTool = defaults.string(forKey: Self.lastToolKey)
            .flatMap(EditorShortcut.init(rawValue:))
            .flatMap { OpeningTool.isOffered($0) ? $0 : nil }
    }

    /// Every choice back as a new install has them, as Settings › General › Reset to Default Settings… puts every setting
    /// back.
    public func restoreDefaults() {
        inPlaceOpeningTool = .default
        keepsToolsInHand = false
        closesAfterCopyOrSave = false
        replacesSavedCopy = false
        defaults.removeObject(forKey: Self.openingToolKey)
        defaults.removeObject(forKey: Self.keepsToolsKey)
        defaults.removeObject(forKey: Self.closesKey)
        defaults.removeObject(forKey: Self.replacesKey)
    }
}
