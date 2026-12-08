import OMSCore
import SwiftUI

/// Settings › Quick Access › Customize Buttons…: which buttons a Quick Access card shows, each with a checkbox, dragged
/// into the order wanted: Copy and Save in its middle, the rest down its sides, where AirDrop and Share… are left out
/// until they are checked. Every change is kept at once; Done only closes.
struct QuickAccessButtonsSheet: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        CustomizeLayoutSheet(
            title: Text("Card Buttons", bundle: .module),
            message: Text("Choose the buttons a Quick Access card shows, and drag them into the order you want. Down the sides, the first half stand under Close and the rest under More; a button a short card has no room for stays in its More menu, which has every action. Upload shows once a destination is set up, and Pin to Screen and Recognize Text only on screenshots.", bundle: .module),
            lists: [
                .init(header: Text("Middle", bundle: .module), items: Self.capsules),
                .init(header: Text("Sides", bundle: .module), items: Self.sides(deletesImmediately: settings.deletesCapturesImmediately)),
            ],
            layout: $settings.quickAccessButtons
        )
    }

    /// Copy and Save, in their own order.
    static var capsules: [LayoutChoice] {
        CardControlLayout.Capsule.allCases.map { capsule in
            switch capsule {
            case .copy: LayoutChoice(id: capsule.rawValue, title: String(localized: "Copy", bundle: .module), systemImage: "doc.on.doc")
            case .save: LayoutChoice(id: capsule.rawValue, title: String(localized: "Save", bundle: .module), systemImage: "square.and.arrow.down")
            }
        }
    }

    /// The side buttons in their own order, Move to Trash named as Delete does what Settings › General › Deleting says.
    static func sides(deletesImmediately: Bool) -> [LayoutChoice] {
        let deletion = CaptureDeletionWording(immediately: deletesImmediately)
        return CardControlLayout.Extra.allCases.map { extra in
            let (title, symbol): (String, String) = switch extra {
            case .annotate: (String(localized: "Annotate or Edit", bundle: .module), "pencil.and.scribble")
            case .pin: (String(localized: "Pin to Screen", bundle: .module), "pin")
            case .upload: (String(localized: "Upload", bundle: .module), "icloud.and.arrow.up")
            case .recognizeText: (String(localized: "Recognize Text", bundle: .module), "text.viewfinder")
            case .trash: (deletion.action, deletion.symbol)
            case .airDrop: (String(localized: "AirDrop", bundle: .module), "dot.radiowaves.up.forward")
            case .share: (String(localized: "Share…", bundle: .module), "square.and.arrow.up")
            }
            return LayoutChoice(id: extra.rawValue, title: title, systemImage: symbol, hiddenByDefault: extra.isHiddenByDefault)
        }
    }
}
