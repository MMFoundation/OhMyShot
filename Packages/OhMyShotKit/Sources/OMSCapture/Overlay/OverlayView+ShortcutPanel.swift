import AppKit
import OMSCore
import OMSDesign

/// A corner of the display the shortcut panel stands in, in the order they are tried.
enum ShortcutCorner: CaseIterable {
    case bottomLeft
    case bottomRight
    case topLeft
    case topRight
}

/// A frame set up on the overlay for what comes next (`AreaSetupView`): the overlay's shortcut panel lists its keys while
/// it has the display, and keeps off the frame and its bar where a corner allows.
@MainActor
protocol ShortcutListing: AnyObject {
    /// The keys the frame answers now, a few words each.
    var shortcutRows: [ShortcutPanel.Row] { get }
    /// What the panel keeps off where a corner allows, in the overlay's points.
    var shortcutObstacles: [CGRect] { get }
    /// Tells the overlay the frame's keys, or where it stands, changed.
    func shortcutsChanged()
}

/// The caps of the keys the shortcut panel lists: a letter as its key shows it, a symbol where the Mac's menus have one
/// (⇧ ⌘ ⌥ ↩ ⌫, the arrows), and Tab, Esc, and Space by name, as the hint at the foot of the screen names them.
enum KeyCap {
    static let shift = "⇧"
    static let command = "⌘"
    static let option = "⌥"
    static let control = "⌃"
    static let returnKey = "↩"
    static let delete = "⌫"
    static let arrows = "←↑↓→"
    static let shiftReturn = "⇧↩"
    static let optionReturn = "⌥↩"
    static var tab: String { String(localized: "Tab", bundle: .module) }
    static var escape: String { String(localized: "Esc", bundle: .module) }
    static var space: String { String(localized: "Space", bundle: .module) }
    /// The scroll wheel, which goes into the parts of a window.
    static var wheel: String { String(localized: "Scroll", bundle: .module) }
}

extension ShortcutPanel.Row {
    /// ?, which shows the same keys in full sentences.
    static var explainKeys: Self { Self(key: "?", label: String(localized: "Explain the keys", bundle: .module)) }
    /// Escape, last in every list.
    static var cancel: Self { Self(key: KeyCap.escape, label: String(localized: "Cancel", bundle: .module)) }
}

extension OverlayView {
    /// How far in from the display's edges the panel stands.
    static let shortcutInset: CGFloat = 20
    /// How near the pointer comes before the panel steps out of its way.
    static let shortcutReach: CGFloat = 40

    /// Whether this overlay lists its keys in the panel: always, as Settings say, or because ? brought it up.
    var listsShortcuts: Bool {
        switch shortcutHints {
        case .always: true
        case .whenAsked: shortcutsRequested
        case .off: false
        }
    }

    /// Whether the panel shows now: it lists keys, on this display, in a corner clear of the pointer.
    var showsShortcuts: Bool { shortcutPanel.isShown && shortcutCorner != nil }

    /// What the panel lists, a row a key, for tests.
    var debugShortcuts: [ShortcutPanel.Row] { shortcutPanel.rows }

    /// Where the panel stands while it shows, for tests.
    var debugShortcutFrame: CGRect? { showsShortcuts ? shortcutPanel.layer.frame : nil }

    /// The frame set up on this display, which lists its own keys.
    var shortcutListing: ShortcutListing? {
        subviews.lazy.compactMap { $0 as? ShortcutListing }.first { $0 !== departingSubview }
    }

    /// Lists the keys that work now and places the panel: those of a frame set up on this display while one is, else the
    /// overlay's own (`shortcutRows`); none in in-place annotation, whose toolbar names its own, nor while ? shows the
    /// keys in full sentences, which take the panel's place. Measure's reading leaves the keys to the panel meanwhile.
    func refreshShortcuts(animated: Bool = true) {
        measure?.keysListed = listsShortcuts
        let rows: [ShortcutPanel.Row] = if !listsShortcuts || showsKeys {
            []
        } else if let listing = shortcutListing {
            listing.shortcutRows
        } else {
            isAnnotating ? [] : shortcutRows
        }
        withoutAnimation { shortcutPanel.show(rows) }
        placeShortcuts(animated: animated)
    }

    /// Puts the panel in its corner (`shortcutCorner(for:in:current:pointer:controls:content:)`) on the display the
    /// pointer is over, or on the one a frame is set up on. A move to another corner fades it in there, and with no corner
    /// clear of the pointer it fades out until one is; it comes and goes at once otherwise, as the keys change. Called
    /// as the pointer moves: it touches the layer only when the corner or the keys change.
    func placeShortcuts(animated: Bool = true) {
        guard !isResetting else { return }
        let listing = shortcutListing
        guard !shortcutPanel.rows.isEmpty, listing != nil || currentPointer != nil else {
            shortcutCorner = nil
            if !shortcutPanel.layer.isHidden { withoutAnimation { shortcutPanel.layer.isHidden = true } }
            return
        }
        let size = shortcutPanel.layer.bounds.size
        let corner = Self.shortcutCorner(
            for: size, in: bounds, current: shortcutCorner, pointer: listing != nil ? setupPointer : currentPointer,
            controls: visibleOverlayControls, content: listing?.shortcutObstacles ?? shortcutContent
        )
        let appearing = shortcutPanel.layer.isHidden
        let moved = corner != shortcutCorner
        shortcutCorner = corner
        guard let corner else {
            if moved, !appearing { shortcutPanel.fadeOut(animated: animated) }
            return
        }
        let frame = Self.shortcutFrame(corner, size: size, in: bounds)
        if appearing || shortcutPanel.layer.frame != frame {
            withoutAnimation {
                shortcutPanel.layer.frame = frame
                shortcutPanel.layer.isHidden = false
            }
        }
        if appearing {
            shortcutPanel.fadeIn(animated: false)
        } else if moved {
            shortcutPanel.fadeIn(animated: animated)
        }
    }

    /// The corner the panel goes in (y up, as this view lays out): the one it stands in while that stays clear, so it
    /// never hops back and forth, else the first clear one of bottom left, bottom right, top left, and top right. Clear is
    /// `shortcutReach` from the pointer and off the bars (`controls`), and where a corner allows, off what is being chosen
    /// (`content`) too. Nil when no corner is clear of the pointer and the bars.
    static func shortcutCorner(
        for size: CGSize, in bounds: CGRect, current: ShortcutCorner?, pointer: CGPoint?, controls: [CGRect], content: [CGRect]
    ) -> ShortcutCorner? {
        func frame(_ corner: ShortcutCorner) -> CGRect { shortcutFrame(corner, size: size, in: bounds) }
        let usable = ShortcutCorner.allCases.filter { corner in
            let reached = pointer.map { frame(corner).insetBy(dx: -shortcutReach, dy: -shortcutReach).contains($0) } ?? false
            return !reached && !controls.contains { $0.intersects(frame(corner)) }
        }
        let open = usable.filter { corner in !content.contains { $0.intersects(frame(corner)) } }
        if let current, open.contains(current) { return current }
        if let first = open.first { return first }
        if let current, usable.contains(current) { return current }
        return usable.first
    }

    /// The panel's frame in `corner`, `shortcutInset` in from the display's edges and on whole points.
    static func shortcutFrame(_ corner: ShortcutCorner, size: CGSize, in bounds: CGRect) -> CGRect {
        let room = bounds.insetBy(dx: shortcutInset, dy: shortcutInset)
        let x = switch corner {
        case .bottomLeft, .topLeft: room.minX
        case .bottomRight, .topRight: room.maxX - size.width
        }
        let y = switch corner {
        case .bottomLeft, .bottomRight: room.minY
        case .topLeft, .topRight: room.maxY - size.height
        }
        return CGRect(x: max(x, bounds.minX).rounded(), y: max(y, bounds.minY).rounded(), width: size.width, height: size.height)
    }
}
