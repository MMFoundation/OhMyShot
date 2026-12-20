import CoreGraphics
import Foundation

public enum AutomationURLError: Error, Equatable, Sendable {
    case wrongScheme(String?)
    case unknownCommand(String)
    case missingParameter(String)
    case invalidParameter(name: String, value: String)
    /// `display=` names a display that is not attached.
    case noSuchDisplay(Int)
    /// The area given lies outside its display.
    case areaOffDisplay(CGRect)
    case displayChanged
}

extension AutomationRegion {
    /// A request's screen at the time it was made. The same number can refer to a different screen
    /// by the time a permission prompt or a countdown finishes.
    public struct Target: Equatable, Sendable {
        public let display: DisplayInfo
        public let area: CGRect?

        public func isAvailable(in layout: DisplayLayout) -> Bool {
            layout.display(id: display.id) == display
        }
    }

    /// Where the area lies in AppKit's global space: on the display numbered `display`, else the one under
    /// `pointer`, else the primary. Nil when no area is given, and the user chooses one. An area reaching
    /// past its display is cut to it.
    public func area(in layout: DisplayLayout, pointer: CGPoint) throws(AutomationURLError) -> CGRect? {
        guard rect != nil || display != nil else { return nil }
        return try resolved(in: layout, pointer: pointer).area
    }

    /// Validate a numbered display even when the user will choose the area. Keep the resolved display
    /// alongside its global rect so a delayed capture never looks the number up a second time.
    public func resolved(in layout: DisplayLayout, pointer: CGPoint) throws(AutomationURLError) -> Target {
        let found = if let display { layout.display(number: display) } else { layout.display(at: pointer) ?? layout.primary }
        guard let found else { throw .noSuchDisplay(display ?? 1) }
        guard let rect else { return Target(display: found, area: nil) }
        let area = layout.globalRect(fromLocal: rect, on: found).intersection(found.frame)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { throw .areaOffDisplay(rect) }
        return Target(display: found, area: area)
    }
}

/// Parses `<scheme>://<command>?<parameters>` URLs. Unknown parameters are ignored, so callers written
/// for newer versions of CleanShot's API keep working.
public enum AutomationURLParser {
    public enum Preset: Equatable, Sendable {
        case id(UUID)
        case name(String)
    }

    public enum Action: Equatable, Sendable {
        case command(AutomationCommand)
        case runPreset(Preset)
    }

    public static func parse(_ url: URL, scheme: String) -> Result<AutomationCommand, AutomationURLError> {
        parseAction(url, scheme: scheme).flatMap { action in
            switch action {
            case .command(let command): .success(command)
            case .runPreset: .failure(.unknownCommand((url.host(percentEncoded: false) ?? "").lowercased()))
            }
        }
    }

    public static func parseAction(_ url: URL, scheme: String) -> Result<Action, AutomationURLError> {
        guard url.scheme?.lowercased() == scheme.lowercased() else {
            return .failure(.wrongScheme(url.scheme))
        }
        let name = (url.host(percentEncoded: false) ?? "").lowercased()
        let runsPreset = name == "run-preset" || name == "custom-shortcut"
        do {
            let parameters = try Parameters(url: url, command: name, runsPreset: runsPreset)
            if runsPreset { return .success(.runPreset(try parameters.preset())) }
            return .success(.command(try command(named: name, parameters: parameters)))
        } catch let error as AutomationURLError {
            return .failure(error)
        } catch {
            return .failure(.unknownCommand(name))
        }
    }

    private static func command(named name: String, parameters p: Parameters) throws -> AutomationCommand {
        switch name {
        case "all-in-one":
            return .allInOne(try p.region())
        case "capture-area":
            return .captureArea(try p.region(), action: try p.action())
        case "capture-previous-area":
            return .capturePreviousArea(action: try p.action())
        case "capture-fullscreen":
            let region = try p.region()
            guard region.rect == nil else { throw AutomationURLError.invalidParameter(name: "x", value: p.values["x"] ?? "") }
            return .captureFullscreen(action: try p.action(), display: region.display, cursor: try p.bool("cursor"))
        case "capture-window":
            return .captureWindow(action: try p.action())
        case "self-timer":
            return .selfTimer(action: try p.action(), region: try p.region(), seconds: try p.seconds(), cursor: try p.bool("cursor"))
        case "scrolling-capture":
            return .scrollingCapture(
                try p.region(),
                start: try p.bool("start") ?? false,
                autoscroll: try p.bool("autoscroll") ?? false
            )
        case "pin":
            return .pin(file: try p.file())
        case "record-screen":
            return .recordScreen(try p.region())
        case "capture-text":
            return .captureText(file: try p.file(), region: try p.region(), lineBreaks: try p.bool("linebreaks"))
        case "capture-formula":
            return .captureFormula(file: try p.file(), region: try p.region())
        case "annotate-area":
            return .annotateArea(try p.region())
        case "translate-area":
            return .translateArea(try p.region())
        case "pick-color":
            return .pickColor
        case "measure":
            return .measure
        case "draw-on-screen":
            return .drawOnScreen
        case "screen-guides", "guides":
            return .screenGuides
        case "save-replay":
            return .saveReplay
        case "toggle-replay":
            return .toggleReplay
        case "replay-overlay", "toggle-replay-overlay":
            return .toggleReplayOverlay
        case "open-annotate":
            return .openAnnotate(file: try p.file())
        case "open-from-clipboard":
            return .openFromClipboard
        case "pin-from-clipboard":
            return .pinFromClipboard
        case "toggle-pins":
            return .togglePins
        case "toggle-desktop-icons":
            return .toggleDesktopIcons
        case "hide-desktop-icons":
            return .hideDesktopIcons
        case "show-desktop-icons":
            return .showDesktopIcons
        case "add-quick-access-overlay":
            guard let file = try p.file() else { throw AutomationURLError.missingParameter("filepath") }
            return .addQuickAccessOverlay(file: file)
        case "open-history":
            return .openHistory
        case "restore-recently-closed":
            return .restoreRecentlyClosed
        case "open-settings":
            return .openSettings(tab: SettingsTab(urlTab: p.values["tab"]))
        default:
            throw AutomationURLError.unknownCommand(name)
        }
    }
}

private struct Parameters {
    let values: [String: String]

    init(url: URL, command: String, runsPreset: Bool) throws(AutomationURLError) {
        var parameters: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            let key = item.name.lowercased()
            let selectsPreset = runsPreset && (key == "id" || key == "name")
            let selectsTarget = (command == "capture-fullscreen" || command == "self-timer")
                && ["display", "cursor", "x", "y", "width", "height"].contains(key)
            let setsDelay = command == "self-timer" && key == "seconds"
            if parameters[key] != nil, selectsPreset || selectsTarget || setsDelay {
                throw .invalidParameter(name: key, value: item.value ?? "")
            }
            parameters[key] = item.value ?? ""
        }
        values = parameters
    }

    func preset() throws(AutomationURLError) -> AutomationURLParser.Preset {
        if let raw = values["id"] {
            if let name = values["name"] { throw .invalidParameter(name: "name", value: name) }
            guard let id = UUID(uuidString: raw) else { throw .invalidParameter(name: "id", value: raw) }
            return .id(id)
        }
        guard let raw = values["name"] else { throw .missingParameter("id or name") }
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw .invalidParameter(name: "name", value: raw) }
        return .name(title)
    }

    /// `x`, `y`, `width`, and `height` come as a set or not at all; `display` may come alone.
    func region() throws -> AutomationRegion {
        let rect = try rectangle()
        var display: Int?
        if let raw = values["display"] {
            guard let number = Int(raw), number >= 1 else {
                throw AutomationURLError.invalidParameter(name: "display", value: raw)
            }
            display = number
        }
        return AutomationRegion(rect: rect, display: display)
    }

    func seconds() throws(AutomationURLError) -> Int? {
        guard let raw = values["seconds"] else { return nil }
        guard let seconds = Int(raw), (1...99).contains(seconds) else {
            throw .invalidParameter(name: "seconds", value: raw)
        }
        return seconds
    }

    private func rectangle() throws -> CGRect? {
        let names = ["x", "y", "width", "height"]
        let given = names.filter { values[$0] != nil }
        guard !given.isEmpty else { return nil }
        guard given.count == names.count else {
            let missing = names.first { values[$0] == nil } ?? "x"
            throw AutomationURLError.missingParameter(missing)
        }
        let x = try number("x"), y = try number("y")
        let width = try number("width"), height = try number("height")
        guard width > 0 else { throw AutomationURLError.invalidParameter(name: "width", value: values["width"] ?? "") }
        guard height > 0 else { throw AutomationURLError.invalidParameter(name: "height", value: values["height"] ?? "") }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func action() throws -> CaptureAction? {
        guard let raw = values["action"] else { return nil }
        guard let action = CaptureAction(rawValue: raw.lowercased()) else {
            throw AutomationURLError.invalidParameter(name: "action", value: raw)
        }
        return action
    }

    /// An absolute path, optionally starting with `~`. Existence is checked by whoever opens it.
    func file() throws -> URL? {
        guard let raw = values["filepath"] else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else {
            throw AutomationURLError.invalidParameter(name: "filepath", value: raw)
        }
        return URL(filePath: path).standardizedFileURL
    }

    func bool(_ name: String) throws -> Bool? {
        guard let raw = values[name] else { return nil }
        switch raw.lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: throw AutomationURLError.invalidParameter(name: name, value: raw)
        }
    }

    private func number(_ name: String) throws -> CGFloat {
        let raw = values[name] ?? ""
        guard let value = Double(raw), value.isFinite else {
            throw AutomationURLError.invalidParameter(name: name, value: raw)
        }
        return CGFloat(value)
    }
}
