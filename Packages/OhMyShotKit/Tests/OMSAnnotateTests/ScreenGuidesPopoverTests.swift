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
        hostingView: NSHostingView<ScreenGuidesLayoutPopoverView>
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
            hostingView: hostingView
        )
    }

    func selectMode(_ kind: LayoutOverlayConfig.Kind) async throws {
        let label: String
        switch kind {
        case .columns: label = String(localized: "Columns", bundle: .module)
        case .grid: label = String(localized: "Grid", bundle: .module)
        case .columnsAndGrid: label = String(localized: "Both", bundle: .module)
        case .baseline: label = String(localized: "Baseline", bundle: .module)
        }
        let segment = try accessibilityElement(labeled: label)
        let viewport = try viewportFrame()
        #expect(segment.accessibilityPerformPress(), "Could not activate mode segment: \(accessibilityDiagnostic(segment, label: label, viewport: viewport))")
        await Self.nextMainQueueTurn()
        #expect(model.config.kind == kind)
        #expect(model.config.isEnabled)
    }

    func expectPopoverVisible() {
        let frame = popoverWindow.frame
        #expect(popoverWindow.isVisible)
        #expect(toolbar.isPopoverShown)
        #expect(NSApp.windows.contains { $0 === popoverWindow })
        #expect(popoverWindow.contentView === popoverContentView)
        #expect(hostingView.window === popoverWindow)
        #expect(frame.minX >= visibleFrame.minX)
        #expect(frame.maxX <= visibleFrame.maxX)
        #expect(frame.minY >= visibleFrame.minY)
        #expect(frame.maxY <= visibleFrame.maxY)
    }

    func expectVisibleControls() throws {
        expectPopoverVisible()
        hostingView.layoutSubtreeIfNeeded()
        let viewport = try viewportFrame()
        let labels = [
            String(localized: "Layout Overlay", bundle: .module),
            String(localized: "Show Layout Overlay", bundle: .module),
            String(localized: "Presets", bundle: .module),
        ] + LayoutPreset.allCases.map(\.title)
        let elements = accessibilityElements(in: hostingView)
        let availableLabels = Set(elements.compactMap { $0.accessibilityLabel() })
        let availableElements = elements.map(accessibilitySummary)
        #expect(
            availableLabels.isSuperset(of: Set(labels)),
            "Missing accessible controls. Expected: \(labels); found: \(availableElements); viewport: \(viewport); host bounds: \(hostingView.bounds); visibleRect: \(hostingView.visibleRect)"
        )

        let actionableLabels = Set([
            String(localized: "Show Layout Overlay", bundle: .module),
        ] + LayoutPreset.allCases.map(\.title))
        for label in labels {
            guard let element = elements.first(where: { $0.accessibilityLabel() == label }) else {
                #expect(false, "Missing AX element: label=\(label); available elements: \(availableElements); viewport: \(viewport); host bounds: \(hostingView.bounds); visibleRect: \(hostingView.visibleRect)")
                continue
            }
            let diagnostic = accessibilityDiagnostic(element, label: label, viewport: viewport)
            let frame = element.accessibilityFrame()
            #expect(frame.width > 0 && frame.height > 0, "Invalid accessibility frame: \(diagnostic)")
            #expect(viewport.contains(frame), "Accessibility frame is outside the visible viewport: \(diagnostic)")
            if actionableLabels.contains(label) {
                let hitPoint = CGPoint(x: frame.midX, y: frame.midY)
                let hit = hostingView.accessibilityHitTest(hitPoint) as? any NSAccessibilityProtocol
                let actualHit = hit.map(accessibilitySummary) ?? "<none>"
                #expect(
                    hit?.accessibilityLabel() == label,
                    "AX hit-test mismatch at \(hitPoint): expected \(diagnostic); actual target: \(actualHit); viewport: \(viewport)"
                )
            }
        }
    }

    func toggleOverlay() async throws {
        let label = String(localized: "Show Layout Overlay", bundle: .module)
        let toggle = try accessibilityElement(labeled: label)
        let wasEnabled = model.config.isEnabled
        let viewport = try viewportFrame()
        #expect(toggle.accessibilityPerformPress(), "Could not press toggle: \(accessibilityDiagnostic(toggle, label: label, viewport: viewport))")
        await Self.nextMainQueueTurn()
        #expect(model.config.isEnabled != wasEnabled)
    }

    func apply(_ preset: LayoutPreset) async throws {
        let button = try accessibilityElement(labeled: preset.title)
        let expected = preset.apply(preservingColor: model.config.color, opacity: model.config.opacity)
        let viewport = try viewportFrame()
        #expect(button.accessibilityPerformPress(), "Could not press preset: \(accessibilityDiagnostic(button, label: preset.title, viewport: viewport))")
        await Self.nextMainQueueTurn()
        #expect(model.config == expected)
        expectPopoverVisible()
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

    private func accessibilityElement(labeled label: String) throws -> any NSAccessibilityProtocol {
        let elements = accessibilityElements(in: hostingView)
        let element = elements.first { $0.accessibilityLabel() == label }
        let availableLabels = Set(elements.compactMap { $0.accessibilityLabel() })
        let availableElements = elements.map(accessibilitySummary)
        let viewport = try viewportFrame()
        return try #require(
            element,
            "Missing AX element: label=\(label); available labels: \(availableLabels); available elements: \(availableElements); viewport: \(viewport); host bounds: \(hostingView.bounds); visibleRect: \(hostingView.visibleRect)"
        )
    }

    private func accessibilityElements(in root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
        var pending: [any NSAccessibilityProtocol] = [root]
        var visited = Set<ObjectIdentifier>()
        var elements: [any NSAccessibilityProtocol] = []
        while let element = pending.popLast() {
            guard visited.insert(ObjectIdentifier(element as AnyObject)).inserted else { continue }
            elements.append(element)
            pending.append(contentsOf: (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol })
        }
        return elements
    }

    private func viewportFrame() throws -> CGRect {
        let visibleRect = hostingView.visibleRect.intersection(hostingView.bounds)
        return try screenFrame(of: visibleRect, in: hostingView)
    }

    private func accessibilityDiagnostic(
        _ element: any NSAccessibilityProtocol,
        label: String,
        viewport: CGRect
    ) -> String {
        "\(accessibilitySummary(element)), viewport=\(viewport)"
    }

    private func accessibilitySummary(_ element: any NSAccessibilityProtocol) -> String {
        "label=\(element.accessibilityLabel() ?? "<none>"), role=\(String(describing: element.accessibilityRole())), frame=\(element.accessibilityFrame())"
    }

    private func screenFrame(of rect: CGRect, in view: NSView) throws -> CGRect {
        let window = try #require(view.window)
        let rectInWindow = view.convert(rect, to: nil)
        let first = window.convertPoint(toScreen: rectInWindow.origin)
        let second = window.convertPoint(toScreen: CGPoint(x: rectInWindow.maxX, y: rectInWindow.maxY))
        return CGRect(
            x: min(first.x, second.x),
            y: min(first.y, second.y),
            width: abs(second.x - first.x),
            height: abs(second.y - first.y)
        )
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

        try fixture.expectVisibleControls()
        try await fixture.selectMode(.columnsAndGrid)
        try fixture.expectVisibleControls()
        try await fixture.selectMode(.columns)
        try fixture.expectVisibleControls()

        try await fixture.toggleOverlay()
        try fixture.expectVisibleControls()
        try await fixture.toggleOverlay()
        try fixture.expectVisibleControls()

        for preset in LayoutPreset.allCases {
            try await fixture.apply(preset)
            try fixture.expectVisibleControls()
        }
    }
}
