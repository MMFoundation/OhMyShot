import AppKit
import Foundation
import OMSCore

/// How each tool presents itself wherever it is offered (the editor's rail, the in-place toolbar, the
/// style capsule, the canvas's keys and undo steps): what the editor's keys call it, its symbol, its name,
/// its help tag, and the name of the undo step a shape it drags out makes. Kept together, each switch naming
/// every tool, so a new tool is given all of them at once.
nonisolated extension AnnotationTool {
    /// What the editor's keys call the tool, which Settings › Shortcuts gives the key that picks it: V, A, L, and
    /// the others until changed (`EditorShortcut.defaultKey`).
    public var shortcut: EditorShortcut {
        switch self {
        case .select: .select
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .pen: .pen
        case .highlighter: .highlighter
        case .highlightBox: .highlightBox
        case .text: .text
        case .counter: .counter
        case .redact: .redact
        case .spotlight: .spotlight
        case .magnifier: .magnifier
        case .crop: .crop
        case .background: .background
        }
    }

    /// The SF Symbol on the tool's chip.
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .pen: "scribble.variable"
        case .highlighter: "highlighter"
        case .highlightBox: "rectangle.inset.filled"
        case .text: "textformat"
        case .counter: "1.circle"
        case .redact: "checkerboard.rectangle"
        case .spotlight: "circle.dashed.inset.filled"
        case .magnifier: "plus.magnifyingglass"
        case .crop: "crop"
        case .background: "photo.artframe"
        }
    }

    var name: String {
        switch self {
        case .select: String(localized: "Select", bundle: .module)
        case .arrow: String(localized: "Arrow", bundle: .module)
        case .line: String(localized: "Line", bundle: .module)
        case .rectangle: String(localized: "Rectangle", bundle: .module)
        case .ellipse: String(localized: "Ellipse", bundle: .module)
        case .pen: String(localized: "Pen", bundle: .module)
        case .highlighter: String(localized: "Highlighter", bundle: .module)
        case .highlightBox: String(localized: "Highlight Box", bundle: .module)
        case .text: String(localized: "Text", bundle: .module)
        case .counter: String(localized: "Counter", bundle: .module)
        case .redact: String(localized: "Redact", bundle: .module)
        case .spotlight: String(localized: "Spotlight", bundle: .module)
        case .magnifier: String(localized: "Magnifier", bundle: .module)
        case .crop: String(localized: "Crop", bundle: .module)
        case .background: String(localized: "Background", bundle: .module)
        }
    }

    /// The tool's help tag: its name and `key`, the one that picks it now, and under them what its chip cannot show: how
    /// the highlighter meets text, and that a tool put down after one mark stays in hand after a double-click (the ring
    /// around its chip), unless Settings keep every tool in hand.
    func help(key: EditorKey?, keepsToolsInHand: Bool = false, locked: Bool = false) -> String {
        let title = key.map { "\(name) (\($0.displayString))" } ?? name
        if self == .highlighter {
            return title + "\n" + String(localized: "Snaps to text. Hold ⌘ to draw freely.", bundle: .module)
        }
        if isPutDownAfterMark, locked {
            return title + "\n" + String(localized: "Locked. Click to unlock.", bundle: .module)
        }
        if isPutDownAfterMark, !keepsToolsInHand {
            return title + "\n" + String(localized: "Double-click to keep it in hand.", bundle: .module)
        }
        return title
    }

    /// The undo step a mark dragged out with the tool makes.
    var addName: String {
        switch self {
        case .arrow: String(localized: "Add Arrow", bundle: .module)
        case .line: String(localized: "Add Line", bundle: .module)
        case .rectangle: String(localized: "Add Rectangle", bundle: .module)
        case .ellipse: String(localized: "Add Ellipse", bundle: .module)
        case .highlightBox: String(localized: "Add Highlight Box", bundle: .module)
        case .redact: String(localized: "Add Redaction", bundle: .module)
        case .spotlight: String(localized: "Add Spotlight", bundle: .module)
        case .magnifier: String(localized: "Add Magnifier", bundle: .module)
        // Named by their own undo steps (Draw, Highlight, Add Text, Add Counter), or drawing nothing.
        case .select, .pen, .highlighter, .text, .counter, .crop, .background: String(localized: "Add Mark", bundle: .module)
        }
    }
}

extension AnnotationTool {
    /// The tool `event` picks by the editor's keys in `shortcuts`, offered where it is pressed or not: the one way from
    /// a key to a tool, for every surface that picks tools by the editor's keys.
    public static func picked(by event: NSEvent, in shortcuts: EditorShortcuts = .shared) -> AnnotationTool? {
        shortcuts.action(for: event).flatMap(\.tool)
    }
}

nonisolated extension EditorShortcut {
    /// The tool it picks; nil for an action.
    public var tool: AnnotationTool? {
        AnnotationTool.allCases.first { $0.shortcut == self }
    }
}
