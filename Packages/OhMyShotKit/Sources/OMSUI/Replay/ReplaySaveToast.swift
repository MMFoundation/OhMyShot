import AppKit
import OMSCore
import OMSDesign
import SwiftUI

/// Non-activating corner notification card shown when an Instant Replay clip is saved (or when Instant Replay
/// toggles on/off). Styled strictly to OhMyShot's native floating card design language (`Theme.Material.cardFill`,
/// `Theme.Radius.card`, `Theme.Shadow`, `Theme.ChipFill`) across Light and Dark modes.
///
/// Never steals keyboard focus from fullscreen games or active apps. Hovering pauses auto-dismiss so
/// the user can click Trim/Edit, Copy, or Reveal in Finder effortlessly.
public final class ReplaySaveToast {
    public struct Content: Equatable {
        public let id: UUID
        public let title: String
        public let subtitle: String
        public let durationText: String?
        public let thumbnail: NSImage?
        public let isError: Bool
        public let showsActions: Bool

        public init(
            id: UUID = UUID(),
            title: String,
            subtitle: String,
            durationText: String? = nil,
            thumbnail: NSImage? = nil,
            isError: Bool = false,
            showsActions: Bool = true
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.durationText = durationText
            self.thumbnail = thumbnail
            self.isError = isError
            self.showsActions = showsActions
        }
    }

    public var onOpen: ((UUID) -> Void)?
    public var onCopy: ((UUID) -> Bool)?
    public var onReveal: ((UUID) -> Void)?

    /// Room around the card so its soft downward floating-card shadow (blur 14, drop 6) never clips.
    private static let shadowMargin: CGFloat = 30

    private var panel: NSPanel?
    private var hosting: NSHostingView<ReplaySaveToastContainer>?
    private let model = ReplaySaveToastModel()
    private var dismissTask: Task<Void, Never>?
    private var windowLease: ActiveResources.Lease?
    private var currentHold: Duration = .milliseconds(4200)

    public init() {
        model.onHoverChanged = { [weak self] hovering in
            self?.handleHover(hovering)
        }
        model.onOpen = { [weak self] id in
            self?.dismiss(animated: false)
            self?.onOpen?(id)
        }
        model.onCopy = { [weak self] id in
            self?.onCopy?(id) ?? false
        }
        model.onReveal = { [weak self] id in
            self?.dismiss(animated: false)
            self?.onReveal?(id)
        }
        model.onClose = { [weak self] in
            self?.dismiss(animated: true)
        }
    }

    isolated deinit {
        dismissTask?.cancel()
        panel?.orderOut(nil)
    }

    /// Exposed internally for UI tests and snapshot verification.
    var previewContentView: NSView? { panel?.contentView }

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    /// Places the toast card in `position`'s corner (falling back to `.topRight` when HUD is `.off`),
    /// shifting vertically clear of `ReplayStatusHUD` when both occupy the same corner.
    public static func origin(
        for size: CGSize,
        in visibleFrame: CGRect,
        position: ReplayHUDPosition,
        hudVisibleInSameCorner: Bool,
        inset: CGFloat = ReplayStatusHUD.edgeInset
    ) -> CGPoint {
        let resolved = position == .off ? .topRight : position
        let verticalOffset = hudVisibleInSameCorner ? ReplayStatusHUD.toastClearance : 0
        switch resolved {
        case .off, .topRight:
            return CGPoint(
                x: visibleFrame.maxX - inset - size.width,
                y: visibleFrame.maxY - inset - verticalOffset - size.height
            )
        case .topLeft:
            return CGPoint(
                x: visibleFrame.minX + inset,
                y: visibleFrame.maxY - inset - verticalOffset - size.height
            )
        case .bottomLeft:
            return CGPoint(
                x: visibleFrame.minX + inset,
                y: visibleFrame.minY + inset + verticalOffset
            )
        case .bottomRight:
            return CGPoint(
                x: visibleFrame.maxX - inset - size.width,
                y: visibleFrame.minY + inset + verticalOffset
            )
        }
    }

    /// Shows `content` in `position`'s corner without activating the app.
    public func show(
        _ content: Content,
        position: ReplayHUDPosition,
        hudVisible: Bool,
        screenFrame: CGRect? = nil,
        hold: Duration = .milliseconds(4200)
    ) {
        dismissTask?.cancel()
        currentHold = hold
        model.copied = false
        model.content = content

        let panel = self.panel ?? makePanel()
        self.panel = panel
        hosting?.layoutSubtreeIfNeeded()
        let contentSize = hosting?.fittingSize ?? CGSize(width: 384 + Self.shadowMargin * 2, height: 68 + Self.shadowMargin * 2)
        let cardSize = CGSize(
            width: ceil(max(260, contentSize.width - Self.shadowMargin * 2)),
            height: ceil(max(54, contentSize.height - Self.shadowMargin * 2))
        )
        let visible = screenFrame ?? NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardOrigin = Self.origin(
            for: cardSize,
            in: visible,
            position: position,
            hudVisibleInSameCorner: hudVisible && position.isVisible
        )
        let targetFrame = CGRect(origin: cardOrigin, size: cardSize).insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin).integral
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion || panel.isVisible {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            let resolvedCorner = position == .off ? .topRight : position
            let slideX: CGFloat = (resolvedCorner == .topLeft || resolvedCorner == .bottomLeft) ? -16 : 16
            panel.setFrame(targetFrame.offsetBy(dx: slideX, dy: 0), display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Theme.Motion.slide
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1
            }
        }

        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
        if let view = panel.contentView {
            VoiceOver.announce("\(content.title). \(content.subtitle)", from: view)
        }
        scheduleDismiss()
    }

    /// Plays a crisp, understated confirmation sound for Instant Replay saves.
    public static func playSaveChime() {
        guard let sound = NSSound(named: NSSound.Name("Glass")) ?? NSSound(named: NSSound.Name("Tink")) else { return }
        sound.volume = 0.45
        sound.stop()
        sound.play()
    }

    public func dismiss(animated: Bool = true) {
        dismissTask?.cancel()
        dismissTask = nil
        guard let panel, panel.isVisible else {
            windowLease = nil
            return
        }
        let duration = (!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? 0 : Theme.Motion.fade
        if duration == 0 {
            panel.orderOut(nil)
            windowLease = nil
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
            self?.windowLease = nil
        }
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            dismissTask?.cancel()
            dismissTask = nil
        } else if isVisible {
            scheduleDismiss(after: .milliseconds(1600))
        }
    }

    private func scheduleDismiss(after delay: Duration? = nil) {
        dismissTask?.cancel()
        let wait = delay ?? currentHold
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.dismiss(animated: true)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.sharingType = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let host = NSHostingView(rootView: ReplaySaveToastContainer(model: model, shadowMargin: Self.shadowMargin))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host
        hosting = host
        return panel
    }
}

@Observable
final class ReplaySaveToastModel {
    var content = ReplaySaveToast.Content(title: "", subtitle: "")
    var isHovering = false
    var copied = false
    @ObservationIgnored var onHoverChanged: ((Bool) -> Void)?
    @ObservationIgnored var onOpen: ((UUID) -> Void)?
    @ObservationIgnored var onCopy: ((UUID) -> Bool)?
    @ObservationIgnored var onReveal: ((UUID) -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?
}

private struct ReplaySaveToastContainer: View {
    let model: ReplaySaveToastModel
    let shadowMargin: CGFloat

    var body: some View {
        ReplaySaveToastView(model: model)
            .shadow(
                color: .black.opacity(Double(Theme.Shadow.opacity)),
                radius: Theme.Shadow.radius,
                y: Theme.Shadow.drop
            )
            .padding(shadowMargin)
            .fixedSize()
    }
}

struct ReplaySaveToastView: View {
    let model: ReplaySaveToastModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isDark: Bool { colorScheme == .dark }
    private var increasedContrast: Bool { colorSchemeContrast == .increased }

    private var cardFill: Color {
        if reduceTransparency {
            return Color(nsColor: .windowBackgroundColor)
        }
        return Color(cgColor: Theme.Material.cardFill(dark: isDark))
    }

    var body: some View {
        let content = model.content
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        HStack(spacing: 11) {
            if content.showsActions || content.thumbnail != nil {
                thumbnailView(content)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(cgColor: Theme.ChipFill.hoverColor(dark: isDark, contrast: increasedContrast)))
                    Image(systemName: content.isError ? "exclamationmark.triangle.fill" : "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(content.isError ? Color(nsColor: .systemOrange) : Color.accentColor)
                }
                .frame(width: 34, height: 34)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if content.showsActions || content.thumbnail != nil {
                        Image(systemName: content.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(content.isError ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen))
                    }
                    Text(verbatim: content.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(verbatim: content.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if content.showsActions {
                HStack(spacing: 4) {
                    ToastChipButton(
                        symbol: "scissors",
                        tint: nil,
                        help: String(localized: "Trim or Edit Replay", bundle: .module)
                    ) {
                        model.onOpen?(content.id)
                    }
                    ToastChipButton(
                        symbol: model.copied ? "checkmark" : "doc.on.doc",
                        tint: model.copied ? Color(nsColor: .systemGreen) : nil,
                        help: String(localized: "Copy Replay", bundle: .module)
                    ) {
                        if model.onCopy?(content.id) == true {
                            model.copied = true
                        }
                    }
                    ToastChipButton(
                        symbol: "folder",
                        tint: nil,
                        help: String(localized: "Show in Finder", bundle: .module)
                    ) {
                        model.onReveal?(content.id)
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(width: content.showsActions ? 392 : 276)
        .background(cardFill, in: shape)
        .overlay(
            shape.strokeBorder(
                Color(cgColor: Theme.Material.edge(dark: isDark, contrast: increasedContrast)),
                lineWidth: Theme.Material.edgeWidth(contrast: increasedContrast)
            )
        )
        .contentShape(shape)
        .onTapGesture {
            if content.showsActions {
                model.onOpen?(content.id)
            } else {
                model.onClose?()
            }
        }
        .onHover { hovering in
            model.isHovering = hovering
            model.onHoverChanged?(hovering)
        }
    }

    @ViewBuilder
    private func thumbnailView(_ content: ReplaySaveToast.Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            if let image = content.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 78, height: 48)
                    .clipped()
            } else {
                ZStack {
                    Color(cgColor: Theme.ChipFill.hoverColor(dark: isDark, contrast: increasedContrast))
                    Image(systemName: "film")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 78, height: 48)
            }

            if let duration = content.durationText {
                // Matches Quick Access & Capture History recording length badge (`media-badge`: black 0.55).
                Text(verbatim: duration)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(4)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                Color(cgColor: Theme.PictureBorder.color(dark: isDark, contrast: increasedContrast)),
                lineWidth: Theme.PictureBorder.width(contrast: increasedContrast)
            )
        )
    }
}

private struct ToastChipButton: View {
    let symbol: String
    let tint: Color?
    let help: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let dark = colorScheme == .dark
        let contrast = colorSchemeContrast == .increased
        let fill = hovered
            ? Color(cgColor: Theme.ChipFill.selectedColor(dark: dark, contrast: contrast))
            : Color(cgColor: Theme.ChipFill.hoverColor(dark: dark, contrast: contrast))
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 28, height: 28)
                .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(Text(verbatim: help))
    }
}
