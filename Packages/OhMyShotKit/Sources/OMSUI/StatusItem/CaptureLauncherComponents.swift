import AppKit
import KeyboardShortcuts
import OMSCore
import OMSDesign
import SwiftUI

/// A command with a global shortcut in Cards view: its symbol, name, and an inline-editable shortcut capsule.
struct LauncherTile: View {
    let entry: StatusItemController.Entry
    let isHighlighted: Bool
    let isRinged: Bool
    let shortcutSession: LauncherShortcutSession
    let hover: (Bool) -> Void
    let perform: (StatusItemController.Entry) -> Void
    let editShortcutInSettings: (CaptureShortcut) -> Void
    let onHide: (() -> Void)?
    let onCustomize: (() -> Void)?

    var body: some View {
        let title = entry.currentTitle?() ?? entry.title
        let isEnabled = entry.isEnabled?() != false
        ZStack(alignment: .bottom) {
            Button { perform(entry) } label: {
                VStack(spacing: 4) {
                    Image(systemName: entry.currentSystemImage?() ?? entry.systemImage ?? "viewfinder").font(.system(size: 18))
                        .frame(height: 24)
                    // A long name in another language is drawn a little smaller before it is cut short.
                    Text(verbatim: title).font(.system(size: 11, weight: .medium))
                        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
                        .frame(height: 28, alignment: .top)
                    // The room the keys' button takes, over the tile.
                    Color.clear.frame(height: 19)
                }
                .padding(.horizontal, 2).padding(.top, 10).padding(.bottom, 7)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(LauncherButtonStyle(cornerRadius: 10, filled: true, highlighted: isHighlighted, ringed: isRinged))
            .disabled(!isEnabled)
            .help(title)
            .accessibilityLabel(Text(verbatim: title))
            .modifier(LauncherCommandFocus(selected: isRinged, title: title))
            if let shortcut = entry.shortcut {
                InlineShortcutCapsule(
                    shortcut: shortcut,
                    title: title,
                    session: shortcutSession,
                    compact: false,
                    openInSettings: { editShortcutInSettings(shortcut) }
                )
                .padding(.horizontal, 4).padding(.bottom, 7)
            }
        }
        .contextMenu {
            itemContextMenu(shortcut: entry.shortcut, session: shortcutSession, openInSettings: editShortcutInSettings,
                            onHide: onHide, onCustomize: onCustomize)
        }
        .onHover { hover($0 && isEnabled) }
    }
}

/// Shared by Compact List and the paired Tools rows in Cards: symbol, title, and right-aligned
/// inline-editable shortcut capsule (or submenu chevron / checkmark).
struct CompactLauncherRow: View {
    var paired = false
    let entry: StatusItemController.Entry
    let isHighlighted: Bool
    let isRinged: Bool
    let highlight: LauncherHighlight
    let shortcutSession: LauncherShortcutSession
    let hover: (Bool) -> Void
    let perform: (StatusItemController.Entry) -> Void
    let showMenu: (StatusItemController.Entry, CGRect) -> Void
    let editShortcutInSettings: (CaptureShortcut) -> Void
    let onHide: (() -> Void)?
    let onCustomize: (() -> Void)?
    @State private var frame = CGRect.zero

    private func press() {
        if entry.children != nil { showMenu(entry, frame) } else { perform(entry) }
    }

    var body: some View {
        let title = entry.currentTitle?() ?? entry.title
        let isEnabled = entry.isEnabled?() != false
        HStack(spacing: 4) {
            Button(action: press) {
                HStack(spacing: 7) {
                    if let symbol = entry.currentSystemImage?() ?? entry.systemImage {
                        Image(systemName: symbol).font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                    }
                    Text(verbatim: title)
                        .font(.system(size: paired ? 12 : 12.5, weight: paired ? .medium : .regular))
                        .lineLimit(paired ? nil : 1)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if entry.children != nil {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    } else if entry.isChecked?() == true {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    } else if entry.shortcut == nil, let key = entry.keyEquivalent.first {
                        Text(verbatim: "⌘\(key.uppercased())")
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, 7)
                .padding(.trailing, entry.shortcut == nil ? 8 : 2)
                .padding(.vertical, paired ? 5 : 0)
                .frame(minHeight: paired ? 32 : 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .help(title)
            .modifier(LauncherCommandFocus(selected: isRinged, title: title))
            .commandKey(entry.keyEquivalent)

            if let shortcut = entry.shortcut {
                InlineShortcutCapsule(
                    shortcut: shortcut,
                    title: title,
                    session: shortcutSession,
                    compact: true,
                    openInSettings: { editShortcutInSettings(shortcut) }
                )
                .padding(.trailing, 5)
                .layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CompactRowHighlight(isEnabled: isEnabled, highlighted: isHighlighted, ringed: isRinged))
        // The command already uses the system disabled appearance. The separate
        // shortcut button can still be used even when the command cannot run.
        .contextMenu {
            itemContextMenu(shortcut: entry.shortcut, session: shortcutSession, openInSettings: editShortcutInSettings,
                            onHide: onHide, onCustomize: onCustomize)
        }
        .launcherMenuAnchor(for: entry, frame: $frame, highlight: highlight, selected: isRinged, showMenu: showMenu)
        .onHover { hover($0 && isEnabled) }
    }
}

private extension View {
    /// Only submenu commands need launcher-relative placement. Ordinary rows can scroll without writing
    /// a new frame into SwiftUI state for every step of the scroll.
    @ViewBuilder
    func launcherMenuAnchor(for entry: StatusItemController.Entry, frame: Binding<CGRect>, highlight: LauncherHighlight,
                            selected: Bool, showMenu: @escaping (StatusItemController.Entry, CGRect) -> Void) -> some View {
        if entry.children != nil {
            let ready = selected && !frame.wrappedValue.isEmpty
            onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CaptureLauncherView.space)) } action: {
                frame.wrappedValue = $0
            }
            .onChange(of: ready ? highlight.presses : nil, initial: true) { _, sequence in
                if let sequence, highlight.consumeMenuPress(sequence, for: entry) {
                    showMenu(entry, frame.wrappedValue)
                }
            }
        } else {
            self
        }
    }
}

private struct CompactRowHighlight: View {
    let isEnabled: Bool
    let highlighted: Bool
    let ringed: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let fills = LauncherFills(dark: scheme == .dark, increased: contrast == .increased)
        shape
            .fill(fills.color(filled: false, lit: isEnabled && highlighted, pressed: false))
            .overlay {
                if ringed, isEnabled {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
    }
}

/// A shortcut capsule that records keys inline on click instead of redirecting to Settings.
struct InlineShortcutCapsule: View {
    let shortcut: CaptureShortcut
    let title: String
    let session: LauncherShortcutSession
    let compact: Bool
    let openInSettings: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        let _ = session.revision
        let isRecording = session.editing == shortcut
        let assigned = session.assignment(for: shortcut)
        let keys = assigned?.displayString
        let taken = session.systemConflicts.contains(shortcut)
        let emphasized = hovering || focused || isRecording
        Button {
            session.toggle(shortcut)
        } label: {
            Group {
                if isRecording {
                    if let pending = session.pendingModifier {
                        Text(verbatim: "\(pending.singleSymbol)…")
                            .foregroundStyle(.tint)
                    } else {
                        Text("Press keys…", bundle: .module)
                            .foregroundStyle(.tint)
                    }
                } else if let keys {
                    HStack(spacing: 3) {
                        if taken {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10)).foregroundStyle(.orange)
                        }
                        Text(verbatim: keys)
                    }
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: "keyboard").font(.system(size: 11))
                        Image(systemName: "plus").font(.system(size: 8, weight: .bold))
                        if !compact { Text("Set", bundle: .module) }
                    }
                }
            }
            .foregroundStyle(emphasized ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .font(.system(size: 10.5, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, compact ? 5 : 6)
            .frame(minWidth: compact ? 30 : 34, minHeight: 19)
            .contentShape(Capsule())
        }
        .buttonStyle(ShortcutButtonStyle(recording: isRecording))
        .focused($focused)
        .onHover { hovering = $0 }
        .contextMenu {
            Button { session.begin(shortcut) } label: { Text("Record Shortcut", bundle: .module) }
            if keys != nil {
                Button { session.clear(shortcut) } label: { Text("Clear Shortcut", bundle: .module) }
            }
            Divider()
            Button(action: openInSettings) { Text("Show in Settings…", bundle: .module) }
            if taken { keyboardSettingsButton(session) }
        }
        .help(isRecording
            ? Text("Press a shortcut for \(title), Delete to clear, or Escape to cancel", bundle: .module)
            : taken
            ? Text("Used by macOS. Click to change the shortcut for \(title).", bundle: .module)
            : keys == nil
            ? Text("Click to set a shortcut for \(title)", bundle: .module)
            : Text("Click to change the shortcut for \(title)", bundle: .module))
        .accessibilityLabel(keys == nil
            ? Text("Set a shortcut for \(title)", bundle: .module)
            : Text("Change the shortcut for \(title)", bundle: .module))
        .accessibilityValue(Text(verbatim: Self.spokenValue(assigned, taken: taken, recording: isRecording)))
    }

    static func spokenValue(_ assigned: AssignedShortcut?, taken: Bool, recording: Bool) -> String {
        if recording { return String(localized: "Recording", bundle: .module) }
        guard let assigned else { return String(localized: "Not set", bundle: .module) }
        if let modifier = assigned.doubleTap { return modifier.accessibilityDescription }
        if taken { return String(localized: "Conflicts with macOS Screenshots (\(assigned.displayString))", bundle: .module) }
        return assigned.displayString
    }
}

private func keyboardSettingsButton(_ session: LauncherShortcutSession) -> some View {
    Button {
        session.stop()
        SystemScreenshotKeys.openKeyboardSettings()
    } label: { Text("Open Keyboard Settings", bundle: .module) }
}

/// Shared context menu for tiles and rows: inline shortcut recording, clearing, hiding from menu bar, or customizing.
@ViewBuilder
private func itemContextMenu(
    shortcut: CaptureShortcut?,
    session: LauncherShortcutSession,
    openInSettings: @escaping (CaptureShortcut) -> Void,
    onHide: (() -> Void)?,
    onCustomize: (() -> Void)?
) -> some View {
    if let shortcut {
        Button { session.begin(shortcut) } label: { Text("Record Shortcut", bundle: .module) }
        if session.assignment(for: shortcut) != nil {
            Button { session.clear(shortcut) } label: { Text("Clear Shortcut", bundle: .module) }
        }
        Button { openInSettings(shortcut) } label: { Text("Show in Settings…", bundle: .module) }
        if session.systemConflicts.contains(shortcut) { keyboardSettingsButton(session) }
        if onHide != nil || onCustomize != nil { Divider() }
    }
    if let onHide {
        Button(action: onHide) { Text("Hide from Menu Bar", bundle: .module) }
    }
    if let onCustomize {
        Button(action: onCustomize) { Text("Customize Menu Bar…", bundle: .module) }
    }
}

/// A capsule that reads as a button at rest and rings in the accent color while actively recording a shortcut inline.
struct ShortcutButtonStyle: ButtonStyle {
    var recording = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ShortcutCapsuleSurface(recording: recording, pressed: configuration.isPressed))
    }
}

struct ShortcutCapsuleSurface: ViewModifier {
    let recording: Bool
    var pressed = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    func body(content: Content) -> some View {
        let fills = LauncherFills(dark: scheme == .dark, increased: contrast == .increased)
        content
            .background(
                recording
                    ? Color.accentColor.opacity(scheme == .dark ? 0.22 : 0.14)
                    : fills.color(filled: true, lit: hovered, pressed: pressed),
                in: Capsule()
            )
            .overlay {
                if recording {
                    Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5)
                } else if contrast == .increased {
                    Capsule().strokeBorder(fills.contrastEdge, lineWidth: fills.contrastEdgeWidth)
                }
            }
            .onHover { hovered = $0 }
    }
}

/// The launcher's fills, from the chip steps every bar and rail uses.
struct LauncherFills {
    let dark: Bool
    let increased: Bool

    func color(filled: Bool, lit: Bool, pressed: Bool) -> Color {
        let hover = Theme.ChipFill.hover(dark: dark, contrast: increased)
        let selected = Theme.ChipFill.selected(dark: dark, contrast: increased)
        let opacity = filled
            ? (pressed ? selected + hover : lit ? selected : hover)
            : (pressed ? selected : lit ? hover : 0)
        return Color(white: dark ? 1 : 0, opacity: opacity)
    }

    var contrastEdge: Color { Color(cgColor: Theme.Material.edge(dark: dark, contrast: true)) }
    var contrastEdgeWidth: CGFloat { Theme.Material.edgeWidth(contrast: true) }
}

/// A command as a menu item looks in Cards mode: symbol, name, and a chevron when it opens a menu of its own.
struct LauncherRow: View {
    let entry: StatusItemController.Entry
    var emphasized = false
    let isHighlighted: Bool
    let isRinged: Bool
    let highlight: LauncherHighlight
    let hover: (Bool) -> Void
    let perform: (StatusItemController.Entry) -> Void
    let showMenu: (StatusItemController.Entry, CGRect) -> Void
    var onHide: (() -> Void)? = nil
    var onCustomize: (() -> Void)? = nil
    @State private var frame = CGRect.zero

    private func press() {
        if entry.children != nil { showMenu(entry, frame) } else { perform(entry) }
    }

    var body: some View {
        let title = entry.currentTitle?() ?? entry.title
        let isEnabled = entry.isEnabled?() != false
        Button(action: press) {
            HStack(spacing: 7) {
                if let symbol = entry.currentSystemImage?() ?? entry.systemImage {
                    Image(systemName: symbol).font(.system(size: 13))
                        .foregroundStyle(emphasized ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .frame(width: 18)
                }
                let name = Text(verbatim: title).font(.system(size: 12))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if let detail = entry.currentDetail?() {
                    let status = Text(verbatim: detail).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            name.fixedSize()
                            Spacer(minLength: 10)
                            status.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            name
                            status.fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    name.lineLimit(2)
                    Spacer(minLength: 4)
                }
                if entry.children != nil {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                } else if entry.isChecked?() == true {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(LauncherButtonStyle(cornerRadius: 6, filled: emphasized, highlighted: isHighlighted, ringed: isRinged))
        .disabled(!isEnabled)
        .modifier(LauncherCommandFocus(selected: isRinged, title: title))
        .contextMenu {
            if let onHide {
                Button(action: onHide) { Text("Hide from Menu Bar", bundle: .module) }
            }
            if let onCustomize {
                Button(action: onCustomize) { Text("Customize Menu Bar…", bundle: .module) }
            }
        }
        .launcherMenuAnchor(for: entry, frame: $frame, highlight: highlight, selected: isRinged, showMenu: showMenu)
        .onHover { hover($0 && isEnabled) }
        .help(title)
        .commandKey(entry.keyEquivalent)
    }
}

struct LauncherCommandFocus: ViewModifier {
    let selected: Bool
    let title: String
    @FocusState private var focused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var voiceOverFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .accessibilityFocused($voiceOverFocused)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onChange(of: selected, initial: true) { wasSelected, selected in
                guard selected else {
                    if wasSelected { focused = false }
                    return
                }
                focused = true
                if voiceOverFocused {
                    VoiceOver.announce(title)
                } else {
                    voiceOverFocused = true
                }
            }
    }
}

struct LauncherButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    var filled = false
    var highlighted: Bool?
    var ringed = false

    func makeBody(configuration: Configuration) -> some View {
        Highlight(configuration: configuration, cornerRadius: cornerRadius, filled: filled, highlighted: highlighted, ringed: ringed)
    }

    private struct Highlight: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let filled: Bool
        let highlighted: Bool?
        let ringed: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let fills = LauncherFills(dark: scheme == .dark, increased: contrast == .increased)
            let lit = isEnabled && (highlighted ?? hovered)
            configuration.label
                .background(fills.color(filled: filled, lit: lit, pressed: configuration.isPressed), in: shape)
                .overlay {
                    if ringed, isEnabled {
                        shape.strokeBorder(Color.accentColor, lineWidth: 2)
                    } else if filled, contrast == .increased {
                        shape.strokeBorder(fills.contrastEdge, lineWidth: fills.contrastEdgeWidth)
                    }
                }
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovered = $0 }
        }
    }
}

private extension View {
    /// ⌘ and the entry's key, when it has one (⌘Q for Quit).
    @ViewBuilder
    func commandKey(_ key: String) -> some View {
        if let character = key.first {
            keyboardShortcut(KeyEquivalent(character), modifiers: .command)
        } else {
            self
        }
    }
}
