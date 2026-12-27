import AppKit
import SwiftUI
import Testing
@testable import OMSUI

/// Windows whose content is SwiftUI keep the size and the minimum they are given: their hosting view sets neither, so
/// laying a window out never resizes it. The windows are shown behind the desktop picture, never in front of anyone.
@MainActor
struct HostedWindowSizeTests {
    /// The donation invitation opens as large as its content under the title bar, and laying it out leaves it so. When
    /// SwiftUI sized it, AppKit resized it as it laid it out, and on macOS 26.3 that ended the app at every launch.
    @Test func theDonationInvitationKeepsTheSizeItIsGiven() async throws {
        let controller = DonationInviteWindowController()
        let window = try #require(controller.window)
        defer { controller.close() }
        let content = try #require(window.contentViewController as? NSHostingController<DonationInviteView>)
        try await Self.expectKeepsItsSize(window, content: content)
    }

    /// The community invitation is made the same way, and keeps its size the same way.
    @Test func theCommunityInvitationKeepsTheSizeItIsGiven() async throws {
        let controller = CommunityInviteWindowController()
        let window = try #require(controller.window)
        defer { controller.close() }
        let content = try #require(window.contentViewController as? NSHostingController<CommunityInviteView>)
        try await Self.expectKeepsItsSize(window, content: content)
    }

    /// What's New keeps its size and its 540 × 540 minimum once shown, and a size it is resized to, the notes filling
    /// it: as the window's content view, the notes' hosting view put their own minimum, far smaller, in place of the
    /// window's.
    @Test func whatsNewKeepsItsSizeAndMinimum() async throws {
        let controller = ReleaseNotesWindowController(
            version: "0.11.0", markdown: "## Added\n\n- One thing.\n- Another thing."
        )
        let window = try #require(controller.window)
        defer { controller.close() }
        let given = window.frame.size
        Self.showBehindWallpaper(window)
        try await Self.layOut(window)
        #expect(window.minSize == CGSize(width: 540, height: 540))
        #expect(window.frame.size == given)
        let notes = try #require(window.contentView?.subviews.first)
        #expect(Self.sizingConstraints(of: notes).isEmpty)

        #expect(window.styleMask.contains(.resizable))
        window.setContentSize(CGSize(width: 700, height: 600))
        try await Self.layOut(window)
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 700, height: 600))
        #expect(notes.frame == CGRect(x: 0, y: 0, width: 700, height: 600))
        #expect(window.minSize == CGSize(width: 540, height: 540))
    }

    private static func showBehindWallpaper(_ window: NSWindow) {
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
    }

    /// `window` is as large as `content` asks for, and a layout keeps it the size it was given then
    /// and the size it is given later.
    private static func expectKeepsItsSize<Content: View>(
        _ window: NSWindow, content: NSHostingController<Content>
    ) async throws {
        let given = window.frame.size
        #expect(given.width > 0 && given.height > 0)
        showBehindWallpaper(window)
        try await layOut(window)
        #expect(window.frame.size == given)
        // As large as SwiftUI asks for, the title bar's safe area included, as when SwiftUI sized the window: nothing
        // cut off and nothing added, the window's frame being whole points.
        let asked = content.sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity))
        #expect(abs(window.frame.width - asked.width) < 1 && abs(window.frame.height - asked.height) < 1)
        #expect(content.view.safeAreaInsets.top == window.frame.height - window.contentLayoutRect.height)
        #expect(sizingConstraints(of: content.view).isEmpty)

        let resized = CGSize(width: given.width + 40, height: given.height + 40)
        window.setContentSize(resized)
        try await layOut(window)
        #expect(window.frame.size == resized)
    }

    /// The constraints that size `view` besides those its frame makes: none, or the window follows them.
    private static func sizingConstraints(of view: NSView) -> [NSLayoutConstraint] {
        (view.constraintsAffectingLayout(for: .horizontal) + view.constraintsAffectingLayout(for: .vertical))
            .filter { String(describing: type(of: $0)) != "NSAutoresizingMaskLayoutConstraint" }
    }

    /// Lays the window out, and again once the run loop has turned and the display cycle has laid it out too, as it
    /// does when a window opens.
    private static func layOut(_ window: NSWindow) async throws {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        window.layoutIfNeeded()
    }
}
