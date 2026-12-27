import AppKit

/// A press made while a frozen overlay still lets the pointer through, followed by mouse monitors (which need
/// no permission) until the overlay takes input and the selection starts from it. A press stays with the window
/// it landed on until it is released, so a held one is followed here to its end.
@MainActor
final class StartupPress {
    /// Hears the mouse in global points; true keeps the event from OhMyShot's own window under it.
    typealias Handler = @MainActor (NSEvent.EventType, CGPoint, NSEvent.ModifierFlags) -> Bool
    /// Starts listening, and returns what stops it.
    typealias Source = @MainActor (@escaping Handler) -> @MainActor () -> Void

    /// Where the button went down; nil while no press is held or waiting.
    var start: CGPoint?
    /// Where the pointer was last, and the keys held then.
    var end = CGPoint.zero
    var modifiers: NSEvent.ModifierFlags = []
    /// Command was held at some point of the drag, which places the selection's edges freely for the rest of it.
    var isPlacedFreely = false
    var isReleased = false
    var stop: @MainActor () -> Void = {}

    /// Events for OhMyShot's own windows come to the local monitor, which can keep them from the window;
    /// the global one only watches what goes to other apps.
    static let monitors: Source = { handler in
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
        let heard: @MainActor (NSEvent) -> Bool = { event in
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            return handler(event.type, point, event.modifierFlags)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in heard(event) ? nil : event }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in _ = heard(event) }
        return {
            if let local { NSEvent.removeMonitor(local) }
            if let global { NSEvent.removeMonitor(global) }
        }
    }
}
