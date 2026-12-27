import AppKit
import KeyboardShortcuts
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
func replayShortcutField(in view: NSView) -> ShortcutRecorderField? {
    if let recorder = view as? ShortcutRecorderField { return recorder }
    return view.subviews.lazy.compactMap { replayShortcutField(in: $0) }.first
}

@MainActor
struct ReplayShortcutCapsuleTests {
    @Test func theCapsuleEdgesFocusAndKeepTheNativeRecorderActive() async throws {
        _ = NSApplication.shared
        let name = KeyboardShortcuts.Name("ReplayCapsuleEdge-\(UUID())")
        var changes: [Bool] = []
        let host = NSHostingView(rootView: ShortcutRecorder(for: name).capsule { changes.append($0) }.fixedSize())
        let window = ReplayControlPanel(contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        let recorder = try #require(replayShortcutField(in: host))
        let capsule = try #require(recorder.superview)
        #expect(recorder.frame.midY == capsule.bounds.midY)
        let edge = CGPoint(x: capsule.bounds.midX, y: capsule.bounds.minY + 0.5)
        #expect(!recorder.frame.contains(edge))
        let location = capsule.convert(edge, to: nil)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        window.sendEvent(try click(.leftMouseDown))
        let up = try click(.leftMouseUp)
        _ = recorder.processRecordingEvent(up)
        window.sendEvent(up)
        #expect(changes == [true])
        recorder.endRecording()
        #expect(changes == [true, false])
    }

    @Test func capsuleEditsTheRealShortcutAndCanClearItWithoutTheSettingsField() throws {
        _ = NSApplication.shared
        let name = KeyboardShortcuts.Name("ReplayCapsule-\(UUID())")
        defer { HotkeyCenter.setAssignedShortcut(nil, for: name) }
        let ordinary = ShortcutRecorderField(for: name)
        let capsule = ShortcutRecorderField(for: name)
        capsule.locale = Locale(identifier: "en")
        capsule.useCapsule()
        #expect(!ordinary.usesCapsule && !capsule.isBezeled)
        let shortcut = AssignedShortcut.keys(.init(.r, modifiers: [.control, .option]))
        capsule.shortcut = shortcut
        #expect(capsule.accessibilityValue() == shortcut.displayString)
        #expect(capsule.intrinsicContentSize.width < ordinary.intrinsicContentSize.width)
        let window = ReplayControlPanel(contentRect: .init(x: 0, y: 0, width: 200, height: 80), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(capsule)
        var recording: [Bool] = []
        capsule.capsuleRecordingChanged = { recording.append($0) }
        #expect(window.makeFirstResponder(capsule))
        #expect(capsule.accessibilityValue() == "Press keys…")
        let cancel = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        _ = capsule.processRecordingEvent(cancel)
        #expect(recording == [true, false])
        #expect(HotkeyCenter.assignedShortcut(for: name) == shortcut)
        let click = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try #require(capsule.menu(for: click))
        let clear = try #require(menu.items.firstIndex { $0.title == "Clear Shortcut" })
        menu.performActionForItem(at: clear)
        #expect(HotkeyCenter.assignedShortcut(for: name) == nil)
    }
}
