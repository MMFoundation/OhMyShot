import AppKit
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
struct ScreenGuidesRegressionTests {
    private let scratch = ScratchDefaults()

    @Test func reapplyingTheCurrentPresetKeepsRedo() {
        let controller = ScreenGuidesController(defaults: scratch.make())
        controller.applyLayoutPreset(.grid8pt)
        controller.applyLayoutPreset(.baseline8pt)
        controller.undo()

        let model = LayoutPopoverModel(config: controller.layout)
        var changes = 0
        model.onApplyPreset = { _ in changes += 1 }
        model.apply(.grid8pt)
        #expect(changes == 0)
        model.apply(.columns12Full)
        #expect(changes == 1)

        controller.applyLayoutPreset(.grid8pt)
        #expect(controller.canRedo)
        controller.redo()
        #expect(controller.layout.kind == .baseline)
    }

    @Test func dragAvailabilityMatchesTheToolAndLock() {
        for axis in ScreenGuide.Axis.allCases {
            let guide = ScreenGuide(axis: axis, position: 42)
            let locked = ScreenGuide(axis: axis, position: 42, isLocked: true)
            for tool in ScreenGuidesController.Tool.allCases {
                #expect(tool.canDrag(guide) == (tool != .crosshair))
                #expect(!tool.canDrag(locked))
            }
        }
    }

    @Test func spacingCapsulesFitTheVisibleDisplayOrAreOmitted() throws {
        let safe = CGRect(x: 30, y: 25, width: 1170, height: 795)
        let size = CGSize(width: 106, height: 22)
        for axis in ScreenGuide.Axis.allCases {
            let gap = ScreenGuidesGeometry.Gap(axis: axis, start: 350, end: 550, isBetweenGuides: true)
            let center = try #require(ScreenGuidesGeometry.spacingCenter(for: gap, crossingAt: 1300, capsule: size, in: safe))
            let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            #expect(safe.contains(rect))
            #expect((axis == .vertical ? center.x : center.y) == gap.midpoint)

            let small = CGRect(x: 20, y: 20, width: 110, height: 26)
            let near = ScreenGuidesGeometry.Gap(axis: axis, start: 20, end: 45, isBetweenGuides: true)
            #expect(ScreenGuidesGeometry.spacingCenter(for: near, crossingAt: -40, capsule: size, in: small) == CGPoint(x: 75, y: 33))
            #expect(ScreenGuidesGeometry.spacingCenter(for: near, crossingAt: 0, capsule: size, in: small.insetBy(dx: 1, dy: 1)) == nil)
        }
    }

    @Test func gridLinesRetainTheirOriginAndIncludeTheLastStep() {
        let area = CGRect(x: 11, y: 27, width: 23.9999, height: 16)
        let config = LayoutOverlayConfig(isEnabled: true, kind: .grid, gridSpacing: 8, gridSubdivisions: 0)
        let grid = ScreenGuidesGeometry.gridLines(in: area, config: config)
        #expect(grid.vertical.map(\.position) == [11, 19, 27, 35])
        #expect(grid.horizontal.map(\.position) == [27, 35, 43])
        #expect(!grid.horizontal.contains { $0.major })
        #expect(!grid.vertical.contains { $0.major })
    }

    @Test(arguments: [1, 2], [false, true])
    func gridAndBandEdgesOccupyWholePixels(scale: Int, contrast: Bool) throws {
        let controller = ScreenGuidesController(defaults: scratch.make())
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        let view = GuidesCanvasView(frame: bounds, safeArea: bounds, backingScale: CGFloat(scale), display: 1, controller: controller)
        let side = 64 * scale
        func alpha(_ config: LayoutOverlayConfig, alongRow: Bool) throws -> [UInt8] {
            let context = try #require(CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 4 * side, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: 0, y: CGFloat(side))
            context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
            context.clear(bounds)
            view.drawLayoutOverlay(in: context, config: config, dark: false, contrast: contrast, showsLabels: false, unit: .points)
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return withExtendedLifetime(context) {
                (0..<side).map { index in
                    let offset = alongRow ? 4 * scale * side + index : index * side + 4 * scale
                    return pixels[4 * offset + 3]
                }
            }
        }

        for alongRow in [true, false] {
            let grid = try alpha(LayoutOverlayConfig(isEnabled: true, kind: .grid, gridSubdivisions: 2), alongRow: alongRow)
            let major = 16 * scale
            let minor = 8 * scale
            let majorWidth = contrast ? scale + 1 : scale
            let first = major - majorWidth / 2
            #expect((major - 2...major + 2).filter { grid[$0] > 0 } == Array(first..<(first + majorWidth)))
            #expect((minor - 2...minor + 2).filter { grid[$0] > 0 } == [minor])

            let bands = try alpha(LayoutOverlayConfig(
                isEnabled: true, kind: .columns, columnCount: 1, columnMargin: alongRow ? 16 : 100,
                rowCount: alongRow ? 0 : 1, rowMargin: 16
            ), alongRow: alongRow)
            let fill = bands[20 * scale]
            #expect(fill > 0)
            #expect((major - 2...major + 2).filter { bands[$0] > fill } == (contrast ? [major - 1, major] : [major]))
        }
    }

    #if DEBUG
    private var frame: CGRect { CGRect(x: -9000, y: -9000, width: 500, height: 300) }

    @Test func unchangedSelectedStylePreservesRedoAndStillUpdatesDefaults() throws {
        let defaults = scratch.make()
        let controller = ScreenGuidesController(defaults: defaults)
        defer { controller.stop() }
        let view = controller.debugAttachBoard(frame: frame, display: 1)
        #expect(view.window?.isVisible == false)
        controller.applyLayoutPreset(.grid8pt)
        let guide = try #require(controller.addGuide(on: 1, axis: .vertical, position: 100))
        controller.setGuideColor(.blue, for: guide.id, on: 1)
        controller.toggleGuideDashed(for: guide.id, on: 1)
        let second = try #require(controller.addGuide(on: 1, axis: .horizontal, position: 200))
        controller.undo()
        controller.selectGuide(guide.id, on: 1)
        controller.choose(.blue)
        controller.toggleDashed()
        controller.setGuideColor(.blue, for: guide.id, on: 1)
        controller.applyLayoutPreset(.grid8pt)
        let persisted = ScreenGuidesController(defaults: defaults)
        #expect(persisted.color == .blue && persisted.dashed)
        try #require(controller.canRedo)
        controller.redo()
        #expect(view.guides.last == second)

        controller.toggleLock(for: guide.id, on: 1)
        controller.choose(.green)
        controller.toggleDashed()
        #expect(view.guides.first?.color == .blue && view.guides.first?.dashed == true)
        #expect(controller.color == .green && !controller.dashed)
        controller.clearSelection()
        controller.choose(.purple)
        #expect(view.guides.last == second)
    }

    @Test func disconnectDropsTheSelectionAndPreservesOfflineGuides() throws {
        let controller = ScreenGuidesController(defaults: scratch.make())
        defer { controller.stop() }
        controller.debugAttachBoard(frame: frame, display: 1)
        let second = controller.debugAttachBoard(frame: frame.offsetBy(dx: 500, dy: 0), display: 2)
        let guide = try #require(controller.addGuide(on: 2, axis: .horizontal, position: 99))
        second.nudgePreview(dx: 2, dy: 3)
        controller.disconnectDisplay(2)
        #expect(second.selectedGuideID == nil)
        controller.clearGuides()
        let reconnected = controller.debugAttachBoard(frame: frame.offsetBy(dx: 500, dy: 0), display: 2)
        #expect(reconnected.selectedGuideID == nil)
        #expect(!controller.handle(try key("\u{7F}", keyCode: 51), onDisplay: 1))
        #expect(!controller.nudgeSelected(dx: 0, dy: 1))
        controller.choose(.blue)
        #expect(reconnected.guides == [guide])
        controller.disconnectDisplay(1)
        controller.disconnectDisplay(2)
        controller.clearGuides()
        #expect(controller.debugAttachBoard(frame: frame, display: 2).guides == [guide])
    }

    @Test func shrinkUndoAndReopenPreserveTheOriginalCoordinate() throws {
        let defaults = scratch.make()
        let controller = ScreenGuidesController(defaults: defaults)
        let large = CGRect(x: -9000, y: -9000, width: 1920, height: 1080)
        let small = CGRect(x: -9000, y: -9000, width: 1280, height: 720)
        let view = controller.debugAttachBoard(frame: large, display: 1)
        let guide = try #require(controller.addGuide(on: 1, axis: .vertical, position: 1500))
        let element = try #require(view.accessibilityChildren()?.first as? NSAccessibilityElement)
        view.frame = CGRect(origin: .zero, size: small.size)
        view.updateDisplayMetrics(safeArea: view.bounds, backingScale: 2)
        #expect(view.guides.first?.position == 1280)
        #expect(controller.saveCurrentSet(named: "Original", fromDisplay: 1)?.guides == [guide])
        #expect((element.accessibilityValue() as? String)?.contains("1280 pt") == true)
        #expect(!element.accessibilityFrame().isEmpty)
        #expect(ScreenGuidesGeometry.hitTest(at: CGPoint(x: 1279, y: 100), guides: view.guides)?.id == guide.id)
        controller.choose(.blue)
        #expect(controller.nudgeSelected(dx: -1, dy: 0))
        #expect(view.guides.first?.position == 1279)
        controller.undo()
        #expect(view.guides.first?.position == 1280)
        controller.stop()

        let reopened = ScreenGuidesController(defaults: defaults)
        defer { reopened.stop() }
        let restored = reopened.debugAttachBoard(frame: small, display: 1)
        #expect(restored.guides.first?.position == 1280)
        restored.frame = CGRect(origin: .zero, size: large.size)
        restored.updateDisplayMetrics(safeArea: restored.bounds, backingScale: 1)
        #expect(restored.guides.first?.position == 1500)
        #expect(restored.guides.first?.id == guide.id && restored.guides.first?.color == .blue)
    }

    @Test(arguments: [UInt16(49), 36, 76])
    func placementUsesTheKeyModifiersOnThePreviewDisplay(code: UInt16) throws {
        let controller = ScreenGuidesController(defaults: scratch.make())
        defer { controller.stop() }
        let receiving = controller.debugAttachBoard(frame: frame, display: 1)
        let preview = controller.debugAttachBoard(frame: frame.offsetBy(dx: 500, dy: 0), display: 2)
        preview.nudgePreview(dx: -117, dy: -27)
        func place(_ flags: NSEvent.ModifierFlags) throws -> Bool {
            controller.handle(try key(code == 49 ? " " : "\r", keyCode: code, modifiers: flags), onDisplay: 1)
        }
        #expect(try place(.option))
        #expect(try place(.shift))
        #expect(try place([.option, .shift]))
        #expect(try place([]))
        #expect(receiving.guides.isEmpty)
        #expect(preview.guides.map(\.position) == [133, 120, 136, 123])
        #expect(preview.guides.map(\.axis) == [.vertical, .horizontal, .vertical, .horizontal])
        #expect(try !place([.command, .shift]))
        #expect(try !place([.control, .option]))
        controller.choose(.select)
        #expect(try !place(.option))
        controller.choose(.horizontal)
        controller.setClicksThrough(true)
        #expect(try !place(.shift))
        #expect(preview.guides.count == 4)
    }

    @Test func quickGuidesRespectTheSafeAreaAndUndoAsAGroup() {
        let controller = ScreenGuidesController(defaults: scratch.make())
        defer { controller.stop() }
        let safe = CGRect(x: 10, y: 30, width: 480, height: 240)
        let view = controller.debugAttachBoard(frame: frame, safeArea: safe, display: 1)
        controller.addCenterGuides(on: 1)
        #expect(view.guides.map(\.position) == [150, 250])
        controller.addRuleOfThirdsGuides(on: 1)
        #expect(view.guides.map(\.position) == [150, 250, 110, 190, 170, 330])
        #expect(view.selectedGuideID == view.guides.last?.id)
        controller.undo()
        #expect(view.guides.map(\.position) == [150, 250])
        controller.undo()
        #expect(view.guides.isEmpty)
    }

    @Test(arguments: [false, true])
    func flippingUsesTheNewExtentOrPointerCoordinate(portrait: Bool) throws {
        let controller = ScreenGuidesController(defaults: scratch.make())
        defer { controller.stop() }
        let rect = portrait ? CGRect(x: -9000, y: -9000, width: 300, height: 500) : frame
        let view = controller.debugAttachBoard(frame: rect, display: 1)
        let axis: ScreenGuide.Axis = portrait ? .horizontal : .vertical
        let guide = try #require(controller.addGuide(on: 1, axis: axis, position: 430))
        #expect(controller.handle(try key("o"), onDisplay: 1))
        #expect(view.guides.first?.axis == axis.toggled)
        #expect(view.guides.first?.position == 300)
        controller.flipGuide(guide.id, on: 1, around: CGPoint(x: 90.3, y: 70.7), bounds: view.bounds, backingScale: 2)
        #expect(view.guides.first?.axis == axis)
        #expect(view.guides.first?.position == (portrait ? 70.5 : 90.5))
    }
    #endif
}
