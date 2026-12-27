import AppKit
import CoreGraphics
import OMSMedia

/// Every key pressed in any app while it runs: a listen-only event tap, which needs Input Monitoring. Keys
/// typed into secure fields (passwords) never reach it; the system keeps them from every tap.
@MainActor
public final class KeyMonitor {
    public var onPress: ((Keystroke) -> Void)?
    /// The event's host-clock time, even if the main run loop delivers several presses together.
    package var onTimedPress: ((Keystroke, TimeInterval) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var tapLease: ActiveResources.Lease?

    public init() {}

    isolated deinit {
        stop()
    }

    /// Whether Input Monitoring lets the app see keys.
    public static var isAllowed: Bool {
        CGPreflightListenEventAccess()
    }

    public var isRunning: Bool {
        tap != nil
    }

    /// Starts listening on the main run loop; false when Input Monitoring is off.
    @discardableResult
    public func start() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: { _, type, event, context in
                if let context {
                    let monitor = Unmanaged<KeyMonitor>.fromOpaque(context).takeUnretainedValue()
                    // The tap's source is on the main run loop.
                    MainActor.assumeIsolated { monitor.handle(type, event) }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        tapLease = ActiveResources.shared.acquire(.eventTap)
        return true
    }

    public func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        tapLease = nil
    }

    func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown:
            guard let key = NSEvent(cgEvent: event) else { return }
            let press = Keystroke(
                keyCode: key.keyCode, modifiers: key.modifierFlags, characters: key.characters ?? "",
                keyCharacters: key.charactersIgnoringModifiers ?? "", isRepeat: key.isARepeat
            )
            onPress?(press)
            onTimedPress?(press, key.timestamp)
        default:
            break
        }
    }
}
