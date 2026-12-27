import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    /// Cards made any width by dragging a card's inner edge, and put anywhere by dragging one with Option held (#90).
    @MainActor
    @Suite
    struct QuickAccessResizeMoveTests {}
}

extension QuickAccessWindowTests.QuickAccessResizeMoveTests {
    private func item() throws -> QuickAccessItem {
        try QuickAccessWindowTests.inMemoryItem(fileURL: URL(filePath: "/tmp/resize-move.png"), width: 800, height: 600)
    }

    private func cards(of controller: QuickAccessController) -> [CaptureCardView] {
        controller.stack?.subviews.compactMap { $0 as? CaptureCardView } ?? []
    }

    @Test func onlyTheInnerEdgeResizesAndOnlyWhenTheStackOffersIt() throws {
        let card = CaptureCardView(item: try item(), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 165)
        card.slidesFromLeft = true
        #expect(!card.isOnResizeGrip(CGPoint(x: 218, y: 80)))
        card.onResize = { _ in }
        #expect(card.isOnResizeGrip(CGPoint(x: 218, y: 80)))
        #expect(!card.isOnResizeGrip(CGPoint(x: 2, y: 80)))
        #expect(!card.isOnResizeGrip(CGPoint(x: 110, y: 80)))
        card.slidesFromLeft = false
        #expect(card.isOnResizeGrip(CGPoint(x: 2, y: 80)))
        #expect(!card.isOnResizeGrip(CGPoint(x: 218, y: 80)))
    }

    @Test(arguments: [QuickAccessCorner.bottomLeft, .bottomRight])
    func draggingAnEdgeResizesEveryCardAndSettingsKeepTheWidth(corner: QuickAccessCorner) throws {
        var prefs = QuickAccessPreferences(corner: corner, size: .medium)
        var kept: [QuickAccessSize] = []
        var actions = QuickAccessWindowTests.inertActions(succeeds: true)
        actions.preferences = { prefs }
        actions.resizeCards = { size in
            kept.append(size)
            prefs.size = size
        }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        defer { controller.dismissAll() }
        controller.add(try item())
        controller.add(try item())
        #expect(cards(of: controller).allSatisfy { $0.onResize != nil })
        let panel = try #require(controller.stack?.window)

        // Away from the screen's edge: rightward from a left corner, leftward from a right one.
        let outward: CGFloat = corner.slidesFromLeft ? 80 : -80
        controller.resizeCards(.began(CGPoint(x: 500, y: 300)))
        controller.resizeCards(.changed(CGPoint(x: 500 + outward, y: 300)))
        #expect(controller.liveSize?.cardWidth == 300)
        #expect(panel.frame.width == 300 + CardStackView.margin * 2)
        #expect(cards(of: controller).allSatisfy { $0.size.cardWidth == 300 && $0.frame.width == 300 })
        #expect(kept.isEmpty)
        controller.resizeCards(.ended(CGPoint(x: 500 + outward, y: 300)))
        #expect(kept.map(\.cardWidth) == [300])
        #expect(controller.liveSize == nil)
        #expect(panel.frame.width == 300 + CardStackView.margin * 2)
    }

    @Test func anEdgeLetGoWhereItStartedKeepsNothing() throws {
        var kept: [QuickAccessSize] = []
        var actions = QuickAccessWindowTests.inertActions(succeeds: true)
        actions.resizeCards = { kept.append($0) }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        defer { controller.dismissAll() }
        controller.add(try item())
        controller.resizeCards(.began(CGPoint(x: 500, y: 300)))
        controller.resizeCards(.changed(CGPoint(x: 502, y: 300)))
        controller.resizeCards(.ended(CGPoint(x: 502, y: 300)))
        #expect(kept.isEmpty)
    }

    @Test func optionDraggingMovesTheStackAndSettingsKeepWhereItWasPut() throws {
        var prefs = QuickAccessPreferences(corner: .bottomLeft, size: .medium)
        var placed: [(QuickAccessCorner, CGSize)] = []
        var actions = QuickAccessWindowTests.inertActions(succeeds: true)
        actions.preferences = { prefs }
        actions.placeCards = { corner, offset in
            placed.append((corner, offset))
            prefs.corner = corner
            prefs.offset = offset
        }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        defer { controller.dismissAll() }
        let first = try item(), arriving = try item()
        controller.add(first)
        let panel = try #require(controller.stack?.window)
        let screen = try #require(panel.screen)
        let visible = screen.visibleFrame
        let start = panel.frame
        let margin = CardStackView.margin
        // Stay in the lower-left quadrant even on a short display. A neighboring display
        // below can push the original panel up to keep its shadow on this screen.
        let dx = min(200, (visible.midX - start.midX - 1).rounded(.down))
        let dy = min(120, (visible.midY - start.midY - 1).rounded(.down))
        let moved = start.offsetBy(dx: dx, dy: dy)
        let pointer = CGPoint(x: start.midX, y: start.midY)
        let drop = CGPoint(x: pointer.x + dx, y: pointer.y + dy)

        controller.moveStack(.began(pointer))
        controller.moveStack(.changed(drop))
        #expect(panel.frame == moved)
        // A capture arriving meanwhile waits for the stack to be put down.
        controller.add(arriving)
        #expect(panel.frame == moved)
        #expect(cards(of: controller).count == 1)
        controller.moveStack(.ended(drop))
        #expect(placed.count == 1)
        #expect(placed.first?.0 == .bottomLeft)
        func distanceFromEdge(_ distance: CGFloat) -> CGFloat {
            let offset = (distance - QuickAccessPlacement.edge).rounded()
            return offset < QuickAccessPlacement.snap ? 0 : offset
        }
        let offset = CGSize(width: distanceFromEdge(moved.minX + margin - visible.minX),
                            height: distanceFromEdge(moved.minY + margin - visible.minY))
        #expect(placed.first?.1 == offset)
        // The enlarged stack can run out of space above the drop point.
        let frame = QuickAccessPlacement.panelFrame(
            corner: .bottomLeft, visible: visible, panelWidth: moved.width,
            panelHeight: CardStackView.height(for: [first, arriving], size: prefs.size), margin: margin, offset: offset
        )
        let neighbors = NSScreen.screens.filter { $0.frame != screen.frame }.map(\.frame)
        #expect(panel.frame == QuickAccessPlacement.keepingPanelOnDisplay(frame, display: screen.frame, neighboringDisplays: neighbors))
        #expect(cards(of: controller).count == 2)
    }
}
