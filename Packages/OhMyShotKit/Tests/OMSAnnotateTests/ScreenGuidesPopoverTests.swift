import AppKit
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSAnnotate

@MainActor
private final class LiveLayoutPopoverFixture {
    let visibleFrame: CGRect
    let popoverWindow: NSWindow
    let popoverContentView: NSView
    let hostingView: NSHostingView<ScreenGuidesLayoutPopoverView>
    let columnsSize: CGSize
    let initialWindowHeight: CGFloat
    let initialContentHeight: CGFloat

    private let anchorWindow: NSPanel
    private let controller: ScreenGuidesController
    private let defaults: UserDefaults
    private let suite: String
    private let toolbar: GuidesToolbar

    var model: LayoutPopoverModel { hostingView.rootView.model }

    private init(
        visibleFrame: CGRect,
        anchorWindow: NSPanel,
        controller: ScreenGuidesController,
        defaults: UserDefaults,
        suite: String,
        toolbar: GuidesToolbar,
        popoverWindow: NSWindow,
        popoverContentView: NSView,
        hostingView: NSHostingView<ScreenGuidesLayoutPopoverView>,
        columnsSize: CGSize
    ) {
        self.visibleFrame = visibleFrame
        self.anchorWindow = anchorWindow
        self.controller = controller
        self.defaults = defaults
        self.suite = suite
        self.toolbar = toolbar
        self.popoverWindow = popoverWindow
        self.popoverContentView = popoverContentView
        self.hostingView = hostingView
        self.columnsSize = columnsSize
        initialWindowHeight = popoverWindow.frame.height
        initialContentHeight = popoverContentView.frame.height
    }

    static func make() async throws -> LiveLayoutPopoverFixture {
        let screen = try #require(NSScreen.screens.first)
        let visibleFrame = screen.visibleFrame
        let (anchorWindow, anchor) = try makeAnchor(visibleFrame: visibleFrame)
        let (controller, defaults, suite) = makeController()
        controller.updateLayout(configuration(for: .columns))
        let toolbar = GuidesToolbar(controller: controller)
        let toolbarView = try #require(toolbar.contentView as? GuidesToolbarView)
        let existingWindowIDs = Set(NSApp.windows.map { ObjectIdentifier($0) })
        toolbarView.onOpenLayoutPopover?(anchor)
        await nextMainQueueTurn()

        let popoverWindow = try #require(NSApp.windows.first {
            !existingWindowIDs.contains(ObjectIdentifier($0)) && $0.isVisible
        })
        let contentView = try #require(popoverWindow.contentView)
        let hostingView = try #require(popoverHostingView(in: contentView))
        return LiveLayoutPopoverFixture(
            visibleFrame: visibleFrame,
            anchorWindow: anchorWindow,
            controller: controller,
            defaults: defaults,
            suite: suite,
            toolbar: toolbar,
            popoverWindow: popoverWindow,
            popoverContentView: contentView,
            hostingView: hostingView,
            columnsSize: fittingSize(for: .columns)
        )
    }

    func selectMode(_ kind: LayoutOverlayConfig.Kind) async -> CGSize {
        model.update {
            $0.kind = kind
            $0.isEnabled = true
        }
        await Self.nextMainQueueTurn()
        return Self.fittingSize(for: kind)
    }

    func expectVisibleContent(for kind: LayoutOverlayConfig.Kind) {
        let requiredSize = Self.fittingSize(for: kind)
        let frame = popoverWindow.frame
        let contentFrame = popoverContentView.frame
        #expect(popoverWindow.isVisible)
        #expect(toolbar.isPopoverShown)
        #expect(NSApp.windows.contains { $0 === popoverWindow })
        #expect(popoverWindow.contentView === popoverContentView)
        #expect(hostingView.window === popoverWindow)
        #expect(frame.width >= requiredSize.width - 1)
        #expect(frame.height >= requiredSize.height - 1)
        #expect(contentFrame.width >= requiredSize.width - 1)
        #expect(contentFrame.height >= requiredSize.height - 1)
        #expect(frame.minX >= visibleFrame.minX)
        #expect(frame.maxX <= visibleFrame.maxX)
        #expect(frame.minY >= visibleFrame.minY)
        #expect(frame.maxY <= visibleFrame.maxY)
    }

    func close() {
        toolbar.dismissPopover()
        toolbar.close()
        anchorWindow.close()
        controller.stop()
        defaults.removePersistentDomain(forName: suite)
    }

    fileprivate static func configuration(for kind: LayoutOverlayConfig.Kind) -> LayoutOverlayConfig {
        LayoutOverlayConfig(
            isEnabled: true,
            kind: kind,
            columnCount: 4,
            columnGutter: 16,
            columnMargin: 16,
            maxContainerWidth: 1440,
            rowCount: 0,
            respectsSafeArea: true
        )
    }

    private static func fittingSize(for kind: LayoutOverlayConfig.Kind) -> CGSize {
        let hosting = NSHostingController(rootView: ScreenGuidesLayoutPopoverView(model: LayoutPopoverModel(config: configuration(for: kind))))
        hosting.view.layoutSubtreeIfNeeded()
        return hosting.view.fittingSize
    }

    fileprivate static func makeAnchor(visibleFrame: CGRect) throws -> (NSPanel, RailChip) {
        let window = NSPanel(
            contentRect: CGRect(x: visibleFrame.midX - 160, y: visibleFrame.maxY - 54, width: 320, height: 54),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.orderFrontRegardless()

        let anchor = RailChip(image: NSImage(), target: nil, action: nil)
        anchor.frame = CGRect(x: 145, y: 12, width: 30, height: 30)
        let contentView = try #require(window.contentView)
        contentView.addSubview(anchor)
        window.displayIfNeeded()
        return (window, anchor)
    }

    private static func makeController() -> (ScreenGuidesController, UserDefaults, String) {
        let suite = "ohmyshot.tests.guides.popover.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (ScreenGuidesController(defaults: defaults), defaults, suite)
    }

    private static func nextMainQueueTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private static func popoverHostingView(in root: NSView?) -> NSHostingView<ScreenGuidesLayoutPopoverView>? {
        var pendingViews = root.map { [$0] } ?? []
        while let view = pendingViews.popLast() {
            if let hostingView = view as? NSHostingView<ScreenGuidesLayoutPopoverView> {
                return hostingView
            }
            pendingViews.append(contentsOf: view.subviews)
        }
        return nil
    }
}

@MainActor
struct ScreenGuidesPopoverTests {
    @Test func layoutPopoverUsesVisibleSpaceAndGuideCanvasSitsBelowModalPanels() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let toolbarAtTop = CGRect(x: 700, y: 840, width: 30, height: 30)
        let toolbarAtBottom = CGRect(x: 700, y: 30, width: 30, height: 30)

        #expect(GuidesLayoutPopoverPlacement.preferredEdge(anchorFrame: toolbarAtTop, visibleFrame: visibleFrame) == .minY)
        #expect(GuidesLayoutPopoverPlacement.preferredEdge(anchorFrame: toolbarAtBottom, visibleFrame: visibleFrame) == .maxY)
        #expect(GuidesPanel.level.rawValue > NSWindow.Level.normal.rawValue)
        #expect(GuidesPanel.level.rawValue < NSWindow.Level.modalPanel.rawValue)
    }

    @Test func layoutPopoverFitsVisibleScreenAtTopForColumnsAndBothModes() throws {
        let screen = try #require(NSScreen.screens.first)
        let visibleFrame = screen.visibleFrame
        let (anchorWindow, anchor) = try LiveLayoutPopoverFixture.makeAnchor(visibleFrame: visibleFrame)
        defer { anchorWindow.close() }
        let anchorScreenFrame = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let spaceBelowAnchor = anchorScreenFrame.minY - visibleFrame.minY
        let spaceAboveAnchor = visibleFrame.maxY - anchorScreenFrame.maxY
        #expect(anchorScreenFrame.minY > visibleFrame.midY)
        #expect(anchorScreenFrame.maxY <= visibleFrame.maxY)
        #expect(spaceBelowAnchor > spaceAboveAnchor)

        for kind in [LayoutOverlayConfig.Kind.columns, .columnsAndGrid] {
            let config = LiveLayoutPopoverFixture.configuration(for: kind)
            let hosting = NSHostingController(rootView: ScreenGuidesLayoutPopoverView(model: LayoutPopoverModel(config: config)))
            hosting.view.layoutSubtreeIfNeeded()
            let requiredContentSize = hosting.view.fittingSize
            #expect(requiredContentSize.width > 0 && requiredContentSize.height > 0)
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = false
            popover.contentViewController = hosting
            GuidesLayoutPopoverPlacement.show(popover, relativeTo: anchor)
            defer { popover.close() }

            let popoverWindow = try #require(hosting.view.window)
            let frame = popoverWindow.frame
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minX >= visibleFrame.minX)
            #expect(frame.maxX <= visibleFrame.maxX)
            #expect(frame.minY >= visibleFrame.minY)
            #expect(frame.maxY <= visibleFrame.maxY)
            #expect(hosting.view.frame.width >= requiredContentSize.width - 1)
            #expect(hosting.view.frame.height >= requiredContentSize.height - 1)
        }
    }

    @Test func openLayoutPopoverResizesInPlaceAcrossColumnsAndBoth() async throws {
        let fixture = try await LiveLayoutPopoverFixture.make()
        defer { fixture.close() }

        fixture.expectVisibleContent(for: .columns)
        let bothSize = await fixture.selectMode(.columnsAndGrid)
        #expect(bothSize.height > fixture.columnsSize.height)
        #expect(fixture.popoverWindow.frame.height > fixture.initialWindowHeight + 1)
        #expect(fixture.popoverContentView.frame.height > fixture.initialContentHeight + 1)
        fixture.expectVisibleContent(for: .columnsAndGrid)

        let columnsAgainSize = await fixture.selectMode(.columns)
        #expect(abs(columnsAgainSize.height - fixture.columnsSize.height) <= 1)
        #expect(abs(fixture.popoverWindow.frame.height - fixture.initialWindowHeight) <= 1)
        #expect(abs(fixture.popoverContentView.frame.height - fixture.initialContentHeight) <= 1)
        fixture.expectVisibleContent(for: .columns)
    }
}
