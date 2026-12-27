import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

func whiteCapture(width: Int = 400, height: Int = 200) throws -> CGImage {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

/// Hit testing and accessibility frames need a window. Leave it unshown and default to one point per capture pixel.
@MainActor
func mountCanvas(
    _ session: AnnotationSession, size: CGSize? = nil, shortcuts: EditorShortcuts? = nil, focus: Bool = false
) -> (canvas: AnnotationCanvasView, window: NSWindow) {
    let frame = CGRect(origin: .zero, size: size ?? CGSize(width: session.base.width, height: session.base.height))
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let canvas = AnnotationCanvasView(session: session)
    if let shortcuts { canvas.shortcuts = shortcuts }
    canvas.contentInsets = NSEdgeInsetsZero
    canvas.frame = frame
    window.contentView?.addSubview(canvas)
    #expect(canvas.window === window)
    if focus { #expect(window.makeFirstResponder(canvas)) }
    canvas.layoutSubtreeIfNeeded()
    return (canvas, window)
}

@MainActor
func makeEditorCanvas(
    defaults: UserDefaults, tool: AnnotationTool = .select, shortcuts: EditorShortcuts? = nil
) throws -> (AnnotationCanvasView, AnnotationSession, NSWindow) {
    let session = AnnotationSession(
        image: try whiteCapture(), scale: 1, tool: tool, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults)
    )
    let (canvas, window) = mountCanvas(session, shortcuts: shortcuts ?? EditorShortcuts(defaults: defaults), focus: shortcuts != nil)
    return (canvas, session, window)
}

/// A full window with isolated tool and shortcut preferences. Leave it offscreen.
@MainActor
func makeIsolatedEditor(defaults: UserDefaults, actions: AnnotationEditorWindowController.Actions? = nil) throws -> AnnotationEditorWindowController {
    let session = AnnotationSession(image: makeBase(), scale: 2, defaults: defaults, toolPreferences: EditorToolPreferences(defaults: defaults))
    session.undoManager.groupsByEvent = false
    let file = URL.temporaryDirectory.appending(path: "Editor \(UUID().uuidString).png")
    let controller = AnnotationEditorWindowController(
        session: session, title: "Editor Test", fileURL: file,
        actions: actions ?? .init(keep: { _, _, _ in file }, save: { _ in nil })
    )
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    let canvas = controller.content.canvas
    canvas.shortcuts = EditorShortcuts(defaults: defaults)
    try #require(window.makeFirstResponder(canvas))
    return controller
}

/// Keep begin() separate so a test can install its code finder after layout.
@MainActor
func mountInPlace(_ annotator: InPlaceAnnotationView) -> NSWindow {
    let window = NSWindow(contentRect: annotator.bounds, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = annotator
    annotator.layoutSubtreeIfNeeded()
    return window
}

/// One undo group, as a single event would make it.
@MainActor
func step(_ session: AnnotationSession, _ change: () throws -> Void) rethrows {
    session.undoManager.beginUndoGrouping()
    defer { session.undoManager.endUndoGrouping() }
    try change()
}

@MainActor
func key(_ characters: String, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [], windowNumber: Int = 0) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: windowNumber, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
    ))
}

/// The point is already in the window's coordinates.
@MainActor
func mouseEvent(
    _ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow,
    modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1, timestamp: TimeInterval = 0
) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: modifiers, timestamp: timestamp,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1
    ))
}

extension AnnotationCanvasView {
    func testWindowPoint(forDocument point: CGPoint) -> CGPoint {
        convert(viewPoint(point), to: nil)
    }

    func documentMouse(_ type: NSEvent.EventType, at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let window = try #require(window)
        return try mouseEvent(type, at: testWindowPoint(forDocument: point), in: window, modifiers: modifiers, timestamp: ProcessInfo.processInfo.systemUptime)
    }
}

/// In capture pixels. Supplying an endpoint sends a drag even if it equals the start.
@MainActor
func press(
    _ canvas: AnnotationCanvasView, in window: NSWindow, from start: CGPoint, to end: CGPoint? = nil, modifiers: NSEvent.ModifierFlags = []
) throws {
    func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try mouseEvent(type, at: canvas.testWindowPoint(forDocument: point), in: window, modifiers: modifiers)
    }
    canvas.mouseDown(with: try event(.leftMouseDown, at: start))
    if let end { canvas.mouseDragged(with: try event(.leftMouseDragged, at: end)) }
    canvas.mouseUp(with: try event(.leftMouseUp, at: end ?? start))
}

/// A resize or rotation drag is one undoable gesture.
@MainActor
func drag(
    _ canvas: AnnotationCanvasView, in window: NSWindow, session: AnnotationSession,
    from start: CGPoint, to end: CGPoint, shift: Bool = false
) throws {
    try step(session) { try press(canvas, in: window, from: start, to: end, modifiers: shift ? .shift : []) }
}

@MainActor
func buttons(in view: NSView) -> [NSButton] {
    if let button = view as? NSButton { return [button] }
    let children = (view as? NSStackView)?.arrangedSubviews ?? view.subviews
    return children.flatMap { buttons(in: $0) }
}

@MainActor
func toolbarChip(_ label: String, in view: NSView) throws -> RailChip {
    let chips = buttons(in: view).compactMap { $0 as? RailChip }
    return try #require(chips.first { $0.accessibilityLabel() == label }, "Expected toolbar chip \(label)")
}

extension InPlaceAnnotationView {
    @discardableResult
    func commitRectangle(_ rect: CGRect = CGRect(x: 170, y: 90, width: 20, height: 20), actionName: String = "Add") -> Annotation {
        let mark = Annotation(shape: .rectangle(Box(rect: rect)), style: Style())
        var document = session.document
        document.items = [mark]
        session.commit(document, actionName: actionName)
        return mark
    }

    /// In display points. Route all events to the view hit at mouse down, even when the selection moves.
    func dragInPlace(from start: CGPoint, to end: CGPoint, steps: Int = 8, clickCount: Int = 1) throws {
        try #require(steps > 0)
        let window = try #require(window)
        let target = try #require(hitTest(convert(start, to: superview)))
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try mouseEvent(type, at: convert(point, to: nil), in: window, clickCount: clickCount, timestamp: ProcessInfo.processInfo.systemUptime)
        }
        target.mouseDown(with: try event(.leftMouseDown, at: start))
        for index in 1...steps {
            let fraction = CGFloat(index) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            target.mouseDragged(with: try event(.leftMouseDragged, at: point))
        }
        target.mouseUp(with: try event(.leftMouseUp, at: end))
    }

    func pressKey(_ characters: String, keyCode: UInt16) throws {
        let window = try #require(window)
        let responder = try #require(window.firstResponder)
        responder.keyDown(with: try key(characters, keyCode: keyCode, windowNumber: window.windowNumber))
    }
}
