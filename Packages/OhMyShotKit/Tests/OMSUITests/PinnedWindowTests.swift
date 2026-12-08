import AppKit
import OMSDesign
import Testing
@testable import OMSUI

/// A pin's window sits among the others as `PinnedWindow` has it, as a measurement pinned from Measure does, and takes
/// clicks. The window is made, never shown.
@MainActor
struct PinnedWindowTests {
    @Test func aPinSitsAsPinnedWindowsDo() {
        let content = PinController.Content.text("Pinned")
        let actions = PinController.Actions(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        let window = PinWindow(
            pin: PinController.Pin(id: UUID(), content: content, origin: .clipboard),
            frame: CGRect(origin: .zero, size: PinWindow.baseSize(of: content)), zoom: 1,
            appearance: PinAppearance(cornerRadius: 12, shadow: true, border: true), actions: actions
        )
        #expect(window.level == PinnedWindow.level)
        #expect(window.collectionBehavior == PinnedWindow.collectionBehavior)
        #expect(!window.isOpaque && window.backgroundColor == .clear && window.hasShadow)
        #expect(!window.hidesOnDeactivate && !window.isReleasedWhenClosed && window.animationBehavior == .none)
        #expect(!window.ignoresMouseEvents)
    }
}
