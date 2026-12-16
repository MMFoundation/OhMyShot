import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

/// Settings › Capture › Mark Up: the tool in-place Mark Up starts with, and tools kept in hand after a mark, in place and
/// in the editor's window, beside the double-click that keeps one. Nothing is shown.
@MainActor
struct ToolsInHandTests {
    private let scratch = ScratchDefaults()

    private func preferences(keeping: Bool = false, startingWith opening: EditorToolPreferences.OpeningTool = .default) -> EditorToolPreferences {
        let preferences = EditorToolPreferences(defaults: scratch.make())
        preferences.keepsToolsInHand = keeping
        preferences.inPlaceOpeningTool = opening
        return preferences
    }

    private func picture(width: Int = 400, height: Int = 200) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func session(tool: AnnotationTool? = .select, defaults: UserDefaults? = nil, _ preferences: EditorToolPreferences) throws -> AnnotationSession {
        AnnotationSession(image: try picture(), scale: 1, tool: tool, defaults: defaults ?? scratch.make(), toolPreferences: preferences)
    }

    /// The session's canvas, 400 × 200 pt at 1×, in a window of its own.
    private func canvas(for session: AnnotationSession) throws -> (AnnotationCanvasView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let canvas = AnnotationCanvasView(session: session)
        canvas.contentInsets = NSEdgeInsetsZero
        canvas.frame = try #require(window.contentView).bounds
        window.contentView?.addSubview(canvas)
        canvas.layoutSubtreeIfNeeded()
        return (canvas, window)
    }

    /// A press, a drag when `end` differs, and a release, at points in the capture's pixels.
    private func press(_ canvas: AnnotationCanvasView, in window: NSWindow, from start: CGPoint, to end: CGPoint? = nil) throws {
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: canvas.windowPoint(forDocument: point), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, at: start))
        if let end { canvas.mouseDragged(with: try event(.leftMouseDragged, at: end)) }
        canvas.mouseUp(with: try event(.leftMouseUp, at: end ?? start))
    }

    private func type(_ text: String, in canvas: AnnotationCanvasView) throws {
        let field = try #require(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func annotator(_ preferences: EditorToolPreferences) throws -> InPlaceAnnotationView {
        InPlaceAnnotationView(
            frame: try picture(width: 800, height: 600), scale: 2, size: CGSize(width: 400, height: 300),
            selection: CGRect(x: 80, y: 40, width: 200, height: 150),
            actions: .init(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: {}), toolPreferences: preferences
        )
    }

    private func walk(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(walk)
    }

    /// The chip a tool has on a rail or a toolbar, by the name VoiceOver reads.
    private func chip(_ tool: AnnotationTool, in view: NSView) throws -> RailChip {
        try #require(walk(view).compactMap { $0 as? RailChip }.first { $0.accessibilityLabel() == tool.name })
    }

    /// The two clicks of a double-click: the first is a click, the second only a double-click.
    private func doubleClick(_ chip: RailChip) {
        chip.performClick(nil)
        chip.onDoubleClick?()
    }

    // MARK: Kept in hand

    @Test func aToolPutDownAfterAMarkStaysInHandWhileSettingsKeepTools() throws {
        let session = try self.session(preferences(keeping: true))
        session.tool = .rectangle
        #expect(session.isToolLocked)
        session.putToolDown()
        #expect(session.tool == .rectangle && session.isToolLocked)
        // Another tool picked up is kept as well; one never put down has nothing to lock.
        session.tool = .text
        #expect(session.isToolLocked)
        session.tool = .pen
        #expect(!session.isToolLocked)
        // Putting the tool down to pick a mark up puts it down whatever Settings say.
        session.tool = .arrow
        session.putToolDownToSelect()
        #expect(session.tool == .select && !session.isToolLocked)

        let unkept = try self.session(preferences())
        unkept.tool = .rectangle
        #expect(!unkept.isToolLocked)
        unkept.putToolDown()
        #expect(unkept.tool == .select)
    }

    /// The tool a session opens with is kept from the start: the one given, or the editor's last.
    @Test func theToolASessionOpensWithIsKeptFromTheStart() throws {
        let preferences = self.preferences(keeping: true)
        #expect(try session(tool: .arrow, preferences).isToolLocked)
        #expect(try !session(tool: .counter, preferences).isToolLocked)
        let defaults = scratch.make()
        defaults.set("ellipse", forKey: "annotation.tool")
        let editor = try session(tool: nil, defaults: defaults, preferences)
        #expect(editor.tool == .ellipse && editor.isToolLocked)
    }

    /// Turned on or off while a session is open, the tool in hand follows at once, and the rail and toolbar hear of it;
    /// another choice changing leaves a double-click's lock alone.
    @Test func turningItOnOrOffChangesTheToolInHand() throws {
        let preferences = self.preferences()
        let session = try self.session(preferences)
        var events: [AnnotationSession.Event] = []
        session.observe { events.append($0) }
        session.tool = .rectangle
        events.removeAll()
        preferences.keepsToolsInHand = true
        #expect(session.isToolLocked && events.contains(.tool))
        preferences.keepsToolsInHand = false
        #expect(!session.isToolLocked)

        session.lockTool(.arrow)
        preferences.inPlaceOpeningTool = .lastUsed
        #expect(session.tool == .arrow && session.isToolLocked)
        session.tool = .pen
        preferences.keepsToolsInHand = true
        #expect(session.tool == .pen && !session.isToolLocked)
    }

    @Test func aKeptToolMakesOneMarkAfterAnother() throws {
        let session = try self.session(preferences(keeping: true))
        let (canvas, window) = try self.canvas(for: session)
        defer { window.close() }
        session.tool = .rectangle
        try press(canvas, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 70))
        try press(canvas, in: window, from: CGPoint(x: 120, y: 20), to: CGPoint(x: 180, y: 70))
        #expect(session.document.items.count == 2)
        #expect(session.tool == .rectangle && session.isToolLocked)
    }

    // MARK: Text

    /// The click that finishes a text kept in hand, by Settings or by a double-click, starts no other; the next does.
    @Test(arguments: [true, false])
    func theClickThatFinishesAKeptTextStartsNoOther(keptBySettings: Bool) throws {
        let session = try self.session(tool: .text, preferences(keeping: keptBySettings))
        if !keptBySettings { session.lockTool(.text) }
        let (canvas, window) = try self.canvas(for: session)
        defer { window.close() }
        try press(canvas, in: window, from: CGPoint(x: 60, y: 60))
        try type("Hello", in: canvas)
        try press(canvas, in: window, from: CGPoint(x: 300, y: 160))
        #expect(!canvas.isEditingText)
        #expect(session.document.items.count == 1)
        #expect(session.tool == .text && session.isToolLocked)
        try press(canvas, in: window, from: CGPoint(x: 300, y: 160))
        defer { canvas.endEditing() }
        #expect(canvas.isEditingText)
        #expect(session.document.items.count == 2)
    }

    /// Nothing written, nothing finished: the click moves the empty text to where it lands, kept in hand or not.
    @Test func aClickAwayFromAnEmptyKeptTextMovesIt() throws {
        let session = try self.session(tool: .text, preferences(keeping: true))
        let (canvas, window) = try self.canvas(for: session)
        defer { window.close() }
        try press(canvas, in: window, from: CGPoint(x: 60, y: 60))
        try press(canvas, in: window, from: CGPoint(x: 300, y: 160))
        defer { canvas.endEditing() }
        #expect(canvas.isEditingText)
        #expect(session.document.items.count == 1)
        #expect(session.tool == .text && session.isToolLocked)
    }

    // MARK: Starting in place

    @Test func markUpStartsWithSelectUntilAnotherToolIsChosen() throws {
        let plain = try annotator(preferences())
        #expect(plain.session.tool == .select && plain.toolbar.selectedTool == .select)

        let rectangle = try annotator(preferences(startingWith: .tool(.rectangle)))
        #expect(rectangle.session.tool == .rectangle && rectangle.toolbar.selectedTool == .rectangle)
        #expect(!rectangle.session.isToolLocked)

        // Kept in hand from the start, its chip saying so.
        let kept = try annotator(preferences(keeping: true, startingWith: .tool(.arrow)))
        #expect(kept.session.tool == .arrow && kept.session.isToolLocked)
        #expect(try chip(.arrow, in: kept.toolbar).accessibilityValue() as? String == "Locked")
    }

    /// Last tool used is the one last in hand in place, picked up or started with; putting it down or choosing Select is
    /// none.
    @Test func lastToolUsedIsTheOneLastInHandInPlace() throws {
        let preferences = self.preferences(startingWith: .lastUsed)
        let first = try annotator(preferences)
        #expect(first.session.tool == .select && preferences.lastInPlaceTool == nil)
        try chip(.pen, in: first.toolbar).performClick(nil)
        #expect(first.session.tool == .pen && preferences.lastInPlaceTool == .pen)
        first.session.tool = .highlightBox
        try chip(.highlightBox, in: first.toolbar).performClick(nil)
        try chip(.select, in: first.toolbar).performClick(nil)
        #expect(first.session.tool == .select && preferences.lastInPlaceTool == .highlightBox)

        let next = try annotator(preferences)
        #expect(next.session.tool == .highlightBox && next.toolbar.selectedTool == .highlightBox)
        // The tool Mark Up starts with is in hand, though no chip picked it up: it is the last one used after.
        preferences.inPlaceOpeningTool = .tool(.pen)
        _ = try annotator(preferences)
        #expect(preferences.lastInPlaceTool == .pen)
        preferences.inPlaceOpeningTool = .lastUsed
        #expect(try annotator(preferences).session.tool == .pen)
        // Only the tools in place offers: none of the editor's, and nothing that isn't a tool.
        #expect(InPlaceAnnotationView.startingTool(self.preferences(startingWith: .tool(.crop))) == .select)
        #expect(InPlaceAnnotationView.startingTool(self.preferences(startingWith: .tool(.copy))) == .select)
    }

    @Test func theToolsToStartWithAreTheToolsTheToolbarOffers() {
        #expect(EditorToolPreferences.OpeningTool.toolGroups == InPlaceToolbar.toolGroups.map { $0.map(\.shortcut) })
    }

    // MARK: Chips

    /// The canvas keeps keyboard focus when a tool or color is clicked. Releasing Space after either
    /// click mustn't copy the picture and finish Mark Up in place.
    @Test func choosingAToolOrColorWhileSpaceIsHeldCancelsTheTap() throws {
        // Mark Up in place saves the pen's color in the process's preferences.
        let savedSettings = UserDefaults.standard.data(forKey: "annotation.toolSettings")
        defer { UserDefaults.standard.set(savedSettings, forKey: "annotation.toolSettings") }

        let shortcuts = EditorShortcuts(defaults: scratch.make())
        shortcuts.setKey(EditorKey(" "), for: .copy)
        let editor = EditorContentView(session: try session(preferences()))
        let inPlace = try annotator(preferences())
        for (view, canvas) in [(editor as NSView, editor.canvas), (inPlace, inPlace.canvas)] {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = view
            defer { window.close() }
            try #require(window.makeFirstResponder(canvas))
            canvas.shortcuts = shortcuts
            var copies = 0
            canvas.onCopy = { copies += 1 }
            func tapSpace(clicking button: NSButton? = nil) throws {
                func space(_ type: NSEvent.EventType) throws -> NSEvent {
                    try #require(NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
                    ))
                }
                canvas.keyDown(with: try space(.keyDown))
                button?.performClick(nil)
                canvas.keyUp(with: try space(.keyUp))
            }

            try tapSpace(clicking: chip(.pen, in: view))
            #expect(canvas.session.tool == .pen)
            #expect(copies == 0)

            let blue = try #require(walk(view).compactMap { $0 as? CapsuleChip }.first {
                $0.accessibilityLabel() == StyleCapsule.colorName(.blue)
            })
            try tapSpace(clicking: blue)
            #expect(canvas.session.currentSettings.color == .blue)
            #expect(copies == 0)

            try tapSpace()
            #expect(copies == 1)
        }
    }

    /// Whatever Settings say, a double-click keeps a tool in hand and a click on its chip takes the lock off; in place a
    /// second click puts it down, and a double-click on a kept tool's chip leaves it unlocked.
    @Test(arguments: [false, true])
    func inPlaceTheChipsLockAndUnlockAsBefore(keeping: Bool) throws {
        let annotator = try self.annotator(preferences(keeping: keeping))
        let rectangle = try chip(.rectangle, in: annotator.toolbar)
        doubleClick(rectangle)
        #expect(annotator.session.tool == .rectangle && annotator.session.isToolLocked)
        #expect(rectangle.accessibilityValue() as? String == "Locked")
        #expect(rectangle.accessibilityCustomActions()?.map(\.name) == ["Unlock Tool"])
        rectangle.performClick(nil)
        #expect(annotator.session.tool == .rectangle && !annotator.session.isToolLocked)
        #expect(rectangle.accessibilityValue() as? String == nil)
        rectangle.performClick(nil)
        #expect(annotator.session.tool == .select)

        // Picked up again it is kept as Settings say; a double-click on it, kept, takes the lock off.
        let arrow = try chip(.arrow, in: annotator.toolbar)
        arrow.performClick(nil)
        #expect(annotator.session.tool == .arrow && annotator.session.isToolLocked == keeping)
        doubleClick(arrow)
        #expect(annotator.session.tool == .arrow && annotator.session.isToolLocked == !keeping)
    }

    @Test func inTheEditorAKeptToolsChipUnlocksItAndADoubleClickKeepsIt() throws {
        let session = try self.session(preferences(keeping: true))
        let content = EditorContentView(session: session)
        let rectangle = try chip(.rectangle, in: content)
        // Picked up kept, and a double-click as it is picked up leaves it kept.
        doubleClick(rectangle)
        #expect(session.tool == .rectangle && session.isToolLocked)
        #expect(rectangle.accessibilityValue() as? String == "Locked")
        // A click on its chip takes the lock off: it goes down after its next mark.
        rectangle.performClick(nil)
        #expect(session.tool == .rectangle && !session.isToolLocked)
        session.putToolDown()
        #expect(session.tool == .select)
        rectangle.performClick(nil)
        #expect(session.isToolLocked)
        // A double-click on the kept tool takes the lock off, as the first click did.
        doubleClick(rectangle)
        #expect(session.tool == .rectangle && !session.isToolLocked)
        // VoiceOver's Lock Tool, with no click before it, locks.
        #expect(rectangle.accessibilityCustomActions()?.first?.name == "Lock Tool")
        _ = rectangle.accessibilityCustomActions()?.first?.handler?()
        #expect(session.isToolLocked)
    }

    /// While tools are kept in hand, no tag offers a double-click to keep one; it follows the setting as it changes.
    @Test func theTagsOfferNoDoubleClickWhileToolsAreKeptInHand() throws {
        let preferences = self.preferences()
        let shortcuts = EditorShortcuts(defaults: scratch.make())
        let rail = ToolRail()
        rail.shortcuts = shortcuts
        rail.toolPreferences = preferences
        let toolbar = InPlaceToolbar()
        toolbar.shortcuts = shortcuts
        toolbar.toolPreferences = preferences
        #expect(try chip(.arrow, in: rail).toolTip == "Arrow (A)\nDouble-click to keep it in hand.")
        #expect(try chip(.text, in: toolbar).toolTip == "Text (T)\nDouble-click to keep it in hand.")
        preferences.keepsToolsInHand = true
        #expect(try chip(.arrow, in: rail).toolTip == "Arrow (A)")
        #expect(try chip(.text, in: toolbar).toolTip == "Text (T)")
        #expect(try chip(.highlighter, in: rail).toolTip == "Highlighter (H)\nSnaps to text. Hold ⌘ to draw freely.")
        preferences.keepsToolsInHand = false
        #expect(try chip(.arrow, in: rail).toolTip == "Arrow (A)\nDouble-click to keep it in hand.")
    }
}
