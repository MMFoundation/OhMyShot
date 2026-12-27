import AppKit
import KeyboardShortcuts
import Testing
@testable import OMSUI

@MainActor
func keyDown(_ characters: String, keyCode: Int, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 40, windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)
    ))
}

@MainActor
func flags(_ flags: NSEvent.ModifierFlags, keyCode: Int, timestamp: TimeInterval) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: timestamp, windowNumber: 0, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode)
    ))
}

/// Each test owns both the key map and every registered callback.
@MainActor
final class ShortcutTestKeyboard: DoubleTapMonitoring {
    var keys: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [:]
    private(set) var handlers: [KeyboardShortcuts.Name: () -> Void] = [:]
    private(set) var isRunning = false
    private(set) var isPausedForRecording = false
    var isEnabled = true
    private var onTrigger: ((ModifierDoubleTap) -> Void)?

    var keyboard: ShortcutKeyboard {
        ShortcutKeyboard(
            read: { self.keys[$0] }, write: { self.keys[$1] = $0 },
            onKeyDown: { self.handlers[$0] = $1 }, removeHandler: { self.handlers[$0] = nil },
            makeMonitor: { self.onTrigger = $0; return self },
            isEnabled: { self.isEnabled }, setEnabled: { self.isEnabled = $0 },
            pauseDoubleTaps: { self.isPausedForRecording = $0 }
        )
    }

    func start() { isRunning = true }
    func stop() { isRunning = false }
    func trigger(_ tap: ModifierDoubleTap) {
        if isRunning { onTrigger?(tap) }
    }

    func connect(_ session: LauncherShortcutSession) {
        session.keyboard = keyboard
        session.watchKeys = { _ in nil }
        session.activityProvider = { .zero }
    }
}
