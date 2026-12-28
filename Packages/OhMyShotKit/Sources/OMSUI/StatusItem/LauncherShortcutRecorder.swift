import AppKit
import Carbon.HIToolbox
import Foundation
import KeyboardShortcuts
import Observation
import OMSCore
import OMSDesign

/// Drives inline keyboard-shortcut recording directly inside the menu bar launcher popover so users can click
/// the keyboard symbol or an existing shortcut on any card or tool without leaving the menu bar.
@MainActor
@Observable
final class LauncherShortcutSession {
    /// Which built-in command is currently recording a shortcut inline; nil when idle.
    private(set) var editing: CaptureShortcut?
    /// Live single-tap preview (e.g. "⌘…") while awaiting the second tap of a modifier double-tap.
    var pendingModifier: ModifierDoubleTap? { doubleTapRecorder.pendingModifier }
    /// Brief inline status message shown when an assignment clears another command's keys.
    private(set) var notice: String?
    /// Incremented whenever an assignment changes so the open launcher refreshes `HotkeyCenter.displayKeys`.
    private(set) var revision = 0
    private(set) var systemConflicts = Set<CaptureShortcut>()
    @ObservationIgnored var readHotKeys: () -> [String: Any]? = SystemScreenshotKeys.readHotKeys

    func assignment(for shortcut: CaptureShortcut) -> AssignedShortcut? {
        HotkeyCenter.assignedShortcut(for: shortcut.name, in: defaults, keyboard: keyboard)
    }

    /// Read the system preferences once per opening or change, never per tile or countdown tick.
    func refreshSystemConflicts() {
        let bindings = CaptureShortcut.allCases.compactMap { shortcut in
            assignment(for: shortcut).map { SystemScreenshotKeys.Binding(shortcut, $0) }
        }
        let clashes = SystemScreenshotKeys.clashes(hotKeys: readHotKeys(), bindings: bindings)
        systemConflicts = Set(clashes.filter(\.takenByMacOS).map(\.shortcut))
        revision &+= 1
    }

    var isRecording: Bool { editing != nil }

    /// Supplies custom shortcuts so assigning keys inline also clears conflicting custom shortcut bindings.
    @ObservationIgnored var customShortcuts: () -> [CustomCaptureShortcut] = { [] }
    /// Backing defaults store, injectable for unit tests.
    @ObservationIgnored var defaults: UserDefaults = .standard
    @ObservationIgnored var keyboard = ShortcutKeyboard.system
    @ObservationIgnored var confirmReassignment: ((String) -> Bool)?
    @ObservationIgnored var watchKeys: (@escaping (NSEvent) -> NSEvent?) -> Any? = {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged], handler: $0)
    }
    /// Injectable activity snapshot for deterministic double-tap tests.
    @ObservationIgnored var activityProvider: () -> ModifierDoubleTapDetector.ActivitySnapshot = { .current() }

    let doubleTapRecorder = ModifierDoubleTapRecorder()
    @ObservationIgnored private var eventMonitor: Any?
    @ObservationIgnored private var noticeResetTask: Task<Void, Never>?
    @ObservationIgnored private var previousKeyboardShortcutsEnabled = true
    @ObservationIgnored private var pausedGlobalShortcuts = false

    isolated deinit {
        stop()
    }

    /// Toggles inline recording for `shortcut` (clicking the active capsule stops recording; clicking another switches).
    func toggle(_ shortcut: CaptureShortcut) {
        if editing == shortcut {
            stop()
        } else {
            begin(shortcut)
        }
    }

    /// Begins inline shortcut recording for `shortcut`, pausing global hotkeys until finished or cancelled.
    func begin(_ shortcut: CaptureShortcut) {
        doubleTapRecorder.reset()
        editing = shortcut
        if !pausedGlobalShortcuts {
            previousKeyboardShortcutsEnabled = keyboard.isEnabled()
            keyboard.setEnabled(false)
            keyboard.pauseDoubleTaps(true)
            pausedGlobalShortcuts = true
        }
        installEventMonitor()
        VoiceOver.announce(String(localized: "Press a shortcut for \(shortcut.title), Delete to clear, or Escape to cancel.", bundle: .module))
    }

    /// Stops inline recording and restores global hotkeys. Safe to call repeatedly.
    func stop() {
        removeEventMonitor()
        doubleTapRecorder.reset()
        editing = nil
        if pausedGlobalShortcuts {
            keyboard.setEnabled(previousKeyboardShortcutsEnabled)
            keyboard.pauseDoubleTaps(false)
            pausedGlobalShortcuts = false
        }
    }

    /// Clears `shortcut` immediately (from context menu or clear button) and bumps the view revision.
    func clear(_ shortcut: CaptureShortcut) {
        if editing == shortcut { stop() }
        HotkeyCenter.setAssignedShortcut(nil, for: shortcut.name, in: defaults, keyboard: keyboard)
        refreshSystemConflicts()
        showNotice(String(localized: "Cleared shortcut for \(shortcut.title).", bundle: .module))
    }

    /// Processes a key or modifier event while recording inline. Returns `true` when the event was consumed.
    @discardableResult
    func processEvent(
        _ event: NSEvent, menu: NSMenu? = NSApp?.mainMenu,
        takenBySystem: (KeyboardShortcuts.Shortcut) -> Bool = { $0.isTakenBySystem }
    ) -> Bool {
        guard let target = editing else { return false }
        if event.type == .flagsChanged {
            guard let modifier = doubleTapRecorder.record(event, activity: activityProvider()) else { return false }
            commit(.doubleTap(modifier), for: target)
            return true
        }
        guard event.type == .keyDown else { return false }
        doubleTapRecorder.cancelForInterveningEvent()

        let modifiers = ShortcutRecordingKeys.modifiers(from: event.modifierFlags)
        if modifiers.isEmpty {
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
                return true
            }
            switch event.specialKey {
            case .tab:
                stop()
                return false
            case .delete, .deleteForward, .backspace:
                commit(nil, for: target)
                return true
            default:
                break
            }
        }

        guard ShortcutRecordingKeys.allows(event.specialKey, modifiers: modifiers),
              let regular = KeyboardShortcuts.Shortcut(event: event) else {
            NSSound.beep()
            return true
        }

        let conflictCheck = ShortcutConflictCheck { [self] alert in
            // The transient popover may close. Release the key monitor before the alert takes input.
            stop()
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal()
        }
        let current = HotkeyCenter.assignedShortcut(for: target.name, in: defaults, keyboard: keyboard)
        guard conflictCheck.allows(
            regular, current: current?.regularShortcut, in: menu, takenBySystem: takenBySystem(regular)
        ) else { return true }
        commit(.keys(regular), for: target)
        return true
    }

    private func commit(_ assigned: AssignedShortcut?, for target: CaptureShortcut) {
        // The transient popover can close during confirmation. Restore the event monitors first.
        stop()
        guard let cleared = ShortcutReassignment.commit(
            assigned, for: target.name, customShortcuts: customShortcuts, defaults: defaults, keyboard: keyboard,
            confirm: confirmReassignment
        ) else { return }
        let custom = customShortcuts()
        refreshSystemConflicts()
        if let clearedMessage = ShortcutsSettingsView.clearedNoticeText(for: cleared, customShortcuts: custom) {
            showNotice(clearedMessage)
        } else if let keys = assigned?.displayString {
            VoiceOver.announce(String(localized: "Shortcut for \(target.title) set to \(keys).", bundle: .module))
        } else {
            VoiceOver.announce(String(localized: "Cleared shortcut for \(target.title).", bundle: .module))
        }
    }

    private func showNotice(_ message: String) {
        noticeResetTask?.cancel()
        notice = message
        VoiceOver.announce(message)
        noticeResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, let self, self.notice == message else { return }
            self.notice = nil
        }
    }

    private func installEventMonitor() {
        removeEventMonitor()
        eventMonitor = watchKeys { [weak self] event in
            self?.processEvent(event) == true ? nil : event
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}
