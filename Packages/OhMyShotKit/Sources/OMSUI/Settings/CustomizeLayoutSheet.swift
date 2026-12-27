import OMSCore
import SwiftUI

/// An item as a Customize sheet lists it: its name in the layout (`ItemLayout`), its title and symbol, and whether it is
/// left out until it is chosen.
public struct LayoutChoice: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String?
    /// Left out until it is chosen, as Copy & Close is on All-In-One's toolbar.
    public let hiddenByDefault: Bool

    public init(id: String, title: String, systemImage: String?, hiddenByDefault: Bool = false) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.hiddenByDefault = hiddenByDefault
    }
}

/// Visibility and accessible reordering for a single item or category in a layout.
struct LayoutChoiceRow: View {
    let item: LayoutChoice
    @Binding var layout: ItemLayout
    let move: (Int) -> Void

    var body: some View {
        Toggle(isOn: Binding(
            get: { layout.shows(item.id, hiddenByDefault: item.hiddenByDefault) },
            set: { layout.set(item.id, shown: $0, hiddenByDefault: item.hiddenByDefault) }
        )) {
            Label {
                Text(verbatim: item.title)
            } icon: {
                // One width for every symbol, so the names line up.
                Image(systemName: item.systemImage ?? "square.dashed")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
            }
        }
        // Dragging is out of VoiceOver's reach: move a place at a time instead.
        .accessibilityAction(named: Text("Move Up", bundle: .module)) { move(-1) }
        .accessibilityAction(named: Text("Move Down", bundle: .module)) { move(1) }
    }
}

/// Customize All-In-One’s toolbar or the Quick Access card buttons by checking and dragging items.
/// Every change is kept at once. Done only closes the sheet.
struct CustomizeLayoutSheet: View {
    /// One of the sheet's lists: its header (none for a sheet of one list), and its items in their own order.
    struct ItemList {
        let header: Text?
        let items: [LayoutChoice]
    }

    let title: Text
    let message: Text
    let lists: [ItemList]
    @Binding var layout: ItemLayout
    @Environment(\.dismiss) private var dismiss
    /// Each list's items as they stand.
    @State private var arranged: [[LayoutChoice]]

    init(title: Text, message: Text, lists: [ItemList], layout: Binding<ItemLayout>) {
        self.title = title
        self.message = message
        self.lists = lists
        _layout = layout
        _arranged = State(initialValue: lists.map {
            layout.wrappedValue.arranged($0.items, includingHidden: true, id: \.id, hiddenByDefault: \.hiddenByDefault)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
                .font(.headline)
            message
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(lists.indices, id: \.self) { index in
                    if !arranged[index].isEmpty {
                        Section {
                            rows(index)
                        } header: {
                            lists[index].header
                        }
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .frame(height: 440)
            HStack {
                Button {
                    layout = ItemLayout()
                    arranged = lists.map(\.items)
                } label: {
                    Text("Restore Defaults", bundle: .module)
                }
                .disabled(layout.isDefault)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Done", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func rows(_ list: Int) -> some View {
        ForEach(arranged[list]) { item in
            LayoutChoiceRow(item: item, layout: $layout) { move(item, by: $0, in: list) }
        }
        .onMove { from, to in
            arranged[list].move(fromOffsets: from, toOffset: to)
            keep()
        }
    }

    private func move(_ item: LayoutChoice, by step: Int, in list: Int) {
        guard let index = arranged[list].firstIndex(of: item), arranged[list].indices.contains(index + step) else { return }
        arranged[list].swapAt(index, index + step)
        keep()
    }

    /// Keeps the order as the lists now stand, or none while it is the items' own.
    private func keep() {
        layout.reorder(arranged.flatMap { $0 }.map(\.id), defaultOrder: lists.flatMap(\.items).map(\.id))
    }
}
