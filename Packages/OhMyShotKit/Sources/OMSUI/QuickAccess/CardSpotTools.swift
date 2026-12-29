import Foundation
import OMSCore

/// How a card's tools are named and drawn, on the card and in Settings › Quick Access › Customize Buttons….
extension CardSpots.Tool {
    func title(deletesImmediately: Bool = false) -> String {
        switch self {
        case .close: String(localized: "Close", bundle: .module)
        case .more: String(localized: "More", bundle: .module)
        case .copy: String(localized: "Copy", bundle: .module)
        case .save: String(localized: "Save", bundle: .module)
        case .annotate: String(localized: "Annotate", bundle: .module)
        case .pin: String(localized: "Pin to Screen", bundle: .module)
        case .upload: String(localized: "Upload", bundle: .module)
        case .recognizeText: String(localized: "Recognize Text", bundle: .module)
        case .trash: CaptureDeletionWording(immediately: deletesImmediately).action
        case .airDrop: String(localized: "AirDrop", bundle: .module)
        case .share: String(localized: "Share…", bundle: .module)
        case .saveAs: String(localized: "Save As…", bundle: .module)
        case .copyText: String(localized: "Copy Text", bundle: .module)
        case .quickLook: String(localized: "Quick Look", bundle: .module)
        case .open: String(localized: "Open", bundle: .module)
        case .print: String(localized: "Print…", bundle: .module)
        }
    }

    func symbol(deletesImmediately: Bool = false) -> String {
        switch self {
        case .close: "xmark"
        case .more: "ellipsis"
        case .copy: "doc.on.doc"
        case .save: "square.and.arrow.down"
        case .annotate: "pencil.and.scribble"
        case .pin: "pin"
        case .upload: "icloud.and.arrow.up"
        case .recognizeText: "text.viewfinder"
        case .trash: CaptureDeletionWording(immediately: deletesImmediately).symbol
        case .airDrop: "dot.radiowaves.up.forward"
        case .share: "square.and.arrow.up"
        case .saveAs: "square.and.arrow.down.on.square"
        case .copyText: "doc.plaintext"
        case .quickLook: "eye"
        case .open: "arrow.up.forward.app"
        case .print: "printer"
        }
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
