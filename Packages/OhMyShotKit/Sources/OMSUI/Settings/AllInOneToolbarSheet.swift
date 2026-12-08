import OMSCore
import SwiftUI

/// Settings › Capture › All-In-One › Customize Toolbar…: which buttons the toolbar under All-In-One's area shows, each with
/// a checkbox, dragged into the order wanted; Copy & Close is left out until it is checked. Every change is kept at once;
/// Done only closes.
struct AllInOneToolbarSheet: View {
    @Bindable var settings: SettingsStore
    /// The toolbar's buttons in their own order.
    let choices: [LayoutChoice]

    var body: some View {
        CustomizeLayoutSheet(
            title: Text("All-In-One Toolbar", bundle: .module),
            message: Text("Choose the buttons the toolbar under an All-In-One area shows, and drag them into the order you want. A button left out keeps its key. Copy shows only while screenshots aren’t copied after capture, and Upload once a destination is set up.", bundle: .module),
            lists: [.init(header: nil, items: choices)],
            layout: $settings.allInOneToolbar
        )
    }
}
