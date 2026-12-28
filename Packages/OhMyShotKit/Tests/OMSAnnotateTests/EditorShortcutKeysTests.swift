import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

/// The editor answers the keys Settings › Shortcuts gives it and names them wherever it shows a key: the tools' tags and
/// the rail's menu, in place as in the window, the eyedropper's and the sizes' tags, and Copy and Save. Nothing is shown.
@MainActor
struct EditorShortcutKeysTests {
    private let scratch = ScratchDefaults()

    private func space(_ type: NSEvent.EventType = .keyDown, repeating: Bool = false, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeating, keyCode: 49
        ))
    }

    /// A trackpad's scroll of `delta` points; `gliding`, the glide a flick goes on with once the fingers are off.
    private func scroll(by delta: Int32, gliding: Bool = false) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
        if gliding { event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(CGMomentumScrollPhase.continuous.rawValue)) }
        return try #require(NSEvent(cgEvent: event))
    }

    /// Presses the pointer on `canvas` at `start`, in its window's points, moves it to `end` unless that is where it is,
    /// and lets go there.
    private func drag(_ canvas: AnnotationCanvasView, in window: NSWindow, from start: CGPoint, to end: CGPoint) throws {
        canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: start, in: window))
        if end != start { canvas.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window)) }
        canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: window))
    }

    private func makeInPlaceEditor(
        shortcuts: EditorShortcuts, configureToolbar: Bool = false,
        copy: @escaping () -> Void = {}, cancel: @escaping () -> Void = {}
    ) throws -> (InPlaceAnnotationView, NSWindow) {
        let context = try #require(CGContext(
            data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let annotator = InPlaceAnnotationView(
            frame: try #require(context.makeImage()), scale: 2, size: CGSize(width: 400, height: 300),
            selection: CGRect(x: 80, y: 40, width: 200, height: 150),
            actions: .init(copy: { _ in copy() }, save: { _ in }, openInEditor: { _ in }, cancel: cancel),
            toolPreferences: EditorToolPreferences(defaults: scratch.make())
        )
        annotator.canvas.shortcuts = shortcuts
        if configureToolbar { annotator.toolbar.shortcuts = shortcuts }
        let window = mountInPlace(annotator)
        annotator.begin()
        return (annotator, window)
    }

    /// The tags of the chips under `view`, by the name each chip is read by.
    private func tags(_ view: NSView) -> [String: String] {
        func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
        return Dictionary(walk(view).compactMap { view in
            guard view is RailChip || view is CapsuleChip, let label = view.accessibilityLabel() else { return nil }
            return (label, view.toolTip ?? "")
        }, uniquingKeysWith: { first, _ in first })
    }

    private var rightClick: NSEvent {
        get throws {
            try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
    }

    /// The single way from a key to a tool, which every surface picking tools by the editor's keys goes through.
    @Test func oneLookupTurnsAKeyIntoATool() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        #expect(AnnotationTool.allCases.allSatisfy { $0.shortcut.rawValue == $0.rawValue && $0.shortcut.tool == $0 })
        #expect(EditorShortcut.allCases.filter(\.isTool).compactMap(\.tool) == AnnotationTool.allCases)
        #expect(EditorShortcut.allCases.filter { !$0.isTool }.allSatisfy { $0.tool == nil })
        #expect(try AnnotationTool.picked(by: key("m"), in: shortcuts) == .highlightBox)
        #expect(try AnnotationTool.picked(by: key("i"), in: shortcuts) == nil)
        shortcuts.setKey(EditorKey("x"), for: .highlightBox)
        #expect(try AnnotationTool.picked(by: key("x"), in: shortcuts) == .highlightBox)
        #expect(try AnnotationTool.picked(by: key("m"), in: shortcuts) == nil)
    }

    @Test func theCanvasAnswersTheKeysSettingsGive() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey("e"), for: .ellipse)
        shortcuts.setKey(EditorKey("r"), for: .arrow)
        shortcuts.setKey(EditorKey("k", modifiers: .control), for: .pen)
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), shortcuts: shortcuts)
        defer { window.close() }
        canvas.keyDown(with: try key("e", keyCode: 14))
        #expect(session.tool == .ellipse)
        canvas.keyDown(with: try key("r", keyCode: 15))
        #expect(session.tool == .arrow)
        // O and A must each leave an unrelated tool in hand.
        session.tool = .select
        canvas.keyDown(with: try key("o", keyCode: 31))
        #expect(session.tool == .select)
        canvas.keyDown(with: try key("a", keyCode: 0))
        #expect(session.tool == .select)
        canvas.keyDown(with: try key("k", keyCode: 40, modifiers: .control))
        #expect(session.tool == .pen)
        // A tool's key with ⌃ pressed through the window's key equivalents too.
        session.tool = .select
        #expect(try canvas.performKeyEquivalent(with: key("k", keyCode: 40, modifiers: .control)))
        #expect(session.tool == .pen)

        shortcuts.setKey(EditorKey("j"), for: .pickColor)
        session.tool = .arrow
        canvas.keyDown(with: try key("i", keyCode: 34))
        #expect(!canvas.isPickingColor)
        canvas.keyDown(with: try key("j", keyCode: 38))
        #expect(canvas.isPickingColor)
        canvas.keyDown(with: try key("j", keyCode: 38))
        #expect(!canvas.isPickingColor)

        shortcuts.setKey(EditorKey("-"), for: .smaller)
        shortcuts.setKey(EditorKey("="), for: .larger)
        let sizes = StyleCapsule.sizes(for: .arrow)
        let start = try #require(sizes.firstIndex(of: StyleCapsule.nearest(session.settings(for: .arrow).lineWidth, in: sizes)))
        canvas.keyDown(with: try key("=", keyCode: 24))
        #expect(session.settings(for: .arrow).lineWidth == sizes[start + 1])
        canvas.keyDown(with: try key("[", keyCode: 33))
        #expect(session.settings(for: .arrow).lineWidth == sizes[start + 1])
        canvas.keyDown(with: try key("-", keyCode: 27))
        #expect(session.settings(for: .arrow).lineWidth == sizes[start])
    }

    /// Copy and Save keep ⌘C and ⌘S until they are given other keys, answered by the canvas ahead of the menu bar, a
    /// single key among them; the menu bar's own ⌘C is left to it.
    @Test func copyAndSaveAnswerTheirKeys() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        let (canvas, _, window) = try makeEditorCanvas(defaults: scratch.make(), shortcuts: shortcuts)
        defer { window.close() }
        var copies = 0, saves = 0
        canvas.onCopy = { copies += 1 }
        canvas.onSave = { saves += 1 }
        #expect(try canvas.performKeyEquivalent(with: key("c", keyCode: 8, modifiers: .command)))
        #expect(try canvas.performKeyEquivalent(with: key("s", keyCode: 1, modifiers: .command)))
        #expect(copies == 1 && saves == 1)

        shortcuts.setKey(EditorKey("j", modifiers: [.control, .command]), for: .copy)
        shortcuts.setKey(EditorKey("w"), for: .save)
        #expect(try !canvas.performKeyEquivalent(with: key("c", keyCode: 8, modifiers: .command)))
        #expect(try canvas.performKeyEquivalent(with: key("j", keyCode: 38, modifiers: [.control, .command])))
        canvas.keyDown(with: try key("w", keyCode: 13))
        #expect(copies == 2 && saves == 2)
    }

    /// In place the tools it offers answer their keys as in the window, a picture tool's key picks nothing there, and
    /// Copy's key copies and finishes.
    @Test func inPlaceTheKeysAreTheSame() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey("e"), for: .pen)
        shortcuts.setKey(EditorKey("y"), for: .crop)
        shortcuts.setKey(EditorKey("j", modifiers: [.control, .command]), for: .copy)
        var copies = 0
        let (annotator, window) = try makeInPlaceEditor(shortcuts: shortcuts, configureToolbar: true, copy: { copies += 1 })
        defer { window.close() }
        annotator.canvas.keyDown(with: try key("e", keyCode: 14))
        #expect(annotator.session.tool == .pen)
        annotator.canvas.keyDown(with: try key("y", keyCode: 16))
        #expect(annotator.session.tool == .pen)
        #expect(tags(annotator.toolbar)["Pen"] == "Pen (E)")
        #expect(try !window.performKeyEquivalent(with: key("c", keyCode: 8, modifiers: .command)))
        #expect(try window.performKeyEquivalent(with: key("j", keyCode: 38, modifiers: [.control, .command])))
        #expect(copies == 1)
    }

    @Test(arguments: [false, true])
    func legacyBackgroundShortcutHasOneOwnerAndPreservesTheWindowBinding(hasPreset: Bool) throws {
        let defaults = scratch.make()
        let action = EditorKey("b", modifiers: [.shift, .command])
        EditorShortcuts(defaults: defaults).setKey(action, for: .pen)
        let shortcuts = EditorShortcuts(defaults: defaults)
        let event = try key("B", keyCode: 11, modifiers: [.command, .shift, .capsLock])
        let (canvas, session, editor) = try makeEditorCanvas(defaults: defaults, shortcuts: shortcuts)
        defer { editor.close() }
        #expect(editor.performKeyEquivalent(with: event) && session.tool == .pen)
        let overlay = InPlaceAnnotationView(
            frame: try whiteCapture(), scale: 1, size: CGSize(width: 400, height: 200),
            selection: CGRect(x: 40, y: 10, width: 200, height: 50),
            actions: .init(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {}),
            toolPreferences: EditorToolPreferences(defaults: scratch.make()),
            areaBackground: hasPreset ? BackdropPresets.roundedShadow : nil
        )
        overlay.toolbar.shortcuts = shortcuts
        overlay.canvas.shortcuts = shortcuts
        let window = mountInPlace(overlay)
        defer { window.close() }
        overlay.begin()
        #expect(tags(overlay.toolbar)["Pen"] == (hasPreset ? "Pen" : "Pen (⇧⌘B)"))
        #expect(window.performKeyEquivalent(with: event))
        #expect(overlay.toolbar.appliesBackground == !hasPreset)
        #expect(overlay.session.tool == (hasPreset ? .select : .pen))
        #expect(shortcuts.key(for: .pen) == action)
        // Neither the legacy binding nor the background toggle interrupts typing in either editor.
        for view in [canvas, overlay.canvas] {
            view.session.tool = .text
            view.placeText(at: CGPoint(x: 100, y: 40), settings: view.session.settings(for: .text))
            try #require(view.isEditingText)
            _ = view.window?.performKeyEquivalent(with: event)
            #expect(view.isEditingText && view.session.tool == .text)
            view.endEditing()
        }
        #expect(overlay.toolbar.appliesBackground == !hasPreset)
    }

    /// Space given to an action does it once Space is pressed and let go, once, never on its repeats while it is held.
    /// Held for a drag it still pans the picture, and letting go then does nothing; nor after a click without a move,
    /// another key, a modifier, or the window losing the keys while it was held, nor when it was down before the canvas had
    /// the keys. Given nothing, Space only pans, as it always did; ⌃Space is a key of its own, done as it is pressed.
    @Test func spaceDoesItsActionWhenTappedAndStillPansWhenHeld() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .arrow, shortcuts: shortcuts)
        defer { window.close() }
        var copies = 0
        canvas.onCopy = { copies += 1 }
        canvas.zoomIn()

        var focus = try #require(canvas.viewportFocus)
        canvas.keyDown(with: try space())
        try drag(canvas, in: window, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 150, y: 80))
        canvas.keyUp(with: try space(.keyUp))
        #expect(try #require(canvas.viewportFocus).x > focus.x)
        canvas.keyDown(with: try space())
        canvas.keyUp(with: try space(.keyUp))
        #expect(copies == 0 && session.document.items.isEmpty)

        shortcuts.setKey(EditorKey(" "), for: .copy)
        canvas.keyDown(with: try space())
        canvas.keyDown(with: try space(repeating: true))
        canvas.keyDown(with: try space(repeating: true))
        #expect(canvas.isSpaceHeld && copies == 0)
        canvas.keyUp(with: try space(.keyUp))
        #expect(copies == 1 && !canvas.isSpaceHeld)

        focus = try #require(canvas.viewportFocus)
        canvas.keyDown(with: try space())
        try drag(canvas, in: window, from: CGPoint(x: 150, y: 80), to: CGPoint(x: 200, y: 100))
        canvas.keyUp(with: try space(.keyUp))
        #expect(try #require(canvas.viewportFocus).x < focus.x)
        canvas.keyDown(with: try space())
        try drag(canvas, in: window, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 200, y: 100))
        canvas.keyUp(with: try space(.keyUp))
        #expect(copies == 1 && session.document.items.isEmpty)

        canvas.keyDown(with: try space())
        canvas.keyDown(with: try key("\u{1b}", keyCode: 53))
        canvas.keyUp(with: try space(.keyUp))
        canvas.keyDown(with: try space())
        canvas.flagsChanged(with: try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56
        )))
        canvas.keyUp(with: try space(.keyUp))
        canvas.keyDown(with: try space())
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        canvas.keyUp(with: try space(.keyUp))
        canvas.keyDown(with: try space(repeating: true))
        canvas.keyUp(with: try space(.keyUp))
        #expect(copies == 1)

        canvas.keyDown(with: try space(modifiers: .control))
        canvas.keyUp(with: try space(.keyUp, modifiers: .control))
        #expect(copies == 1)
        shortcuts.setKey(EditorKey(" ", modifiers: .control), for: .pen)
        shortcuts.setKey(EditorKey(" ", modifiers: .command), for: .save)
        var saves = 0
        canvas.onSave = { saves += 1 }
        #expect(try canvas.performKeyEquivalent(with: space(modifiers: .control)))
        #expect(try canvas.performKeyEquivalent(with: space(modifiers: .command)))
        #expect(session.tool == .pen && saves == 1 && copies == 1)
    }

    /// A scroll while Space is held, which here pans the zoomed-in picture, drops its tap as a drag does; a scroll still
    /// gliding from before Space was pressed doesn't.
    @Test func aScrollWhileSpaceIsHeldDropsItsTap() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey(" "), for: .copy)
        let (canvas, _, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .arrow, shortcuts: shortcuts)
        defer { window.close() }
        var copies = 0
        canvas.onCopy = { copies += 1 }
        canvas.zoomIn()

        let focus = try #require(canvas.viewportFocus)
        canvas.keyDown(with: try space())
        canvas.scrollWheel(with: try scroll(by: 30))
        canvas.keyUp(with: try space(.keyUp))
        #expect(try #require(canvas.viewportFocus) != focus)
        #expect(copies == 0)

        canvas.keyDown(with: try space())
        canvas.scrollWheel(with: try scroll(by: 30, gliding: true))
        canvas.keyUp(with: try space(.keyUp))
        #expect(copies == 1)
    }

    /// While text is typed, Space types, whatever it is given to.
    @Test func whileTextIsTypedSpaceTypes() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey(" "), for: .copy)
        let (canvas, _, window) = try makeEditorCanvas(defaults: scratch.make(), tool: .text, shortcuts: shortcuts)
        defer { window.close() }
        var copies = 0
        canvas.onCopy = { copies += 1 }
        try drag(canvas, in: window, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100))
        let field = try #require(window.firstResponder as? NSTextView)
        #expect(canvas.isEditingText)
        field.keyDown(with: try space())
        field.keyUp(with: try space(.keyUp))
        #expect(field.string == " " && copies == 0)
    }

    /// In place a tap of Space given to Copy copies and finishes, never on its repeats; held for a drag inside the
    /// selection it moves the selection, and letting go then copies nothing.
    @Test func inPlaceSpaceDoesItsActionWhenTappedAndStillMovesTheSelectionWhenHeld() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey(" "), for: .copy)
        var copies = 0
        let (annotator, window) = try makeInPlaceEditor(shortcuts: shortcuts, copy: { copies += 1 })
        defer { window.close() }

        let selection = annotator.selectionRect
        annotator.canvas.keyDown(with: try space())
        try annotator.dragInPlace(from: CGPoint(x: 150, y: 80), to: CGPoint(x: 170, y: 90))
        annotator.canvas.keyUp(with: try space(.keyUp))
        #expect(annotator.selectionRect == selection.offsetBy(dx: 20, dy: 10))
        #expect(copies == 0)

        annotator.canvas.keyDown(with: try space())
        annotator.canvas.keyDown(with: try space(repeating: true))
        #expect(copies == 0)
        annotator.canvas.keyUp(with: try space(.keyUp))
        #expect(copies == 1)
    }

    /// In place, Space given an action is a key like any other for Escape's warning: Escape, a tap of Space that changes
    /// nothing, and Escape again warns again rather than throwing the marks away.
    @Test func inPlaceSpaceTakesBackEscapesWarning() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey(" "), for: .smaller)
        var cancelled = false
        let (annotator, window) = try makeInPlaceEditor(shortcuts: shortcuts, cancel: { cancelled = true })
        defer { window.close() }
        annotator.session.tool = .select
        annotator.commitRectangle(CGRect(x: 250, y: 140, width: 30, height: 30))

        let escape = try key("\u{1b}", keyCode: 53)
        annotator.canvas.keyDown(with: escape)
        annotator.canvas.keyDown(with: try space())
        annotator.canvas.keyUp(with: try space(.keyUp))
        annotator.canvas.keyDown(with: escape)
        #expect(!cancelled && annotator.session.document.items.count == 1)
        annotator.canvas.keyDown(with: escape)
        #expect(cancelled)
    }

    @Test func theRailNamesTheKeysInItsTagsAndMenu() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        let rail = ToolRail()
        rail.shortcuts = shortcuts
        #expect(tags(rail)["Arrow"] == "Arrow (A)\nDouble-click to keep it in hand.")
        #expect(tags(rail)["Text"] == "Text (T)\nDouble-click to keep it in hand.")
        shortcuts.setKey(EditorKey("k", modifiers: .control), for: .arrow)
        shortcuts.setKey(nil, for: .text)
        shortcuts.setKey(EditorKey("-"), for: .smaller)
        #expect(tags(rail)["Arrow"] == "Arrow (⌃K)\nDouble-click to keep it in hand.")
        #expect(tags(rail)["Text"] == "Text\nDouble-click to keep it in hand.")
        let menu = try #require(try rail.menu(for: rightClick))
        let titled = Dictionary(menu.items.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
        #expect(titled["Arrow"]?.keyEquivalent == "k" && titled["Arrow"]?.keyEquivalentModifierMask == .control)
        #expect(titled["Text"]?.keyEquivalent == "")
        #expect(titled["Rectangle"]?.keyEquivalent == "r" && titled["Rectangle"]?.keyEquivalentModifierMask == [])
        #expect(titled["Smaller"]?.keyEquivalent == "-" && titled["Larger"]?.keyEquivalent == "]")
    }

    @Test func theToolbarAndCapsuleNameTheKeysInUse() throws {
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        let toolbar = InPlaceToolbar()
        toolbar.shortcuts = shortcuts
        #expect(tags(toolbar)["Save"] == "Save to the export folder (⌘S)")
        shortcuts.setKey(EditorKey("s", modifiers: .control), for: .save)
        #expect(tags(toolbar)["Save"] == "Save to the export folder (⌃S)")
        shortcuts.setKey(nil, for: .save)
        #expect(tags(toolbar)["Save"] == "Save to the export folder")

        let capsule = StyleCapsule()
        capsule.savedColors = SavedColors(defaults: scratch.make())
        capsule.shortcuts = shortcuts
        capsule.onPickCanvasColor = {}
        shortcuts.setKey(EditorKey("j"), for: .pickColor)
        shortcuts.setKey(nil, for: .larger)
        capsule.show(kind: .arrow, settings: .defaults(for: .arrow), hasSelection: false)
        let shown = tags(capsule)
        #expect(shown["Pick Color from Canvas (J)"] == "Pick Color from Canvas (J)")
        #expect(shown["4 points"] == "4 pt\n[ goes a size down.")
        shortcuts.setKey(nil, for: .smaller)
        shortcuts.setKey(nil, for: .pickColor)
        capsule.show(kind: .arrow, settings: .defaults(for: .arrow), hasSelection: false)
        #expect(tags(capsule)["4 points"] == "4 pt")
        #expect(tags(capsule)["Pick Color from Canvas"] == "Pick Color from Canvas")
        #expect(StyleCapsule.sizeKeys(smaller: nil, larger: EditorKey("=")) == "= goes a size up.")
    }

    @Test func theWindowsCopyAndSaveNameTheirKeys() {
        #expect(EditorView.copyActionHelp(copyKey: EditorKey("c", modifiers: [.shift, .command]))
            == "Copy the edited capture and close this window (Return). Press ⇧⌘C to copy without closing.")
        #expect(EditorView.copyActionHelp(copyKey: nil) == "Copy the edited capture and close this window (Return).")
        #expect(EditorView.copyWithoutClosingTitle(copyKey: EditorKey("x")) == "Copy Without Closing (X)")
        #expect(EditorView.copyWithoutClosingTitle(copyKey: nil) == "Copy Without Closing")
        #expect(EditorView.saveActionHelp(saveKey: EditorShortcut.save.defaultKey) == "Save a Copy (⌘S)")
        #expect(EditorView.saveActionHelp(saveKey: nil) == "Save a Copy")
        #expect(EditorView.exportActionHelp(saveKey: EditorKey("j", modifiers: .control)) == "Export Image (⌃J)")
        #expect(EditorView.exportActionHelp(saveKey: nil) == "Export Image")
    }
}
