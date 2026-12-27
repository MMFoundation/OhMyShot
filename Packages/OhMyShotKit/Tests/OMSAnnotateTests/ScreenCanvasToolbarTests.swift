import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSAnnotate

@MainActor
struct ScreenCanvasToolbarTests {
    private let scratch = ScratchDefaults()

    @Test func inactiveRequestsAndRetainedOwnershipRouteToExactlyOneCanvas() {
        var router = ScreenCanvasInputRouter()
        let only = router.route(guidesActive: true, drawingActive: false, selecting: .drawing)
        #expect(only.guidesCanReceiveInput && !only.drawingCanReceiveInput)
        let both = router.route(guidesActive: true, drawingActive: true)
        #expect(both.guidesCanReceiveInput && !both.drawingCanReceiveInput)
        let selected = router.route(guidesActive: true, drawingActive: true, selecting: .drawing)
        #expect(router.route(guidesActive: true, drawingActive: true) == selected)
        let none = router.route(guidesActive: false, drawingActive: false, selecting: .guides)
        #expect(!none.guidesCanReceiveInput && !none.drawingCanReceiveInput)
    }

    @Test func menuValidationKeepsSaveDisabledWithoutGuidesOrLayout() throws {
        let controller = ScreenGuidesController(defaults: scratch.make())
        let bar = GuidesToolbarView(controller: controller)
        let menu = try #require(bar.makeSetsMenu())
        let save = try #require(menu.items.first)
        menu.update()
        #expect(!save.isEnabled)
        #expect(menu.items.filter(\.isSectionHeader).allSatisfy { !$0.isEnabled })

        controller.applyLayoutPreset(.grid8pt)
        menu.update()
        #expect(save.isEnabled)
        let saved = try #require(controller.saveCurrentSet(named: "Grid"))
        let updated = try #require(bar.makeSetsMenu())
        updated.update()
        let parent = try #require(updated.items.first { $0.title == saved.name })
        #expect(parent.isEnabled)
        let submenu = try #require(parent.submenu)
        submenu.update()
        let actions = submenu.items.filter { !$0.isSeparatorItem }
        #expect(actions.count == 4 && submenu.item(at: 3)?.isSeparatorItem == true)
        #expect(actions.allSatisfy { $0.target === bar && $0.isEnabled && $0.representedObject as? UUID == saved.id })
        #expect(Set(actions.compactMap(\.action)).count == 4)

        controller.toggleLayout()
        menu.update()
        #expect(!save.isEnabled)
    }

    #if DEBUG
    @Test func guidesAloneCanBeSavedFromTheToolbar() throws {
        let controller = ScreenGuidesController(defaults: scratch.make())
        defer { controller.stop() }
        let view = controller.debugAttachBoard(frame: CGRect(x: -9000, y: -9000, width: 400, height: 300), display: 1)
        try #require(view.window?.isVisible == false)
        let bar = GuidesToolbarView(controller: controller)
        try #require(controller.addGuide(on: 1, axis: .vertical, position: 42) != nil)
        let menu = try #require(bar.makeSetsMenu())
        menu.update()
        #expect(menu.items.first?.isEnabled == true)
        controller.clearGuides()
        menu.update()
        #expect(menu.items.first?.isEnabled == false)
    }
    #endif

    @Test func hoveringThroughARefreshKeepsHelpUntilItChangesOrThePointerLeaves() throws {
        let guides = ScreenGuidesController(defaults: scratch.make())
        let sketch = ScreenSketchController(defaults: scratch.make())
        let guideBar = GuidesToolbarView(controller: guides)
        let sketchBar = SketchToolbarView(controller: sketch)
        let enter = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        let exit = try #require(NSEvent.enterExitEvent(
            with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        let through = String(localized: "Click Through", bundle: .module)
        let width = String(localized: "Line Width", bundle: .module)
        let dash = String(localized: "Line Style", bundle: .module)
        let chips = try [
            toolbarChip(through, in: guideBar), toolbarChip(width, in: guideBar), toolbarChip(dash, in: guideBar),
            toolbarChip(through, in: sketchBar), toolbarChip(width, in: sketchBar),
        ]
        for chip in chips {
            #expect(chip.acceptsFirstMouse(for: nil) && chip.showsHoverTag)
            chip.mouseEntered(with: enter)
            #expect(HoverTag.shared.isShowing(for: chip))
            chip.mouseExited(with: exit)
            #expect(!HoverTag.shared.isShowing(for: chip))
        }
        guides.setClicksThrough(true)
        sketch.setClicksThrough(true)
        guides.toggleDashed()
        guides.cycleLineWidth()
        sketch.cycleLineWidth()
        guideBar.refresh()
        sketchBar.refresh()
        for chip in chips {
            chip.mouseEntered(with: enter)
            #expect(HoverTag.shared.isShowing(for: chip))
            chip.toolTip = "Updated"
            #expect(!HoverTag.shared.isShowing(for: chip))
            chip.mouseExited(with: exit)
        }
    }

    @Test func bothWidthMenusStartCheckedAndFollowEveryChoice() throws {
        let guides = ScreenGuidesController(defaults: scratch.make())
        let sketch = ScreenSketchController(defaults: scratch.make())
        let guideBar = GuidesToolbarView(controller: guides)
        let sketchBar = SketchToolbarView(controller: sketch)
        let label = String(localized: "Line Width", bundle: .module)
        func check(_ bar: NSView, _ names: [String], _ selected: String) throws {
            let menu = try #require(toolbarChip(label, in: bar).menu)
            #expect(menu.items.map(\.title) == names)
            #expect(menu.items.allSatisfy { $0.target === bar && $0.action != nil })
            #expect(menu.items.filter { $0.state == .on }.compactMap { $0.representedObject as? String } == [selected])
        }
        for _ in 0..<3 {
            try check(guideBar, GuideLineWidth.allCases.map(\.name), guides.lineWidth.rawValue)
            try check(sketchBar, ScreenSketchController.LineWidth.allCases.map(\.name), sketch.lineWidth.rawValue)
            guides.cycleLineWidth()
            sketch.cycleLineWidth()
            guideBar.refresh()
            sketchBar.refresh()
        }
    }

    @Test func bothPanelsResizeAroundTheSameCenterWithoutTakingFocus() throws {
        let guides = ScreenGuidesController(defaults: scratch.make())
        let sketch = ScreenSketchController(defaults: scratch.make())
        let guideBar = GuidesToolbar(controller: guides)
        let sketchBar = SketchToolbar(controller: sketch)
        defer { guideBar.close(); sketchBar.close() }
        let before = [guideBar.capsuleFrame, sketchBar.capsuleFrame]
        guides.onCapture = {}
        sketch.onCapture = {}
        guideBar.refreshAndResize()
        sketchBar.refreshAndResize()
        for (panel, old) in zip([guideBar, sketchBar] as [NSPanel], before) {
            #expect(!panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.level == .statusBar && panel.isMovableByWindowBackground)
            let bar = try #require(panel.contentView)
            let capsule = panel.frame.insetBy(dx: 24, dy: 24)
            #expect(capsule.size == bar.fittingSize && capsule.width > old.width)
            #expect(abs(capsule.midX - old.midX) <= 0.5 && abs(capsule.midY - old.midY) <= 0.5)
        }
    }
}
