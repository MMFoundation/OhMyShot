import AppKit
import KeyboardShortcuts
import OMSCore
import OMSDesign
import SwiftUI

/// The status menu's own entries, laid out for the launcher and customizable native menu.
struct CaptureLauncherModel {
    typealias Entry = StatusItemController.Entry
    let captureEntries: [Entry]
    let toolEntries: [Entry]
    let imageEntries: [Entry]
    let historyEntries: [Entry]
    /// Pin from Clipboard and Hide Pins, rows in Tools; the status menu keeps them in Images & Pins' menus.
    var pinEntries: [Entry] = []
    let priorityEntries: [Entry]
    let appEntries: [Entry]
    let debugEntries: [Entry]
    let openSettings: () -> Void
    /// Opens Settings › Shortcuts on a shortcut's row, or on the pane for none.
    let editShortcut: (CaptureShortcut?) -> Void
    let quit: () -> Void
    /// Which items show, and in what order (Settings › General › Menu bar › Customize…).
    var tileLayout = LauncherTileLayout()
    /// Which sections show, and in what order (Capture, Tools, More, Images & Pins, App).
    var sectionLayout = ItemLayout()
    /// Visual presentation of the popover launcher (`.cards` or `.compactList`).
    var style: MenuBarStyle = .cards
    /// Switches between Cards and Compact List directly from the launcher header.
    var toggleStyle: (() -> Void)? = nil
    /// Opens the Menu Bar customization sheet directly from the launcher header or context menu.
    var openCustomize: (() -> Void)? = nil
    /// Hides a single customizable item by its stable ID directly from a right-click context menu.
    var hideItem: ((String) -> Void)? = nil

    /// The ways to take a capture, first, in reading order; every other command with a shortcut follows them
    /// under Tools, in the status menu's order.
    static let captureShortcuts: [CaptureShortcut] = [
        .captureArea, .captureWindow, .captureFullscreen, .scrollingCapture,
        .recordScreen, .allInOne, .selfTimer, .pinArea,
    ]

    /// Settings reorders the full set of commands, including temporarily hidden and promoted shortcuts.
    private var commands: [Entry] { captureEntries + toolEntries + pinEntries + historyEntries }

    /// One reading of live state per layout. Re-checking each entry for the priority area and then its
    /// original section could show a command twice, or omit it entirely, as a session started or stopped.
    private struct VisibleCommands {
        let active: [Entry]
        let captures: [Entry]
        let tools: [Entry]
        let more: [Entry]
    }

    private var visibleCommands: VisibleCommands {
        var active = visible(priorityEntries)
        var captures = [Entry?](repeating: nil, count: Self.captureShortcuts.count)
        var tools: [Entry] = []
        var more: [Entry] = []
        for var entry in commands where entry.kind == .item && entry.isHidden?() != true {
            let promoted = Self.isStatus(entry)
            if entry.shortcut != nil, entry.isActiveStatus != nil { entry.presentedActiveStatus = promoted }
            entry.presentedRequestID = entry.activeRequestID?()
            if promoted {
                active.append(entry)
            } else if let shortcut = entry.shortcut {
                if let index = Self.captureShortcuts.firstIndex(of: shortcut) {
                    if captures[index] == nil { captures[index] = entry }
                } else {
                    tools.append(entry)
                }
            } else {
                more.append(entry)
            }
        }
        return VisibleCommands(active: active, captures: captures.compactMap { $0 }, tools: tools, more: more)
    }

    var captureTiles: [Entry] { arranged(visibleCommands.captures) }

    var toolTiles: [Entry] { arranged(visibleCommands.tools) }

    var allCaptureTiles: [Entry] {
        let candidates = commands
        return Self.captureShortcuts.compactMap { shortcut in candidates.first { $0.shortcut == shortcut } }
    }

    var allToolTiles: [Entry] {
        commands.filter { $0.shortcut.map { !Self.captureShortcuts.contains($0) } ?? false }
    }

    /// Commands that exist only while something runs (a waiting update, cancelling a scrolling capture,
    /// self-timer, drawing on screen, live translation, or a Studio export): they lead the launcher, so they are one click away.
    var activeEntries: [Entry] { visibleCommands.active }

    /// All commands without a shortcut in More, in their default order, including hidden ones.
    var allMoreRows: [Entry] {
        // Keep named actions such as Live Production in Settings even while promoted to the top.
        commands.filter { $0.kind == .item && $0.shortcut == nil && ($0.id != nil || !Self.isStatus($0)) }
    }

    /// Visible commands without a shortcut in More, in the user's chosen order.
    var moreRows: [Entry] { arranged(visibleCommands.more) }

    /// All Images & Pins rows in their default order, including hidden ones.
    var allImageRows: [Entry] {
        imageEntries.filter { $0.kind == .item }
    }

    /// Visible Images & Pins rows in the user's chosen order.
    var imageRows: [Entry] {
        arranged(visible(imageEntries))
    }

    /// All customizable App & Help rows in their default order (excluding Debug and Quit, which stay reachable).
    var allCustomizableAppRows: [Entry] {
        appEntries.filter { $0.kind == .item } + [
            // Every shortcut, those without a tile too (Capture Previous Area, Copy Latest Capture, and the rest).
            .init(id: "keyboardShortcuts", title: String(localized: "Keyboard Shortcuts…", bundle: .module), systemImage: "command") { editShortcut(nil) },
        ]
    }

    /// Visible customizable App & Help rows in the user's chosen order.
    var customizableAppRows: [Entry] {
        arranged(visible(allCustomizableAppRows))
    }

    /// Always-available footer commands (Debug in debug builds, and Quit) so the user can never lock themselves out.
    var footerRows: [Entry] {
        (debugEntries.isEmpty ? [] : [
            .init(title: String(localized: "Debug", bundle: .module), systemImage: "ladybug") { debugEntries },
        ]) + [
            .init(title: String(localized: "Quit \(AppIdentity.displayName)", bundle: .module), systemImage: "power",
                  keyEquivalent: "q", perform: quit),
        ]
    }

    /// App section rows as rendered (customizable app items plus always-available footer when App is visible).
    var appRows: [Entry] {
        customizableAppRows + footerRows
    }

    /// Visible categories in the user's chosen order.
    var orderedSections: [MenuBarSection] {
        sectionLayout.isDefault ? MenuBarSection.allCases : sectionLayout.arranged(MenuBarSection.allCases, id: \.rawValue)
    }

    private func arranged(_ entries: [Entry]) -> [Entry] {
        guard !tileLayout.order.isEmpty else {
            return tileLayout.hidden.isEmpty ? entries : entries.filter { tileLayout.shows($0.customizationID) }
        }
        return tileLayout.arranged(entries) { $0.customizationID }
    }

    // MARK: The arrow keys' path

    /// A place in the launcher as it is laid out: a row from the top, and a place in that row from the leading edge.
    struct Cell: Hashable {
        var row: Int
        var column: Int
    }

    enum Direction {
        case up, down, left, right
    }

    /// One row of the layout: its commands, and how many a full row holds (a last row can hold fewer).
    struct Row {
        let entries: [Entry]
        let columns: Int
    }

    /// One rendered section with its starting row index in `rows`.
    struct SectionSlice {
        let section: MenuBarSection?
        let entries: [Entry]
        let isTileGrid: Bool
        let columns: Int
        let firstRow: Int

        var endRow: Int { firstRow + (entries.count + columns - 1) / columns }

        /// Both keyboard navigation and Cards render these exact groups, including the final partial row.
        var rows: [Row] {
            entries.chunked(columns).map { Row(entries: Array($0), columns: columns) }
        }
    }

    static let tileColumns = 4
    static let rowColumns = 2

    /// Rendering and keyboard focus must agree even when active commands change while the launcher is open.
    struct Layout {
        let active: [Entry]
        let slices: [SectionSlice]

        var rows: [Row] {
            var rows: [Row] = []
            rows.reserveCapacity(slices.last?.endRow ?? active.count)
            for entry in active { rows.append(Row(entries: [entry], columns: 1)) }
            for slice in slices { rows.append(contentsOf: slice.rows) }
            return rows
        }
    }

    var layout: Layout { makeLayout(includingFooter: true) }

    /// The native menu supplies its own Settings, Debug and Quit commands after the customizable sections.
    func makeLayout(includingFooter: Bool) -> Layout {
        let compact = style == .compactList
        let commands = visibleCommands
        let sections = orderedSections
        var slices: [SectionSlice] = []
        var nextRow = commands.active.count
        for section in sections {
            let items: [Entry] = switch section {
            case .capture: arranged(commands.captures)
            case .tools: arranged(commands.tools)
            case .more: arranged(commands.more)
            case .imagesAndPins: imageRows
            case .app: includingFooter ? appRows : customizableAppRows
            }
            guard !items.isEmpty else { continue }
            let isTiles = !compact && section == .capture
            let cols = compact ? 1 : (isTiles ? Self.tileColumns : Self.rowColumns)
            let slice = SectionSlice(section: section, entries: items, isTileGrid: isTiles, columns: cols, firstRow: nextRow)
            slices.append(slice)
            nextRow = slice.endRow
        }
        // If the user hid the App section completely, keep Debug/Quit reachable at the bottom.
        if includingFooter && !sections.contains(.app) {
            let cols = compact ? 1 : Self.rowColumns
            slices.append(SectionSlice(section: nil, entries: footerRows, isTileGrid: false, columns: cols, firstRow: nextRow))
        }
        return Layout(active: commands.active, slices: slices)
    }

    var rows: [Row] { layout.rows }

    /// Where an arrow key takes the highlight from `cell`, in rows of `counts` commands laid out `columns` wide,
    /// passing over what is dimmed. From nothing, Down and Right start at the first command and Up and Left in the
    /// last row. At an edge it stays where it is; between rows of different widths it keeps its side.
    static func move(from cell: Cell?, _ direction: Direction, rows: [(count: Int, columns: Int)],
                     isEnabled: (Cell) -> Bool = { _ in true }) -> Cell? {
        func first(in row: Int, nearest column: Int = 0) -> Cell? {
            (0 ..< rows[row].count)
                .sorted { (abs($0 - column), $0) < (abs($1 - column), $1) }
                .map { Cell(row: row, column: $0) }
                .first(where: isEnabled)
        }
        guard let cell, rows.indices.contains(cell.row), cell.column < rows[cell.row].count else {
            let order = direction == .down || direction == .right ? Array(rows.indices) : Array(rows.indices.reversed())
            for row in order {
                if let found = first(in: row) { return found }
            }
            return nil
        }
        switch direction {
        case .left, .right:
            let step = direction == .left ? -1 : 1
            var column = cell.column + step
            while (0 ..< rows[cell.row].count).contains(column) {
                let next = Cell(row: cell.row, column: column)
                if isEnabled(next) { return next }
                column += step
            }
            return cell
        case .up, .down:
            let step = direction == .up ? -1 : 1
            var row = cell.row + step
            while rows.indices.contains(row) {
                // The same side of the launcher: a tile's column over the row's two, and back.
                let column = min(cell.column * rows[row].columns / max(rows[cell.row].columns, 1), rows[row].count - 1)
                if let next = first(in: row, nearest: column) { return next }
                row += step
            }
            return cell
        }
    }

    private static func isStatus(_ entry: Entry) -> Bool {
        if let isActiveStatus = entry.isActiveStatus {
            return isActiveStatus()
        }
        return entry.shortcut == nil && entry.children == nil && entry.isHidden != nil
    }

    private func visible(_ entries: [Entry]) -> [Entry] {
        entries.filter { $0.kind == .item && $0.isHidden?() != true }
    }
}

/// The one command the launcher lights: the one under the pointer, or the one the arrow keys reached, never both, as
/// a menu has it.
@Observable
final class LauncherHighlight {
    typealias Cell = CaptureLauncherModel.Cell
    typealias Row = CaptureLauncherModel.Row

    /// The same shortcut can switch from starting a timer to cancelling it while the launcher is open.
    private struct Command: Equatable {
        let id: String
        let title: String
        let active: Bool
        let requestID: UUID?
        let submenu: Bool

        init(_ entry: StatusItemController.Entry) {
            id = entry.customizationID
            title = entry.currentTitle?() ?? entry.title
            active = entry.isActiveStatus?() == true
            requestID = entry.presentedRequestID
            submenu = entry.children != nil
        }
    }

    var cell: Cell?
    var fromKeys = false
    private var selected: Command?
    @ObservationIgnored private var pressed: Command?
    private(set) var presses = 0
    /// Where the pointer was when the arrow keys last moved the highlight.
    var keysPointer: CGPoint?

    func clear() {
        cell = nil
        selected = nil
        pressed = nil
        fromKeys = false
        keysPointer = nil
    }

    /// A live refresh may insert a priority row or remove a tool under a stationary pointer.
    func currentCell(in rows: @autoclosure () -> [Row]) -> Cell? {
        guard fromKeys, let selected else { return cell }
        for (row, group) in rows().enumerated() {
            if let column = group.entries.firstIndex(where: { $0.customizationID == selected.id && Command($0) == selected }) {
                return group.entries[column].isEnabled?() == false ? nil : Cell(row: row, column: column)
            }
        }
        return nil
    }

    func move(_ direction: CaptureLauncherModel.Direction, in rows: [Row], pointer: CGPoint) {
        pressed = nil
        cell = CaptureLauncherModel.move(from: currentCell(in: rows), direction,
                                        rows: rows.map { ($0.entries.count, $0.columns) }) { cell in
            rows[cell.row].entries[cell.column].isEnabled?() != false
        }
        selected = cell.map { Command(rows[$0.row].entries[$0.column]) }
        fromKeys = selected != nil
        keysPointer = pointer
    }

    func press(in rows: @autoclosure () -> [Row],
               perform: (StatusItemController.Entry) -> Void = { _ in }) -> Bool {
        guard fromKeys else { return false }
        let rows = rows()
        guard let current = currentCell(in: rows), let selected else {
            // Consume the key instead of letting the newly focused button act on a stale selection.
            clear()
            return true
        }
        cell = current
        pressed = selected
        presses += 1
        // A newly promoted row may be replacing the selected cell right now. Dispatch actions
        // directly from keyDown so Stop cannot be lost or delivered to a later stream session.
        if !selected.submenu { perform(rows[current.row].entries[current.column]) }
        return true
    }

    func didPress(_ entry: StatusItemController.Entry) -> Bool {
        pressed == Command(entry) && entry.isHidden?() != true && entry.isEnabled?() != false
    }

    /// Only a submenu waits for the row's anchor. Retire its request before opening a nested run loop.
    func consumeMenuPress(_ sequence: Int, for entry: StatusItemController.Entry) -> Bool {
        guard entry.children != nil, sequence == presses, fromKeys, pressed == selected, didPress(entry) else { return false }
        self.pressed = nil
        return true
    }

    func cancelMenuPress(_ sequence: Int) {
        if sequence == presses, pressed?.submenu == true { pressed = nil }
    }

    func hover(_ cell: Cell, inside: Bool, pointer: CGPoint) {
        if inside {
            guard !fromKeys || pointer != keysPointer else { return }
            pressed = nil
            self.cell = cell
            fromKeys = false
        } else if self.cell == cell, !fromKeys {
            self.cell = nil
        }
    }
}

struct CaptureLauncherView: View {
    typealias Entry = StatusItemController.Entry
    typealias Cell = CaptureLauncherModel.Cell
    /// The launcher's coordinate space, origin at its top left: where a row's menu is placed from.
    nonisolated static let space = "CaptureLauncher"
    static let cardsWidth: CGFloat = 420
    static let compactListWidth: CGFloat = 280

    let model: CaptureLauncherModel
    var highlight = LauncherHighlight()
    var shortcutSession = LauncherShortcutSession()
    let perform: (Entry) -> Void
    /// Opens a row's submenu under the row, whose frame is given in `space`.
    let showMenu: (Entry, CGRect) -> Void
    /// How tall the launcher may be on its display: taller, as on a short display or when a row appears while it is
    /// open, it scrolls.
    var maxHeight: CGFloat = .infinity

    private var launcherWidth: CGFloat {
        model.style == .compactList ? Self.compactListWidth : Self.cardsWidth
    }

    var body: some View {
        // Observe shortcut changes immediately as keys are assigned inline.
        let _ = shortcutSession.revision
        // Only alive while the popover is open. Re-read countdowns, cancellations, and menu availability.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let layout = model.layout
            // Moving the pointer changes only the highlight. Keep those reads inside the reader
            // so hovering does not rebuild sections or re-query the availability of every command.
            ScrollViewReader { proxy in
                let selected = highlight.currentCell(in: layout.rows)
                ScrollView(.vertical) { commands(in: layout, selected: selected) }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: launcherWidth)
                    .frame(maxHeight: maxHeight)
                    .onChange(of: highlight.fromKeys ? selected : nil) { _, cell in
                        if let cell { proxy.scrollTo(cell) }
                    }
                    // If the selected menu disappears before receiving its anchor, the same menu
                    // returning later must not reopen from a previous key. Keep stale Return consumed.
                    .onChange(of: selected == nil ? highlight.presses : nil, initial: true) { _, sequence in
                        if let sequence { highlight.cancelMenuPress(sequence) }
                    }
            }
            .coordinateSpace(.named(Self.space))
        }
        .onAppear { shortcutSession.refreshSystemConflicts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            shortcutSession.refreshSystemConflicts()
        }
    }

    private func commands(in layout: CaptureLauncherModel.Layout, selected: Cell?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let banner = inlineShortcutBanner {
                Text(verbatim: banner)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.bottom, 6)
            }
            if !layout.active.isEmpty {
                VStack(spacing: model.style == .compactList ? 2 : 4) {
                    ForEach(Array(layout.active.enumerated()), id: \.offset) { index, entry in
                        row(entry, at: Cell(row: index, column: 0), selected: selected, emphasized: true)
                    }
                }
                Divider().padding(.horizontal, 8).padding(.vertical, model.style == .compactList ? 6 : 8)
            }
            ForEach(Array(layout.slices.enumerated()), id: \.offset) { index, slice in
                sectionView(slice, isFirst: index == 0, selected: selected)
            }
        }
        .padding(model.style == .compactList ? 6 : 8)
        .frame(width: launcherWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var inlineShortcutBanner: String? {
        if let editing = shortcutSession.editing {
            return String(localized: "Press a shortcut for \(editing.title) · ⌫ Clear · Esc Cancel", bundle: .module)
        }
        return shortcutSession.notice
    }

    /// The pointer lights the command it is over and lets go of it on leaving, unless the arrow keys have moved on.
    private func hover(_ cell: Cell, _ inside: Bool) {
        highlight.hover(cell, inside: inside, pointer: NSEvent.mouseLocation)
    }

    private func performAndStopRecording(_ entry: Entry) {
        shortcutSession.stop()
        perform(entry)
    }

    @ViewBuilder
    private func sectionView(_ slice: CaptureLauncherModel.SectionSlice, isFirst: Bool, selected: Cell?) -> some View {
        if model.style == .compactList {
            if !isFirst {
                Divider().padding(.horizontal, 8).padding(.vertical, 5)
            }
            if let title = sectionHeader(for: slice.section, isFirst: isFirst) {
                title.font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, isFirst ? 0 : 1).padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 1) {
                ForEach(Array(slice.entries.enumerated()), id: \.offset) { rowIndex, entry in
                    compactRow(entry, at: Cell(row: slice.firstRow + rowIndex, column: 0), selected: selected)
                }
            }
        } else if slice.isTileGrid {
            if let title = sectionHeader(for: slice.section, isFirst: isFirst) {
                sectionTitle(title)
            } else if !isFirst {
                Divider().padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 6)
            }
            tiles(slice, selected: selected)
        } else {
            let tools = slice.section == .tools
            let title = sectionHeader(for: slice.section, isFirst: isFirst)
            if tools, let title {
                HStack(spacing: 10) {
                    title.font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Rectangle().fill(.separator).frame(height: 1)
                }
                .padding(.horizontal, 7).padding(.top, isFirst ? 0 : 13).padding(.bottom, 6)
            } else {
                if !isFirst {
                    Divider().padding(.horizontal, 8).padding(.top, 8).padding(.bottom, title == nil ? 4 : 6)
                }
                if let title {
                    title.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            VStack(spacing: tools ? 1 : 0) {
                ForEach(Array(slice.rows.enumerated()), id: \.offset) { rowIndex, pair in
                    HStack(alignment: .top, spacing: tools ? 6 : 4) {
                        ForEach(Array(pair.entries.enumerated()), id: \.element.customizationID) { column, entry in
                            let cell = Cell(row: slice.firstRow + rowIndex, column: column)
                            if tools {
                                compactRow(entry, at: cell, selected: selected, paired: true)
                            } else {
                                row(entry, at: cell, selected: selected).frame(maxWidth: .infinity)
                            }
                        }
                        if pair.entries.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                    }
                }
            }
        }
    }

    private func sectionHeader(for section: MenuBarSection?, isFirst: Bool) -> Text? {
        switch section {
        case .capture: isFirst ? nil : Text("Capture", bundle: .module)
        case .tools: Text("Tools", bundle: .module)
        case .more: Text("More", bundle: .module)
        case .imagesAndPins: Text("Images & Pins", bundle: .module)
        case .app, nil: nil
        }
    }

    private func row(_ entry: Entry, at cell: Cell, selected: Cell?, emphasized: Bool = false) -> some View {
        LauncherRow(
            entry: entry, emphasized: emphasized, isHighlighted: selected == cell,
            isRinged: selected == cell && highlight.fromKeys, highlight: highlight,
            hover: { hover(cell, $0) }, perform: performAndStopRecording, showMenu: showMenu,
            onHide: emphasized ? nil : hideAction(for: entry), onCustomize: customizeAction
        )
        .id(cell)
    }

    private func compactRow(_ entry: Entry, at cell: Cell, selected: Cell?, paired: Bool = false) -> some View {
        CompactLauncherRow(
            paired: paired,
            entry: entry,
            isHighlighted: selected == cell,
            isRinged: selected == cell && highlight.fromKeys,
            highlight: highlight,
            shortcutSession: shortcutSession,
            hover: { hover(cell, $0) },
            perform: performAndStopRecording,
            showMenu: showMenu,
            editShortcutInSettings: { openShortcutInSettings($0) },
            onHide: hideAction(for: entry),
            onCustomize: customizeAction
        )
        .id(cell)
    }

    private func openShortcutInSettings(_ shortcut: CaptureShortcut) {
        shortcutSession.stop()
        perform(.init(title: String(localized: "Keyboard Shortcuts…", bundle: .module)) {
            model.editShortcut(shortcut)
        })
    }

    private func hideAction(for entry: Entry) -> (() -> Void)? {
        // Promoted rows never request a hide action. Recheck promotion at invocation, since a menu
        // may stay open across a state change, without polling each visible action on every hover.
        guard let hideItem = model.hideItem, let id = entry.id else { return nil }
        return {
            guard entry.isCustomizableInMenuBar else { return }
            shortcutSession.stop()
            hideItem(id)
        }
    }

    private var customizeAction: (() -> Void)? {
        guard let openCustomize = model.openCustomize else { return nil }
        return {
            shortcutSession.stop()
            perform(.init(title: String(localized: "Customize Menu Bar…", bundle: .module), perform: openCustomize))
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Image(nsImage: AppActivation.appIcon).resizable().interpolation(.high).frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(verbatim: AppIdentity.displayName).font(.system(size: 13, weight: .semibold))
                .padding(.leading, 4)
            Spacer(minLength: 0)
            if let toggleStyle = model.toggleStyle {
                let isCompact = model.style == .compactList
                let label = isCompact
                    ? String(localized: "Switch to Card View", bundle: .module)
                    : String(localized: "Switch to Compact List", bundle: .module)
                Button {
                    shortcutSession.stop()
                    toggleStyle()
                } label: {
                    Image(systemName: isCompact ? "square.grid.2x2" : "list.bullet")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(LauncherButtonStyle(cornerRadius: 6))
                .help(label)
                .accessibilityLabel(Text(verbatim: label))
            }
            if let customizeAction {
                Button(action: customizeAction) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(LauncherButtonStyle(cornerRadius: 6))
                .help(Text("Customize Menu Bar…", bundle: .module))
                .accessibilityLabel(Text("Customize Menu Bar…", bundle: .module))
            }
            Button {
                shortcutSession.stop()
                perform(.init(title: String(localized: "Settings…", bundle: .module), perform: model.openSettings))
            } label: {
                Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(LauncherButtonStyle(cornerRadius: 6))
            .help(Text("Settings…", bundle: .module))
            .accessibilityLabel(Text("Settings…", bundle: .module))
            .keyboardShortcut(",", modifiers: .command)
        }
        .padding(.leading, 6)
        .padding(.bottom, model.style == .compactList ? 6 : 8)
    }

    private func tiles(_ slice: CaptureLauncherModel.SectionSlice, selected: Cell?) -> some View {
        let columns = slice.columns
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(slice.rows.enumerated()), id: \.offset) { rowIndex, row in
                GridRow {
                    ForEach(Array(row.entries.enumerated()), id: \.element.customizationID) { column, entry in
                        let cell = Cell(row: slice.firstRow + rowIndex, column: column)
                        LauncherTile(
                            entry: entry,
                            isHighlighted: selected == cell,
                            isRinged: selected == cell && highlight.fromKeys,
                            shortcutSession: shortcutSession,
                            hover: { hover(cell, $0) },
                            perform: performAndStopRecording,
                            editShortcutInSettings: { openShortcutInSettings($0) },
                            onHide: hideAction(for: entry),
                            onCustomize: customizeAction
                        )
                        .id(cell)
                    }
                    // A short row keeps four columns, so its tiles are as wide as the rest.
                    ForEach(row.entries.count ..< columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
    }

    private func sectionTitle(_ title: Text) -> some View {
        title.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension Array {
    func chunked(_ size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0 ..< Swift.min($0 + size, count)] }
    }
}
