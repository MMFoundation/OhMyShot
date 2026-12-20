import Foundation
import OMSCore

/// A button of the toolbar under All-In-One's area, as Settings › Capture › All-In-One › Customize Toolbar… lists it: its
/// name there (`rawValue`, the same from version to version), its title, and its symbol. In their own order, the
/// toolbar's until another is chosen.
public enum AllInOneToolbarItem: String, CaseIterable, Sendable {
    case capture
    case copy
    case copyAndClose
    case copyWithoutHistory
    case save
    case markUp
    case pin
    case upload
    case selfTimer
    case text
    case translate
    case color
    case scroll
    case record

    /// Both special copy actions are optional so existing toolbar layouts stay unchanged.
    public var isHiddenByDefault: Bool { self == .copyAndClose || self == .copyWithoutHistory }

    /// Its name: its button's VoiceOver label (Capture's title), and its row in Customize Toolbar….
    public var title: String {
        switch self {
        case .capture: String(localized: "Capture", bundle: .module)
        case .copy: String(localized: "Copy", bundle: .module)
        case .copyAndClose: String(localized: "Copy & Close", bundle: .module)
        case .copyWithoutHistory: String(localized: "Copy Without History", bundle: .module)
        case .save: String(localized: "Save", bundle: .module)
        case .markUp: String(localized: "Mark Up", bundle: .module)
        case .pin: String(localized: "Pin", bundle: .module)
        case .upload: String(localized: "Upload", bundle: .module)
        case .selfTimer: String(localized: "Self-Timer", bundle: .module)
        case .text: String(localized: "Capture Text", bundle: .module)
        case .translate: String(localized: "Translate", bundle: .module)
        case .color: String(localized: "Pick Color", bundle: .module)
        case .scroll: String(localized: "Scrolling Capture", bundle: .module)
        case .record: String(localized: "Record", bundle: .module)
        }
    }

    /// Its button's symbol.
    public var systemImage: String {
        switch self {
        case .capture: "camera.viewfinder"
        case .copy: "doc.on.doc"
        case .copyAndClose: "arrow.right.doc.on.clipboard"
        case .copyWithoutHistory: "lock.doc"
        case .save: "square.and.arrow.down"
        case .markUp: "pencil.and.scribble"
        case .pin: "pin"
        case .upload: "icloud.and.arrow.up"
        case .selfTimer: "timer"
        case .text: "text.viewfinder"
        case .translate: "translate"
        case .color: "eyedropper"
        case .scroll: "arrow.up.and.down.text.horizontal"
        case .record: "record.circle"
        }
    }

    /// What its button does, and its key, as its tooltip says. `showsCopy`: Settings leave copying to Copy; when they copy
    /// every capture, Capture copies too, and says so.
    func help(showsCopy: Bool) -> String {
        switch self {
        case .capture:
            showsCopy
                ? String(localized: "Capture the area (Return)", bundle: .module)
                : String(localized: "Capture and copy the area (Return or ⌘C)", bundle: .module)
        case .copy: String(localized: "Capture and copy (⌘C)", bundle: .module)
        case .copyAndClose: String(localized: "Capture and copy, without a Quick Access card", bundle: .module)
        case .copyWithoutHistory: String(localized: "Copy just the image this time. Skip history, saving and uploading.", bundle: .module)
        case .save: String(localized: "Capture and save to the export folder (⌘S)", bundle: .module)
        case .markUp: String(localized: "Mark up the area in place (E) · ⌘E opens in editor", bundle: .module)
        case .pin: String(localized: "Capture and pin to the screen (P)", bundle: .module)
        case .upload: String(localized: "Capture and upload (U)", bundle: .module)
        case .selfTimer: String(localized: "Capture after a delay (D)", bundle: .module)
        case .text: String(localized: "Copy the text in the area (O)", bundle: .module)
        case .translate: String(localized: "Translate the text in the area (T)", bundle: .module)
        case .color: String(localized: "Pick a color from the screen (C)", bundle: .module)
        case .scroll: String(localized: "Capture the area as it scrolls (S)", bundle: .module)
        case .record: String(localized: "Record the area (R)", bundle: .module)
        }
    }

    /// What its button takes the area for; none for the Self-Timer, whose menu chooses the delay first.
    var choice: AllInOneChoice? {
        switch self {
        case .capture: .screenshot(nil)
        case .copy: .screenshot(.copy)
        case .copyAndClose: .copyAndClose
        case .copyWithoutHistory: .copyWithoutHistory
        case .save: .screenshot(.save)
        case .markUp: .markUp
        case .pin: .screenshot(.pin)
        case .upload: .screenshot(.upload)
        case .selfTimer: nil
        case .text: .text
        case .translate: .translate
        case .color: .color
        case .scroll: .scroll
        case .record: .record
        }
    }

    /// The toolbar's groups, each set apart from the next by a divider.
    enum Group {
        /// Capture alone.
        case capture
        /// Capture and copy, close, save, mark up, pin, or upload.
        case captureAnd
        /// The other ways to take the area: after a delay, its text, a color in it, scrolling, a recording.
        case otherWays
    }

    var group: Group {
        switch self {
        case .capture: .capture
        case .copy, .copyAndClose, .copyWithoutHistory, .save, .markUp, .pin, .upload: .captureAnd
        case .selfTimer, .text, .translate, .color, .scroll, .record: .otherWays
        }
    }

    /// The buttons the toolbar shows, in `layout`'s order, as runs of neighbours of one group, each run set apart from
    /// the next by a divider; in their own order the toolbar reads as it always has. Copy shows only while `showsCopy`,
    /// Upload only while `offersUpload` (a destination is set up).
    static func runs(in layout: ItemLayout, offersUpload: Bool, showsCopy: Bool) -> [[AllInOneToolbarItem]] {
        var runs: [[AllInOneToolbarItem]] = []
        for item in layout.arranged(allCases, id: \.rawValue, hiddenByDefault: \.isHiddenByDefault)
        where (item != .copy || showsCopy) && (item != .upload || offersUpload) {
            if let last = runs.last?.last, last.group == item.group {
                runs[runs.count - 1].append(item)
            } else {
                runs.append([item])
            }
        }
        return runs
    }
}
