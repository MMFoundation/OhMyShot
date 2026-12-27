import AppKit
import Testing
@testable import OMSDesign

@MainActor
struct SharedColorPanelTests {
    @Test func aPreviousEditorCannotChangeOrDetachTheNewOwner() {
        _ = NSApplication.shared
        let panel = NSColorPanel.shared
        let level = panel.level
        let hides = panel.hidesOnDeactivate
        let originalColor = panel.color
        let first = NSObject(), second = NSObject(), third = NSObject()
        defer {
            for owner in [first, second, third] { SharedColorPanel.dismiss(for: owner) }
            panel.color = originalColor
        }
        var changes: [Int] = []
        var dismissals: [Int] = []
        SharedColorPanel.attach(to: panel, for: first, color: .red, above: .statusBar, onDismiss: {
            dismissals.append(1)
        }) { _ in changes.append(1) }
        #expect(panel.level == NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1))
        #expect(!panel.hidesOnDeactivate)
        SharedColorPanel.attach(to: panel, for: second, color: .green, onDismiss: {
            dismissals.append(2)
        }) { _ in changes.append(2) }
        #expect(changes.isEmpty)
        #expect(dismissals == [1])
        #expect(panel.level == level && panel.hidesOnDeactivate == hides)
        SharedColorPanel.dismiss(for: first)
        panel.color = .blue
        #expect(changes == [2])
        SharedColorPanel.attach(to: panel, for: third, color: .red, above: .statusBar, onDismiss: {
            dismissals.append(3)
        }) { _ in changes.append(3) }
        SharedColorPanel.dismiss(for: second)
        panel.color = .green
        #expect(changes == [2, 3])
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: panel)
        #expect(dismissals == [1, 2, 3])
        #expect(panel.level == level && panel.hidesOnDeactivate == hides)
        panel.color = .black
        #expect(changes == [2, 3])
    }
}
