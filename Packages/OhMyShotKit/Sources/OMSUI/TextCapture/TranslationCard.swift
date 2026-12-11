import AppKit
import OMSCore
import OMSDesign
import OMSOCR
import QuartzCore
import SwiftUI

/// Translate Text's result: a small card beside the pointer with the text read from the area, the languages it is
/// translated from and into, and the translation, which can be copied. Changing the text or a language translates it
/// again. It takes keys without bringing the app forward, and Escape closes it. Another window taking the keys closes
/// it, unless Keep Open is on: then it stays, wherever it is dragged, and the next Translate Text fills it in place.
public final class TranslationCard {
    /// A translation as the card shows it.
    public struct Result: Sendable, Equatable {
        public var outcome: Translator.Outcome
        /// The translation, line for line with the text it was made from (`Translator.text(of:lines:_:)`).
        public var text: String
        /// The cloud model that translated it, by name; nil when this Mac did.
        public var translatedBy: String?
        /// The cloud model that couldn't translate it, by name, so this Mac did.
        public var failedWith: String?

        public init(outcome: Translator.Outcome, text: String, translatedBy: String? = nil, failedWith: String? = nil) {
            self.outcome = outcome
            self.text = text
            self.translatedBy = translatedBy
            self.failedWith = failedWith
        }
    }

    /// Translates text from a language, nil to detect it, into one, nil to choose it as Automatic does.
    public typealias Translate = (_ text: String, _ source: Locale.Language?, _ target: Locale.Language?) async throws -> Result
    /// Asks for what translating one language into another needs downloaded, and tells `finished` whether it came in.
    public typealias Download = (_ source: Locale.Language, _ target: Locale.Language, _ finished: @escaping (Bool) -> Void) -> Void

    static let width: CGFloat = 360
    /// How far the card stands from the pointer.
    static let gap: CGFloat = 12
    /// How far it keeps inside the visible frame of its screen.
    static let edge: CGFloat = 8
    /// The room the panel leaves around the card for its shadow.
    static let shadowMargin = Theme.Shadow.radius * 2 + Theme.Shadow.drop

    /// Called as the card closes.
    public var onClose: (() -> Void)?

    let model = TranslationCardModel()
    private var panel: CardPanel?
    private var windowLease: ActiveResources.Lease?

    public init() {
        model.onClose = { [weak self] in self?.close() }
    }

    /// Whether the card is on screen.
    public var isOpen: Bool { panel != nil }

    /// Shows `text`, read from `selection`, and translates it with `translate` into `target` (an identifier, empty for
    /// Automatic): beside `pointer`, or where it is while Keep Open holds it. `languages`: what its menus offer
    /// (`Translator.targets()`). `onChangeTarget`: keeps a target chosen on it. `openInWindow`: opens the area in the
    /// Recognized Text window, translated. `download`: asks for the languages a translation needs; once they are in, the
    /// card translates again.
    public func show(
        _ text: String, near pointer: CGPoint, selection: CGRect, target: String, languages: [Locale.Language],
        translate: @escaping Translate, onChangeTarget: @escaping (String) -> Void, openInWindow: (() -> Void)?, download: Download?
    ) {
        let open = panel.map { $0.frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin) }
        model.onChangeTarget = onChangeTarget
        model.onOpenInWindow = openInWindow
        model.onDownload = download.map { download in
            { [weak self] source, target in download(source, target) { self?.downloaded($0) } }
        }
        model.fill(text, target: target, languages: languages, translate: translate)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        let fitting = panel.contentView?.fittingSize ?? .zero
        let size = CGSize(width: Self.width, height: max(1, fitting.height - Self.shadowMargin * 2))
        let kept = model.isPinned ? open : nil
        let visible = Self.visibleFrame(at: kept.map { CGPoint(x: $0.midX, y: $0.maxY) } ?? pointer)
        let card = Self.frame(size: size, open: kept, pointer: pointer, selection: selection, visibleFrame: visible ?? CGRect(origin: pointer, size: size))
        panel.setFrame(card.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin), display: true)
        let fades = open == nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if open == nil { panel.alphaValue = fades ? 0 : 1 }
        panel.makeKeyAndOrderFront(nil)
        if fades {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Theme.Motion.slide
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
    }

    /// Closes the card, Keep Open or not.
    public func close() {
        model.stop()
        model.isPinned = false
        guard let panel else { return }
        self.panel = nil
        panel.onResignKey = nil
        panel.onCancel = nil
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }
        Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            panel.orderOut(nil)
            panel.contentView = nil
            guard let self, self.panel == nil else { return }
            windowLease = nil
            model.onOpenInWindow = nil
            model.onDownload = nil
        }
        onClose?()
    }

    /// The languages asked for came in, or didn't: in, the card translates its text again, if it is still open.
    private func downloaded(_ succeeded: Bool) {
        guard succeeded, isOpen else { return }
        model.retry()
    }

    /// Where the card stands as it shows text. While Keep Open holds it `open`, where it is, its top edge kept. Else
    /// beside `pointer`, `gap` from it, on the side away from the middle of `selection`, so that the card covers none of
    /// a drag that ended at a corner, and each way on the other side where there is no room. Always `edge` inside
    /// `visibleFrame`.
    static func frame(size: CGSize, open: CGRect?, pointer: CGPoint, selection: CGRect, visibleFrame: CGRect) -> CGRect {
        if let open { return frame(keeping: open, height: size.height, visibleFrame: visibleFrame) }
        let visible = visibleFrame.insetBy(dx: edge, dy: edge)
        let right = pointer.x >= selection.midX
        let below = pointer.y <= selection.midY
        var x = right ? pointer.x + gap : pointer.x - gap - size.width
        var y = below ? pointer.y - gap - size.height : pointer.y + gap
        if right, x + size.width > visible.maxX { x = pointer.x - gap - size.width }
        if !right, x < visible.minX { x = pointer.x + gap }
        if below, y < visible.minY { y = pointer.y + gap }
        if !below, y + size.height > visible.maxY { y = pointer.y - gap - size.height }
        x = min(max(x, visible.minX), max(visible.minX, visible.maxX - size.width))
        y = min(max(y, visible.minY), max(visible.minY, visible.maxY - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height).integral
    }

    /// Where the open card `card` stands at `height`: its top edge where it is, raised only as far as keeps its bottom
    /// `edge` inside `visibleFrame` (and its top inside it, for a card taller than the screen).
    static func frame(keeping card: CGRect, height: CGFloat, visibleFrame: CGRect) -> CGRect {
        let visible = visibleFrame.insetBy(dx: edge, dy: edge)
        let y = max(card.maxY - height, min(visible.minY, visible.maxY - height))
        return CGRect(x: card.minX, y: y, width: card.width, height: height).integral
    }

    /// Whether the card closes as another window takes the keys: only Keep Open holds it.
    static func closesOnResignKey(pinned: Bool) -> Bool {
        !pinned
    }

    private static func visibleFrame(at point: CGPoint) -> CGRect? {
        (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
    }

    /// Follows the card's height as what it shows changes, its top edge kept. Only this sets the panel's frame: the
    /// hosting view gives its size, never the window's (`sizingOptions`).
    private func fit(height: CGFloat) {
        guard let panel else { return }
        let card = panel.frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
        let cardHeight = max(1, ceil(height) - Self.shadowMargin * 2)
        guard abs(cardHeight - card.height) > 0.5 else { return }
        let visible = Self.visibleFrame(at: CGPoint(x: card.midX, y: card.maxY)) ?? card
        let frame = Self.frame(keeping: card, height: cardHeight, visibleFrame: visible)
        panel.setFrame(frame.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin), display: true)
    }

    private func makePanel() -> CardPanel {
        let panel = CardPanel()
        let hosting = NSHostingView(rootView: TranslationCardContainer(model: model) { [weak self] in self?.fit(height: $0) })
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        panel.onResignKey = { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, Self.closesOnResignKey(pinned: model.isPinned) else { return }
            close()
        }
        panel.onCancel = { [weak self] in self?.close() }
        return panel
    }
}

/// A borderless panel over other apps' windows, on every Space, that takes keys without bringing the app forward. It
/// moves with a drag on the card's header (`WindowDragGesture`), never on its text, which a drag selects.
private final class CardPanel: NSPanel {
    var onResignKey: (() -> Void)?
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: TranslationCard.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// The card with room around it for its shadow, telling the panel its height.
private struct TranslationCardContainer: View {
    let model: TranslationCardModel
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        TranslationCardView(model: model)
            .shadow(color: .black.opacity(Double(Theme.Shadow.opacity)), radius: Theme.Shadow.radius, y: Theme.Shadow.drop)
            .padding(TranslationCard.shadowMargin)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
    }
}
