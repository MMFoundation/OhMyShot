import AppKit
import Foundation
import OMSCore
import SwiftUI

/// The narrowest a settings pane gets, in points: room for its rows in English. A translation whose rows run longer
/// gives a wider one in its catalog, so nothing in a pane is cut off.
let paneWidth = CGFloat(Double(String(
    localized: "SETTINGS_PANE_WIDTH",
    defaultValue: "520",
    bundle: .module,
    comment: "The narrowest a Settings pane gets, in points. Not words: raise the number if your language's rows are cut off."
)) ?? 520)

extension EnvironmentValues {
    @Entry var settingsTab: SettingsTab?
}

private struct SettingsSectionNames: PreferenceKey {
    static var defaultValue: [String] { [] }
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Derive the toolbar menu from what this pane actually renders, including
    /// conditional groups such as installed model packs and shortcut groups.
    func settingsSection(_ title: String) -> some View {
        id(SettingsAnchor.section(title))
            .preference(key: SettingsSectionNames.self, value: [title])
    }
}

/// Both a form heading and a shortcut group can be a jump destination.
struct SettingsSectionLabel: View {
    let title: String
    var isSearchRow = false
    @Environment(SettingsSearchTarget.self) private var target: SettingsSearchTarget?
    @Environment(\.settingsTab) private var tab

    var body: some View {
        let request = target?.request(for: tab)
        let highlighted = request?.destination == .section(title) || (isSearchRow && request?.row == title)
        Text(verbatim: title)
            .font(.headline)
            .foregroundStyle(highlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A heading spans the grid without changing the width of either form column.
struct SettingsHeading: View {
    let title: String
    var first = false

    var body: some View {
        HStack(spacing: 10) {
            SettingsSectionLabel(title: title).fixedSize()
            Rectangle().fill(.separator).frame(height: 1)
        }
        .padding(.top, first ? 0 : 7)
        .gridCellUnsizedAxes(.horizontal)
        .settingsSection(title)
    }
}

/// One grid keeps labels, controls and help buttons aligned across the visible sections.
struct SettingsPane<Rows: View>: View {
    /// How a row's label lines up with its controls: on the first line of text by default, or centered
    /// for controls without text, such as shortcut recorders.
    var alignment: Alignment = .leadingFirstTextBaseline
    var spacing: CGFloat = 10
    @ViewBuilder var rows: Rows
    /// Where the sidebar's search sends the pane (absent in a pane shown on its own).
    @Environment(SettingsSearchTarget.self) private var target: SettingsSearchTarget?
    @Environment(\.settingsTab) private var tab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let request = target?.request(for: tab)
        ScrollViewReader { proxy in
            ScrollView {
                Grid(alignment: alignment, horizontalSpacing: 10, verticalSpacing: spacing) {
                    rows
                }
                .frame(maxWidth: paneWidth + 80)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                // The bottom padding can run below the fold without hiding a setting.
                geometry.contentSize.height - 20 > geometry.containerSize.height
            } action: { [target, tab] _, scrollable in
                guard let target, let tab else { return }
                target.setScrollable(scrollable, for: tab)
            }
            .onPreferenceChange(SettingsSectionNames.self) { [target, tab] titles in
                guard let target, let tab else { return }
                target.setSections(titles, for: tab)
            }
            .task(id: request) {
                guard let target, let request else { return }
                do {
                    // Scroll after initial layout, then after any content loaded on appearance has taken its room.
                    for delay in [50, 350] {
                        try await Task.sleep(for: .milliseconds(delay))
                        guard target.request == request else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            switch request.destination {
                            case .section(let section):
                                proxy.scrollTo(SettingsAnchor.section(section), anchor: .top)
                            case .row(let row):
                                proxy.scrollTo(row, anchor: .center)
                            }
                        }
                    }
                    try await Task.sleep(for: .milliseconds(1600))
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { target.clear(request) }
                } catch { return }
            }
        }
        .frame(minWidth: paneWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A row of a settings pane: its label right-aligned in the first column, its controls in the second, and, on the
/// first row of a group with something to explain, the group's help button in a third.
struct SettingsRow<Content: View>: View {
    let label: Text?
    /// The row's title, which the sidebar's search lands on (`SettingsTab.searchRows`); nil for a row it doesn't.
    var anchor: String?
    /// A fixed width for the label column, so the fields of one form line up whatever its rows say.
    var labelWidth: CGFloat?
    /// What the group this row heads explains, row by row; empty for a row that heads none, or whose group has nothing
    /// to explain.
    var help: [HelpTopic] = []
    @ViewBuilder var content: Content
    @Environment(SettingsSearchTarget.self) private var target: SettingsSearchTarget?
    @Environment(\.settingsTab) private var tab

    init(_ label: Text? = nil, labelWidth: CGFloat? = nil, help: [HelpTopic] = [], @ViewBuilder content: () -> Content) {
        self.label = label
        self.labelWidth = labelWidth
        self.help = help
        self.content = content()
    }

    /// A row titled `title`, already localized, which a search can land on.
    init(_ title: String, labelWidth: CGFloat? = nil, help: [HelpTopic] = [], @ViewBuilder content: () -> Content) {
        self.init(Text(title), labelWidth: labelWidth, help: help, content: content)
        anchor = title
    }

    var body: some View {
        let useFormWidth = tab != nil && tab != .shortcuts && labelWidth == nil
        let highlighted = anchor != nil && target?.request(for: tab)?.row == anchor
        GridRow {
            Group {
                if let labelWidth {
                    (label ?? Text(verbatim: "")).frame(width: labelWidth, alignment: .trailing)
                } else {
                    (label ?? Text(verbatim: ""))
                        .frame(minWidth: useFormWidth ? 92 : nil, alignment: .trailing)
                }
            }
            // The row a search opened the pane on says so in the accent for a moment, as a selection would.
            .foregroundStyle(highlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .id(anchor)
            .gridColumnAlignment(.trailing)
            content
                .frame(maxWidth: useFormWidth ? .infinity : nil, alignment: .leading)
                .background {
                    if highlighted {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.tint.opacity(0.10))
                            .padding(.horizontal, -5).padding(.vertical, -3)
                            .allowsHitTesting(false)
                    }
                }
            if !help.isEmpty {
                GroupHelp(help)
            }
        }
    }
}

struct CardCloseDelayPicker: View {
    let delays: [Int]
    @Binding var selection: Int
    let label: Text

    var body: some View {
        Picker(selection: $selection) {
            ForEach(delays, id: \.self) { seconds in
                if seconds == 0 {
                    Text("Never", bundle: .module).tag(seconds)
                } else if seconds == 1 {
                    Text("After 1 second", bundle: .module).tag(seconds)
                } else {
                    Text("After \(seconds) seconds", bundle: .module).tag(seconds)
                }
            }
        } label: { label }
        .labelsHidden()
        .fixedSize()
    }
}

/// The line between groups of rows.
struct SettingsDivider: View {
    var body: some View {
        Divider()
            .gridCellUnsizedAxes(.horizontal)
            .padding(.vertical, 4)
    }
}

/// A row's or a control's part of its group's help: its name as the pane shows it, then what it does.
struct HelpTopic {
    let title: String
    let text: Text

    /// `title` is already localized: the row's or the control's own name.
    init(_ title: String, _ text: Text) {
        self.title = title
        self.text = text
    }
}

/// The round help button of a group of rows, at the trailing end of its first row: a popover explaining the group's
/// rows one by one, each under its name in semibold, scrolling when it is taller than `maxHeight`.
struct GroupHelp: View {
    let topics: [HelpTopic]
    @State private var isShown = false
    static let width: CGFloat = 320
    static let maxHeight: CGFloat = 440

    init(_ topics: [HelpTopic]) {
        self.topics = topics
    }

    var body: some View {
        HelpLink { isShown.toggle() }
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                Self.content(topics)
            }
            .accessibilityLabel(Text("Help: \(topics.map(\.title).formatted(.list(type: .and)))", bundle: .module))
    }

    /// The popover's content: the topics in a column, in a scroll view as tall as they are, up to `maxHeight`.
    static func content(_ topics: [HelpTopic]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(topics.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(topics[index].title)
                            .fontWeight(.semibold)
                        topics[index].text
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
            .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maxHeight)
    }
}

/// The round help button beside a control, with a short explanation in a popover: in a destination's editor, where
/// each field has its own.
struct InfoButton: View {
    let text: Text
    let topic: Text?
    @State private var isShown = false

    init(_ text: Text, topic: Text? = nil) {
        self.text = text
        self.topic = topic
    }

    var body: some View {
        HelpLink { isShown.toggle() }
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                text
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 260, alignment: .leading)
                    .padding(14)
            }
            .accessibilityLabel(
                topic.map { Text("More information about \($0)", bundle: .module) }
                    ?? Text("More information", bundle: .module)
            )
            .accessibilityHint(text)
    }
}

/// A secure field for a secret, which says "Saved" instead of showing what the Keychain holds.
struct SecretInput: View {
    @Binding var text: String
    let isStored: Bool
    let label: Text

    var body: some View {
        HStack(spacing: 6) {
            SecureField(text: $text, prompt: isStored ? Text("Saved in Keychain", bundle: .module) : Text("Required", bundle: .module)) { label }
                .labelsHidden()
            // The lock takes the help button's place, so this field ends where the others do.
            ZStack {
                if isStored {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .help(Text("Saved in the Keychain. Type a new value to replace it.", bundle: .module))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 24, height: 1)
        }
    }
}

/// Where a form's Test stands: Sharing's Test Upload in a destination's editor, and Cloud reading's Test.
enum SettingsTestState: Equatable {
    case idle
    case running
    /// What came back: the test upload's link, or a sentence saying how it went.
    case succeeded(String)
    case failed(String)
}

/// A form's Test: the button, a spinner while it runs, and under them what it found, a green check or the orange
/// triangle with the failure's sentence, which can be selected for a bug report or a server's owner.
struct SettingsTestRow: View {
    let state: SettingsTestState
    let title: Text
    /// What the test does, as the button's tooltip and in a round help button beside it; nil for neither.
    var help: Text?
    /// Whether a success is a link, which can be selected and is cut in the middle when long; else a sentence.
    var succeedsWithLink = false
    let cancel: () -> Void
    let run: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let help {
                    button
                        .help(help)
                    InfoButton(help, topic: title)
                } else {
                    button
                }
                if state == .running {
                    ProgressView().controlSize(.small)
                    Button(action: cancel) {
                        Text("Cancel", bundle: .module)
                    }
                    .controlSize(.small)
                }
            }
            switch state {
            case .idle, .running:
                EmptyView()
            case .succeeded(let message):
                Label {
                    if succeedsWithLink {
                        Text(message)
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .truncationMode(.middle)
                    } else {
                        Text(message).lineLimit(3)
                    }
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .font(.callout)
            case .failed(let message):
                Label {
                    Text(message)
                        .textSelection(.enabled)
                        .lineLimit(4)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: 340, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var button: some View {
        Button(action: run) { title }
            .disabled(state == .running)
    }
}

/// A warning under a setting: the orange triangle, then what goes wrong or is missing, in the secondary callout ink.
struct SettingsWarning: View {
    let text: Text

    init(_ text: Text) {
        self.text = text
    }

    var body: some View {
        Label {
            text
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// The "…" button at the end of a row of a settings list, with the row's less used actions.
struct SettingsMoreMenu<Items: View>: View {
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel(Text("More", bundle: .module))
    }
}

extension View {
    func editableSettingsRow(edit: @escaping () -> Void, @ViewBuilder menuItems: @escaping () -> some View) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: edit)
            .contextMenu {
                Button(action: edit) { Text("Edit…", bundle: .module) }
                Divider()
                menuItems()
            }
    }

    /// The well a settings list or document sits in: a faint fill under rounded corners and a hairline edge.
    /// `clipped`, the content is cut to the corners too, for one that scrolls under them.
    func settingsWell(clipped: Bool = false) -> some View {
        modifier(SettingsWell(clipped: clipped))
    }
}

private struct SettingsWell: ViewModifier {
    let clipped: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let filled = content.background(.quaternary.opacity(0.5), in: shape)
        Group {
            if clipped {
                filled.clipShape(shape)
            } else {
                filled
            }
        }
        .overlay(
            shape.strokeBorder(
                contrast == .increased ? Color.primary.opacity(0.35) : Color(nsColor: .separatorColor),
                lineWidth: contrast == .increased ? 1 : 0.5
            )
        )
    }
}

/// Keep the permission prompt and its retry button together. Request access only on an explicit action.
struct AccessibilityToggle: View {
    @Binding var isOn: Bool
    let permissions: PermissionCenter?
    let title: Text
    let warning: Text
    /// Whether macOS was asked lives in UserDefaults, outside PermissionCenter’s observed statuses.
    @State private var askRevision = 0

    var body: some View {
        let _ = askRevision
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { isOn }, set: { on in
                isOn = on
                if on { allow() }
            })) { title }
            if isOn, let permissions, permissions.status(of: .accessibility) != .granted {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SettingsWarning(warning)
                    Button(action: allow) {
                        permissions.hasAsked(.accessibility) ? Text("Open System Settings", bundle: .module) : Text("Allow…", bundle: .module)
                    }
                    .accessibilityLabel(Text(verbatim: permissions.hasAsked(.accessibility)
                        ? Permission.accessibility.openSettingsLabel : Permission.accessibility.allowLabel))
                    .controlSize(.small)
                }
            }
        }
        .onAppear { if isOn { permissions?.refresh([.accessibility]) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isOn { permissions?.refresh([.accessibility]) }
        }
    }

    private func allow() {
        guard let permissions else { return }
        permissions.refresh([.accessibility])
        guard permissions.status(of: .accessibility) != .granted else { return }
        if permissions.hasAsked(.accessibility) {
            permissions.openSystemSettings(for: .accessibility)
        } else {
            Task {
                await permissions.request(.accessibility)
                askRevision += 1
            }
        }
    }
}
