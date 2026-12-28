import AppKit
import Foundation
import OMSCore
import OMSDesign
import SwiftUI

/// A notice owns only its presentation. Replacing or hiding it never commits a deletion or releases pixels.
public final class DeliveryNotice {
    public struct Action {
        let title: String
        let role: ButtonRole?
        let perform: () -> Void

        public init(_ title: String, destructive: Bool = false, perform: @escaping () -> Void) {
            self.title = title
            role = destructive ? .destructive : nil
            self.perform = perform
        }
    }

    private var panel: NoticePanel?
    private var lease: ActiveResources.Lease?
    private var dismiss: Task<Void, Never>?
    private var duration: Duration?
    private var hovered = false
    #if DEBUG
    /// The interface fixture uses the real notice without interrupting other applications.
    public var rendersBehindDesktop = false
    public var previewWindow: NSWindow? { panel }
    #endif

    public init() {}

    /// Only informational receipts expire. A recovery notice stays until its owner resolves the operation.
    public func show(
        title: String, message: String, symbol: String = "exclamationmark.triangle.fill",
        actions: [Action], close: Action? = nil, focus: Bool = false, duration: Duration? = nil,
        onHover: ((Bool) -> Void)? = nil
    ) {
        dismiss?.cancel()
        self.duration = duration
        let window = panel ?? NoticePanel()
        panel = window
        let content = NoticeBody(title: title, message: message, symbol: symbol, actions: actions, close: close, focus: focus) { [weak self] inside in
            self?.hovered = inside
            self?.scheduleDismissal()
            onHover?(inside)
        }
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        window.contentViewController = host
        window.title = title
        window.escape = close?.perform
        window.primary = actions.first(where: { $0.role != .destructive })?.perform
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = host.sizeThatFits(in: CGSize(width: min(352, visible.width - 20), height: visible.height))
        let other = NSApp.windows.compactMap { candidate in
            candidate is NoticePanel && candidate !== window && candidate.isVisible ? candidate.frame : nil
        }
        var frame = CGRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 16, width: size.width, height: size.height)
        for occupied in other.sorted(by: { $0.maxY > $1.maxY }) where occupied.intersects(frame) {
            frame.origin.y = max(visible.minY, occupied.minY - frame.height - 10)
        }
        window.setFrame(frame.integral, display: true)
        #if DEBUG
        if rendersBehindDesktop {
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.orderFrontRegardless()
            return
        }
        #endif
        if focus { window.makeKeyAndOrderFront(nil) } else { window.orderFrontRegardless() }
        lease = lease ?? ActiveResources.shared.acquire(.window)
        VoiceOver.announce([title, message].filter { !$0.isEmpty }.joined(separator: ". "), from: window)
        scheduleDismissal()
    }

    public func hide() {
        dismiss?.cancel()
        dismiss = nil
        panel?.orderOut(nil)
        panel = nil
        hovered = false
        lease?.end()
        lease = nil
    }

    private func scheduleDismissal() {
        dismiss?.cancel()
        guard let duration, !hovered else { return }
        dismiss = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }
}

private final class NoticePanel: NSPanel {
    var escape: (() -> Void)?
    var primary: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        // Only a deliberately focused panel handles Return. In a confirmation Return and
        // Escape both keep the item, even if the destructive choice was focused with Tab.
        if isKeyWindow, event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
            if [36, 76].contains(event.keyCode), let primary {
                if !event.isARepeat { primary() }
                return
            }
            if event.keyCode == 53, let escape { if !event.isARepeat { escape() }; return }
        }
        super.sendEvent(event)
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        PinnedWindow.configure(self)
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        hasShadow = true
        sharingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { escape?() }
}

private struct NoticeBody: View {
    let title: String
    let message: String
    let symbol: String
    let actions: [DeliveryNotice.Action]
    let close: DeliveryNotice.Action?
    let focus: Bool
    @FocusState private var focusedAction: Int?
    let hover: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var buttons: some View {
        ForEach(actions.indices, id: \.self) { index in
            let action = actions[index]
            let button = Button(role: action.role, action: action.perform) { Text(verbatim: action.title) }
                .fixedSize(horizontal: false, vertical: true)
                .focused($focusedAction, equals: index)
            if index == actions.firstIndex(where: { $0.role != .destructive }) {
                button.buttonStyle(.borderedProminent)
            } else {
                button.buttonStyle(.bordered)
            }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let dark = scheme == .dark
        let increased = contrast == .increased
        VStack(alignment: .trailing, spacing: 12) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(symbol == "exclamationmark.triangle.fill" ? Color.orange : .accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title).font(.headline)
                    if !message.isEmpty { Text(verbatim: message).font(.callout).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let close {
                    Button(action: close.perform) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 22).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(close.title)
                    .accessibilityLabel(Text(verbatim: close.title))
                }
            }
            if !actions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }.fixedSize(horizontal: true, vertical: true)
                    VStack(alignment: .trailing, spacing: 8) { buttons }
                }
            }
        }
        .padding(15)
        .frame(maxWidth: 352)
        .background(shape.fill(Color(cgColor: Theme.Material.cardFill(dark: dark))))
        .overlay(shape.strokeBorder(Color(cgColor: Theme.Material.edge(dark: dark, contrast: increased)),
                                    lineWidth: Theme.Material.edgeWidth(contrast: increased)))
        .onAppear { if focus { focusedAction = actions.firstIndex(where: { $0.role != .destructive }) } }
        .onHover(perform: hover)
    }
}
