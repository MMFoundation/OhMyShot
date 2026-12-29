import Foundation
import OMSCore

/// How a card's tools are named and drawn, on the card and in Settings › Quick Access › Customize Buttons….
extension CardSpots.Tool {
    /// The preview and its menu use the same name and symbol. The deletion action
    /// is resolved at display time because its wording follows the current setting.
    private static let labels: [Self: (title: String, symbol: String)] = [
        .close: (String(localized: "Close", bundle: .module), "xmark"),
        .more: (String(localized: "More", bundle: .module), "ellipsis"),
        .copy: (String(localized: "Copy", bundle: .module), "doc.on.doc"),
        .save: (String(localized: "Save", bundle: .module), "square.and.arrow.down"),
        .annotate: (String(localized: "Annotate", bundle: .module), "pencil.and.scribble"),
        .pin: (String(localized: "Pin to Screen", bundle: .module), "pin"),
        .upload: (String(localized: "Upload", bundle: .module), "icloud.and.arrow.up"),
        .recognizeText: (String(localized: "Recognize Text", bundle: .module), "text.viewfinder"),
        .airDrop: (String(localized: "AirDrop", bundle: .module), "dot.radiowaves.up.forward"),
        .share: (String(localized: "Share…", bundle: .module), "square.and.arrow.up"),
        .saveAs: (String(localized: "Save As…", bundle: .module), "square.and.arrow.down.on.square"),
        .copyText: (String(localized: "Copy Text", bundle: .module), "doc.plaintext"),
        .quickLook: (String(localized: "Quick Look", bundle: .module), "eye"),
        .open: (String(localized: "Open", bundle: .module), "arrow.up.forward.app"),
        .print: (String(localized: "Print…", bundle: .module), "printer"),
    ]

    func title(deletesImmediately: Bool = false) -> String {
        if self == .trash { return CaptureDeletionWording(immediately: deletesImmediately).action }
        return Self.labels[self]?.title ?? rawValue
    }

    func symbol(deletesImmediately: Bool = false) -> String {
        if self == .trash { return CaptureDeletionWording(immediately: deletesImmediately).symbol }
        return Self.labels[self]?.symbol ?? "questionmark"
    }

    /// What the tool's capsule reads where its name is too long for one; nil to read what its button is called.
    func pillTitle(deletesImmediately: Bool) -> String? {
        switch self {
        case .pin: String(localized: "Pin", bundle: .module)
        case .recognizeText: String(localized: "Read Text", bundle: .module)
        case .trash: deletesImmediately ? String(localized: "Delete", bundle: .module) : String(localized: "Trash", bundle: .module)
        default: nil
        }
    }
}
