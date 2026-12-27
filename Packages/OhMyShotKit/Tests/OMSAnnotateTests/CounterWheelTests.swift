import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import OMSAnnotate

/// The wheel over a selected counter steps its number, one undo step a gesture. Nothing is shown.
@MainActor
struct CounterWheelTests {
    private let scratch = ScratchDefaults()

    /// A mouse wheel's notch (`lines`, no phases) over `point` in the capture's pixels.
    private func notch(_ lines: Int32, at point: CGPoint, on canvas: AnnotationCanvasView, command: Bool = false) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
        let screen = try #require(canvas.window).convertPoint(toScreen: canvas.testWindowPoint(forDocument: point))
        let height = NSScreen.screens.first?.frame.height ?? 0
        event.location = CGPoint(x: screen.x, y: height - screen.y)
        if command { event.flags = .maskCommand }
        return try #require(NSEvent(cgEvent: event))
    }

    private func value(of id: Annotation.ID, in session: AnnotationSession) -> Int? {
        guard case .counter(let counter) = session.document.item(id)?.shape else { return nil }
        return counter.value
    }

    @Test func notchesOverASelectedCounterStepItsNumberAsOneUndoStep() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make())
        defer { window.close() }
        session.undoManager.groupsByEvent = false
        let center = CGPoint(x: 200, y: 100)
        let mark = Annotation(shape: .counter(Counter(center: center, value: 5)), style: Style())
        step(session) {
            var document = session.document
            document.items = [mark]
            session.commit(document, actionName: "Add")
        }

        // Not selected: the wheel leaves it alone.
        canvas.scrollWheel(with: try notch(1, at: center, on: canvas))
        #expect(value(of: mark.id, in: session) == 5)

        session.select([mark.id])
        let first = try notch(1, at: center, on: canvas)
        let travel = first.isDirectionInvertedFromDevice ? -first.scrollingDeltaY : first.scrollingDeltaY
        let direction = travel > 0 ? 1 : -1
        let stepped = 5 + 3 * direction

        // Opening an empty undo group by hand would hide the previous event's action name.
        // Let UndoManager group each event itself in a private mode with a dormant timer to keep it runnable.
        let mode = RunLoop.Mode("CounterWheelTests")
        let timer = Timer(fire: .distantFuture, interval: 0, repeats: false) { _ in }
        defer { timer.invalidate() }
        RunLoop.current.add(timer, forMode: mode)
        session.undoManager.runLoopModes = [mode]
        session.undoManager.groupsByEvent = true
        func scroll(_ event: NSEvent) throws {
            canvas.scrollWheel(with: event)
            RunLoop.current.run(mode: mode, before: .distantPast)
            try #require(session.undoManager.groupingLevel == 0)
        }

        try scroll(first)
        try scroll(notch(1, at: center, on: canvas))
        try scroll(notch(1, at: center, on: canvas))
        #expect(value(of: mark.id, in: session) == stepped)
        #expect(session.undoManager.undoActionName == "Renumber Counter")

        // Command zooms and ends the gesture. The next notch must undo separately.
        let zoom = canvas.zoom
        try scroll(notch(1, at: center, on: canvas, command: true))
        #expect(canvas.zoom != zoom && value(of: mark.id, in: session) == stepped)
        try scroll(notch(1, at: center, on: canvas))
        #expect(value(of: mark.id, in: session) == stepped + direction)
        canvas.undo(nil)
        #expect(value(of: mark.id, in: session) == stepped)
        canvas.undo(nil)
        #expect(value(of: mark.id, in: session) == 5)
        #expect(session.document.items.count == 1)
        canvas.redo(nil)
        #expect(value(of: mark.id, in: session) == stepped)
        canvas.redo(nil)
        #expect(value(of: mark.id, in: session) == stepped + direction)
    }

    /// Another change between notches (a color chosen in the capsule) is its own undo step: the notches after it start
    /// another, so each Undo puts back exactly what it should.
    @Test func aChangeBetweenNotchesKeepsTheUndoStepsInOrder() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make())
        defer { window.close() }
        session.undoManager.groupsByEvent = false
        let center = CGPoint(x: 200, y: 100)
        let mark = Annotation(shape: .counter(Counter(center: center, value: 5)), style: Style(color: .red))
        step(session) {
            var document = session.document
            document.items = [mark]
            session.commit(document, actionName: "Add")
        }
        session.select([mark.id])
        let probe = try notch(1, at: center, on: canvas)
        let direction = (probe.isDirectionInvertedFromDevice ? -probe.scrollingDeltaY : probe.scrollingDeltaY) > 0 ? 1 : -1
        func color() -> RGBA? { session.document.item(mark.id)?.style.color }

        step(session) { canvas.scrollWheel(with: probe) }
        step(session) {
            var document = session.document
            document.items[0].style.color = .blue
            session.commit(document, actionName: "Color")
        }
        try step(session) { canvas.scrollWheel(with: try notch(1, at: center, on: canvas)) }
        #expect(value(of: mark.id, in: session) == 5 + 2 * direction && color() == .blue)

        canvas.undo(nil)
        #expect(value(of: mark.id, in: session) == 5 + direction && color() == .blue)
        canvas.undo(nil)
        #expect(value(of: mark.id, in: session) == 5 + direction && color() == .red)
        canvas.undo(nil)
        #expect(value(of: mark.id, in: session) == 5 && color() == .red)
        canvas.redo(nil)
        #expect(value(of: mark.id, in: session) == 5 + direction && color() == .red)
    }

    @Test func aCounterNeverStepsBelowTheFirst() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make())
        defer { window.close() }
        let center = CGPoint(x: 200, y: 100)
        let mark = Annotation(shape: .counter(Counter(center: center, value: 2)), style: Style())
        var document = session.document
        document.items = [mark]
        session.commit(document, actionName: "Add")
        session.select([mark.id])
        let probe = try notch(1, at: center, on: canvas)
        let up: Int32 = (probe.isDirectionInvertedFromDevice ? -probe.scrollingDeltaY : probe.scrollingDeltaY) > 0 ? 1 : -1
        for _ in 0..<4 { canvas.scrollWheel(with: try notch(-up, at: center, on: canvas)) }
        #expect(value(of: mark.id, in: session) == 1)
    }

    @Test func liftingAfterACounterFlickConsumesOnlyThatGesturesMomentum() throws {
        let (canvas, session, window) = try makeEditorCanvas(defaults: scratch.make())
        defer { window.close() }
        let center = CGPoint(x: 200, y: 100)
        let away = CGPoint(x: 130, y: 70)
        let counter = Annotation(shape: .counter(Counter(center: center, value: 5)), style: Style())
        var document = session.document
        document.items = [counter]
        session.commit(document, selecting: [counter.id], actionName: "Add")
        canvas.zoomIn()
        let start = try #require(canvas.viewportFocus)
        func scroll(_ delta: Int32, at point: CGPoint, phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase? = nil) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            let screen = window.convertPoint(toScreen: canvas.testWindowPoint(forDocument: point))
            event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum?.rawValue ?? 0))
            canvas.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        try scroll(24, at: center, phase: .changed)
        let stepped = try #require(value(of: counter.id, in: session))
        #expect(abs(stepped - 5) == 2)
        try scroll(0, at: center, phase: .ended)
        try scroll(18, at: center, momentum: .begin)
        try scroll(12, at: away, momentum: .continuous)
        try scroll(0, at: away, momentum: .end)
        #expect(canvas.viewportFocus == start && value(of: counter.id, in: session) == stepped)
        try scroll(12, at: away, phase: .began)
        #expect(canvas.viewportFocus != start)

        let afterPan = canvas.viewportFocus
        try scroll(12, at: center, phase: .changed)
        try scroll(0, at: center, phase: .cancelled)
        try scroll(12, at: away, momentum: .begin)
        #expect(canvas.viewportFocus != afterPan)
    }
}
