import AppKit
import OMSCore
import OMSDesign
import SwiftUI

/// Unobtrusive corner status capsule showing that Instant Replay is armed, buffering, saving, or paused,
/// along with live microphone state. Matches OhMyShot's `ReadingCapsule` and `RecordingControlBar` tokens
/// across Light Mode, Dark Mode, Reduce Transparency, and Increase Contrast.
///
/// Always click-through (`ignoresMouseEvents = true`), never activates the app, and sets `sharingType = .none`
/// (in addition to OhMyShot's process-level ScreenCaptureKit exclusion) so it never appears in captures.
public final class ReplayStatusHUD {
    public enum MicrophoneState: Equatable, Sendable {
        case hidden
        case active
        case muted
    }

    public struct State: Equatable, Sendable {
        public var isActive: Bool
        public var isSaving: Bool
        public var isPaused: Bool
        public var position: ReplayHUDPosition
        public var durationLabel: String
        public var microphoneState: MicrophoneState

        public init(
            isActive: Bool = false,
            isSaving: Bool = false,
            isPaused: Bool = false,
            position: ReplayHUDPosition = .topRight,
            durationLabel: String = "30s",
            microphoneState: MicrophoneState = .hidden
        ) {
            self.isActive = isActive
            self.isSaving = isSaving
            self.isPaused = isPaused
            self.position = position
            self.durationLabel = durationLabel
            self.microphoneState = microphoneState
        }

        var accessibilityLabel: String {
            guard isActive, position.isVisible else { return "" }
            var parts = [isPaused
                ? String(localized: "Replay paused", bundle: .module)
                : String(localized: "Instant Replay active, keeping last \(durationLabel)", bundle: .module)]
            if isSaving { parts.append(String(localized: "Saving replay…", bundle: .module)) }
            if microphoneState != .hidden {
                parts.append(String(localized: "Microphone", bundle: .module))
                parts.append(microphoneState == .muted
                    ? String(localized: "Muted", bundle: .module)
                    : String(localized: "On", bundle: .module))
            }
            return parts.joined(separator: ", ")
        }
    }

    /// Standard inset from the display's visible frame edges.
    public static let edgeInset: CGFloat = 16
    /// Vertical clearance reserved when a save toast shares the same corner.
    public static let toastClearance: CGFloat = 36
    /// Room around the capsule for its soft downward shadow (floating reading: blur 8, drop 2).
    private static let shadowMargin: CGFloat = 18

    private var panel: NSPanel?
    private var hosting: NSHostingView<ReplayStatusHUDContainer>?
    private let model = ReplayStatusHUDModel()
    private var windowLease: ActiveResources.Lease?
    private var currentScreenFrame: CGRect?

    public init() {}

    isolated deinit {
        hide()
    }

    /// Whether the corner HUD panel is currently visible on screen.
    public var isVisible: Bool {
        panel?.isVisible == true
    }

    /// Computes the corner origin for a HUD of `size` inside `visibleFrame`.
    public static func origin(
        for size: CGSize,
        in visibleFrame: CGRect,
        position: ReplayHUDPosition,
        inset: CGFloat = edgeInset
    ) -> CGPoint {
        switch position {
        case .off, .topRight:
            CGPoint(x: visibleFrame.maxX - inset - size.width, y: visibleFrame.maxY - inset - size.height)
        case .topLeft:
            CGPoint(x: visibleFrame.minX + inset, y: visibleFrame.maxY - inset - size.height)
        case .bottomLeft:
            CGPoint(x: visibleFrame.minX + inset, y: visibleFrame.minY + inset)
        case .bottomRight:
            CGPoint(x: visibleFrame.maxX - inset - size.width, y: visibleFrame.minY + inset)
        }
    }

    /// Updates visibility, state, and screen placement.
    public func update(_ state: State, screenFrame: CGRect? = nil) {
        guard state.isActive, state.position.isVisible else {
            hide()
            return
        }
        model.state = state
        currentScreenFrame = screenFrame
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hosting?.layoutSubtreeIfNeeded()
        let contentSize = hosting?.fittingSize ?? CGSize(width: 86 + Self.shadowMargin * 2, height: 26 + Self.shadowMargin * 2)
        let cardSize = CGSize(
            width: max(60, ceil(contentSize.width - Self.shadowMargin * 2)),
            height: max(26, ceil(contentSize.height - Self.shadowMargin * 2))
        )
        let visible = screenFrame ?? NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardOrigin = Self.origin(for: cardSize, in: visible, position: state.position)
        let panelFrame = CGRect(origin: cardOrigin, size: cardSize).insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin)
        panel.setFrame(panelFrame.integral, display: true)
        if !panel.isVisible {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
        }
    }

    /// Hides the HUD immediately and releases its active window lease.
    public func hide() {
        panel?.orderOut(nil)
        windowLease = nil
    }

    /// Repositions the HUD after display topology changes without tearing down its panel.
    public func reposition(screenFrame: CGRect? = nil) {
        guard isVisible else { return }
        update(model.state, screenFrame: screenFrame ?? currentScreenFrame)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let host = NSHostingView(rootView: ReplayStatusHUDContainer(model: model, shadowMargin: Self.shadowMargin))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host
        hosting = host
        return panel
    }
}

@Observable
final class ReplayStatusHUDModel {
    var state = ReplayStatusHUD.State()
}

private struct ReplayStatusHUDContainer: View {
    let model: ReplayStatusHUDModel
    let shadowMargin: CGFloat

    var body: some View {
        ReplayStatusHUDView(model: model)
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .padding(shadowMargin)
            .fixedSize()
    }
}

struct ReplayStatusHUDView: View {
    let model: ReplayStatusHUDModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isDark: Bool { colorScheme == .dark }
    private var increasedContrast: Bool { colorSchemeContrast == .increased }

    private var capsuleFill: Color {
        if reduceTransparency {
            return Color(nsColor: .windowBackgroundColor)
        }
        return Color(cgColor: Theme.Material.capsuleFill(dark: isDark))
    }

    private var borderColor: Color {
        if model.state.isSaving {
            return Color.accentColor.opacity(increasedContrast ? 0.9 : 0.65)
        }
        return Color(cgColor: Theme.Material.edge(dark: isDark, contrast: increasedContrast))
    }

    private var borderWidth: CGFloat {
        model.state.isSaving ? 1.0 : Theme.Material.edgeWidth(contrast: increasedContrast)
    }

    var body: some View {
        let state = model.state
        let pillShape = RoundedRectangle(cornerRadius: 13, style: .circular)
        HStack(spacing: 5.5) {
            if state.isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .fill(state.isSaving ? Color.accentColor : Color(nsColor: .systemRed))
                    .frame(width: 6.5, height: 6.5)
            }

            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(state.isSaving ? Color.accentColor : (state.isPaused ? .secondary : .primary))

            Text(verbatim: state.durationLabel)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(state.isPaused ? .secondary : .primary)

            if state.microphoneState != .hidden {
                Rectangle()
                    .fill(Color(cgColor: Theme.Material.edge(dark: isDark, contrast: false)))
                    .frame(width: 0.75, height: 11)
                    .padding(.horizontal, 1)

                Image(systemName: state.microphoneState == .muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(
                        state.microphoneState == .muted
                            ? Color(nsColor: .systemRed)
                            : .secondary
                    )
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(capsuleFill, in: pillShape)
        .overlay(pillShape.strokeBorder(borderColor, lineWidth: borderWidth))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: state.accessibilityLabel))
    }
}
