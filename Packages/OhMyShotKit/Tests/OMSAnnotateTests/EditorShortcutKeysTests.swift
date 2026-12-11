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

    private func makeCanvas(tool: AnnotationTool? = .select, shortcuts: EditorShortcuts) throws -> (AnnotationCanvasView, AnnotationSession, NSWindow) {
        let context = try #require(CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let session = AnnotationSession(image: try #require(context.makeImage()), scale: 1, tool: tool, defaults: scratch.make())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let canvas = AnnotationCanvasView(session: session)
        canvas.shortcuts = shortcuts
        canvas.contentInsets = NSEdgeInsetsZero
        canvas.frame = try #require(window.contentView).bounds
        window.contentView?.addSubview(canvas)
        window.makeFirstResponder(canvas)
        canvas.layoutSubtreeIfNeeded()
        return (canvas, session, window)
    }

    private func key(_ characters: String, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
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
        let (canvas, session, window) = try makeCanvas(shortcuts: shortcuts)
        defer { window.close() }
        canvas.keyDown(with: try key("e", keyCode: 14))
        #expect(session.tool == .ellipse)
        canvas.keyDown(with: try key("r", keyCode: 15))
        #expect(session.tool == .arrow)
        // Their old keys pick nothing now: O was the Ellipse's, and R, given to the Arrow, was taken from the Rectangle.
        canvas.keyDown(with: try key("o", keyCode: 31))
        canvas.keyDown(with: try key("a", keyCode: 0))
        #expect(session.tool == .arrow)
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
        let (canvas, _, window) = try makeCanvas(shortcuts: shortcuts)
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
        let context = try #require(CGContext(
            data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        var copies = 0
        let annotator = InPlaceAnnotationView(
            frame: try #require(context.makeImage()), scale: 2, size: CGSize(width: 400, height: 300),
            selection: CGRect(x: 80, y: 40, width: 200, height: 150), actions: .init(copy: { _ in copies += 1 }, save: { _ in }, openInEditor: { _ in }, cancel: {})
        )
        annotator.canvas.shortcuts = shortcuts
        annotator.toolbar.shortcuts = shortcuts
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = annotator
        defer { window.close() }
        annotator.layoutSubtreeIfNeeded()
        annotator.begin()
        annotator.canvas.keyDown(with: try key("e", keyCode: 14))
        #expect(annotator.session.tool == .pen)
        annotator.canvas.keyDown(with: try key("y", keyCode: 16))
        #expect(annotator.session.tool == .pen)
        #expect(tags(annotator.toolbar)["Pen"] == "Pen (E)")
        #expect(try !window.performKeyEquivalent(with: key("c", keyCode: 8, modifiers: .command)))
        #expect(try window.performKeyEquivalent(with: key("j", keyCode: 38, modifiers: [.control, .command])))
        #expect(copies == 1)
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
    }
}
