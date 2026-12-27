import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSAnnotate

@MainActor
struct EditorControlsRegressionTests {
    private let scratch = ScratchDefaults()

    private func editor(_ actions: AnnotationEditorWindowController.Actions) -> AnnotationEditorWindowController {
        let controller = AnnotationEditorWindowController(
            image: makeBase(), scale: 2, document: nil, title: "Test", fileURL: nil, actions: actions
        )
        controller.session.undoManager.groupsByEvent = false
        return controller
    }

    @Test(arguments: [false, true])
    func printAndRecognitionUseThePixelsAndScaleAtInvocation(customPrint: Bool) async {
        var delivered: Set<String> = []
        func received(_ route: String, _ image: CGImage, _ scale: CGFloat, _ title: String) {
            #expect(image.width == 100 && image.height == 50 && scale == 1)
            #expect(title == "Test")
            #expect(delivered.insert(route).inserted)
        }
        var actions = AnnotationEditorWindowController.Actions(keep: { _, _, _ in nil }, save: { _ in nil })
        actions.recognizeText = { received("ocr", $0, $1, $2) }
        if customPrint {
            actions.print = { image, scale, title, _ in received("custom", image, scale, title) }
        }
        actions.tell = { Issue.record(Comment(rawValue: $0)) }
        let controller = editor(actions)
        defer { controller.window?.delegate = nil; controller.close() }
        let session = controller.session
        step(session) { session.apply(.resize(to: CGSize(width: 100, height: 50))) }
        let recognition = controller.recognizeText()
        let printing = controller.printCapture { image, scale, title, _ in received("default", image, scale, title) }

        // The main actor is still occupied here, so the queued renders cannot have completed.
        session.undo()
        #expect(session.document.scale == 2 && session.document.canvas.width == 200)
        await recognition.value
        await printing.value
        #expect(delivered == ["ocr", customPrint ? "custom" : "default"])
    }

    @Test func savePresetIsEnabledOnlyForAnExistingBackgroundAfterMenuValidation() throws {
        let defaults = scratch.make()
        let presets = BackdropPresets(defaults: defaults)
        let session = AnnotationSession(
            image: makeBase(), scale: 1, tool: .select, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults)
        )
        let content = EditorContentView(session: session)
        for backdrop in [nil, Backdrop(), nil] {
            session.setBackdrop(backdrop, actionName: "Test")
            let menu = content.presetsMenu(presets)
            menu.update()
            let save = try #require(menu.items.first { $0.action == NSSelectorFromString("savePreset:") })
            #expect(save.isEnabled == (backdrop != nil))
        }
    }

    @Test func aPannedSelectionKeepsTheCapsuleInsideTheViewAndOffNearbyLines() {
        let size = CGSize(width: 200, height: 38)
        func y(_ selectionY: CGFloat, lines: [CGRect] = [], height: CGFloat = 568) -> CGFloat {
            let mark = CGRect(x: 100, y: selectionY, width: 100, height: 20)
            return EditorContentView.capsuleTop(of: size, at: 100, beside: mark, clearOf: lines, height: height)
        }
        #expect(y(-100) == 8)
        #expect(y(640) == 522)
        #expect(y(-100, lines: [CGRect(x: 100, y: 12, width: 300, height: 20)]) == 38)
        #expect(y(640, lines: [CGRect(x: 100, y: 534, width: 300, height: 20)]) == 490)
        let page = [CGRect(x: 100, y: 0, width: 400, height: 568)]
        #expect(y(640, lines: page) == 522)
        #expect(y(-100, lines: page) == 8)
        #expect(y(0, lines: page, height: 0) == 0)
        #expect(y(0, lines: page, height: 50) == 6)
    }

    @Test func accessibilityLockIgnoresTheMouseClickThatJustUnlockedEitherToolbar() throws {
        let preferences = EditorToolPreferences(defaults: scratch.make())
        preferences.inPlaceOpeningTool = .tool(.rectangle)
        let content = EditorContentView(session: AnnotationSession(
            image: makeBase(), scale: 1, tool: .rectangle, defaults: scratch.make(), toolPreferences: preferences
        ))
        let rail = try #require(content.subviews.compactMap { $0 as? ToolRail }.first)
        let inline = InPlaceAnnotationView(
            frame: try whiteCapture(), scale: 1, size: CGSize(width: 400, height: 200),
            selection: CGRect(x: 10, y: 10, width: 140, height: 80),
            actions: .init(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {}), toolPreferences: preferences
        )
        defer { withExtendedLifetime((content, inline)) {} }
        let hosts: [(AnnotationToolbar, AnnotationSession)] = [(rail, content.session), (inline.toolbar, inline.session)]
        for (host, session) in hosts {
            let chip = try #require(host.toolChips[.rectangle])
            let pen = try #require(host.toolChips[.pen])
            #expect(pen.accessibilityCustomActions()?.isEmpty ?? true)
            session.lockTool(.rectangle)
            chip.performClick(nil)
            #expect(!session.isToolLocked)
            #expect(chip.accessibilityCustomActions()?.first?.handler?() == true)
            #expect(session.tool == .rectangle && session.isToolLocked)
            #expect(chip.accessibilityCustomActions()?.first?.handler?() == true)
            #expect(!session.isToolLocked)
            session.lockTool(.rectangle)
            chip.performClick(nil)
            chip.onDoubleClick?()
            #expect(!session.isToolLocked)
        }
    }

    @Test func toolbarSurfaceChangesKeepChipsDimensionsAndSelection() throws {
        let rail = ToolRail()
        let bar = InPlaceToolbar(offersPin: true, offersUpload: true)
        rail.select(.rectangle, locked: true)
        bar.select(.rectangle, locked: true)
        let hosts: [AnnotationToolbar] = [rail, bar]
        for host in hosts {
            let chip = try #require(host.toolChips[.rectangle])
            let size = host.fittingSize
            host.frame.size = size
            for reduce in [true, false, true] {
                host.updateSurface(reduceTransparency: reduce)
                host.layoutSubtreeIfNeeded()
                let container = try #require(host.subviews.first)
                let expectsGlass = if #available(macOS 26, *) { !reduce } else { false }
                #expect(GlassSurface.isGlass(container) == expectsGlass)
                #expect(host.subviews.count == 1 && chip.isDescendant(of: container))
                #expect(host.fittingSize == size && host.layer?.cornerRadius == 21)
                #expect(chip.state == .on && chip.accessibilityValue() as? String != nil)
            }
        }
    }

    #if DEBUG
    @Test func scriptedZoomOnlyAdvancesForPositiveSteps() throws {
        let controller = editor(.init(keep: { _, _, _ in nil }, save: { _ in nil }))
        defer { controller.window?.delegate = nil; controller.close() }
        let target = controller.supplementalTarget(forAction: #selector(AnnotationCanvasView.undo(_:)), sender: nil)
        let canvas = try #require(target as? AnnotationCanvasView)
        canvas.zoomToActualSize()
        controller.simulateZoomIn(Int.min)
        controller.simulateZoomIn(0)
        #expect(canvas.zoom == 0.5)
        controller.simulateZoomIn(1)
        #expect(canvas.zoom == 0.75)
        controller.simulateZoomIn(Int.max)
        #expect(canvas.zoom == 2)
    }
    #endif
}
