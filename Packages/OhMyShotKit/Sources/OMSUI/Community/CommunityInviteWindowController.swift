import AppKit
import Foundation
import OMSCore
import OMSDesign
import SwiftUI

/// The invitation to star OhMyShot on GitHub or join MMFoundation's Discord, shown once ever (`CommunityInvite` decides
/// when). It looks like the onboarding window: a plain window, never modal, with Not Now, Join Discord, and Star on
/// GitHub. Star on GitHub opens the app's repository and Join Discord the organization's Discord, in the browser; they,
/// Not Now, Escape, and the close button all close the window, and each spends the invitation as much as the others.
public final class CommunityInviteWindowController: NSWindowController, NSWindowDelegate {
    public var onClose: (() -> Void)?

    private var windowLease: ActiveResources.Lease?

    public init() {
        let window = InvitationWindow.make()
        super.init(window: window)
        let controller = NSHostingController(rootView: CommunityInviteView(
            star: { [weak self] in
                NSWorkspace.shared.open(CommunityInvite.github)
                self?.close()
            },
            join: { [weak self] in
                NSWorkspace.shared.open(CommunityInvite.discord)
                self?.close()
            },
            close: { [weak self] in self?.close() }
        ))
        window.setContent(measuredOnce: controller)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func acquireLease() {
        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
    }

    public func show() { showInvitation(acquireLease) }

    #if DEBUG
    public func showBehindWallpaper() { showInvitationBehindWallpaper(acquireLease) }
    #endif

    public func windowWillClose(_ notification: Notification) {
        windowLease?.end()
        windowLease = nil
        onClose?()
    }
}

struct CommunityInviteView: View {
    let star: () -> Void
    let join: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: AppActivation.appIcon).resizable().interpolation(.high)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Enjoying OhMyShot?", bundle: .module)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("A star on GitHub helps more people find OhMyShot. On Discord, ask questions, share ideas, and hear what’s coming from MMFoundation, the people who make it.", bundle: .module)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            ButtonRow {
                Button(action: close) {
                    Text("Not Now", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)
                Button(action: join) {
                    Text("Join Discord", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                .help(Text(verbatim: CommunityInvite.discord.absoluteString))
                Button(action: star) {
                    Text("Star on GitHub", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                .prominentGlassButtonStyle()
                .keyboardShortcut(.defaultAction)
                .help(Text(verbatim: CommunityInvite.github.absoluteString))
            }
            .controlSize(.large)
            .padding(.top, 8)
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: 380)
    }
}
