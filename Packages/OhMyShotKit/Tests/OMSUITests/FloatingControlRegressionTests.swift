import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSUI

@MainActor
struct FloatingControlRegressionTests {
    @Test func pickedPixelAndDraggedCardChooseTheirOwnDisplayInEitherOrder() {
        let left = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let right = left.offsetBy(dx: left.width, dy: 0)
        let margin = ColorCard.margin
        let size = CGSize(width: ColorCard.width + 2 * margin, height: 340 + 2 * margin)
        for screens in [[left, right], [right, left]] {
            func card(at x: CGFloat, movedFrom previous: CGRect? = nil) -> CGRect {
                ColorCardHUD.frame(
                    size: size, near: CGPoint(x: x, y: 600), movedFrom: previous,
                    displays: screens.map { ($0, $0) }, fallback: left
                ).insetBy(dx: margin, dy: margin)
            }
            #expect(card(at: 1023).maxX == left.maxX - 8)
            #expect(card(at: 1024).minX == right.minX + 8)
            #expect(card(at: 1025).minX == right.minX + 8)

            // Contrast increases the height after dragging. Only the shadow crosses onto the original display.
            let moved = CGRect(x: 1036, y: 320, width: ColorCard.width, height: 250)
            let oldPanel = moved.insetBy(dx: -margin, dy: -margin)
            let resized = card(at: 100, movedFrom: oldPanel)
            #expect(resized.minX == moved.minX && resized.maxY == moved.maxY)
            #expect(resized.height > moved.height)
            #expect(card(at: 100, movedFrom: oldPanel.offsetBy(dx: -100, dy: 0)).minX == right.minX + 8)
        }
    }

    @Test func colorShortcutAllowsCapsLockButLeavesModifiedCopyAlone() throws {
        let panel = ColorCardPanel()
        var copies = 0
        panel.onCopy = { copies += 1 }
        func perform(_ flags: NSEvent.ModifierFlags, _ text: String = "c") throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 8
            ))
            return panel.performKeyEquivalent(with: event)
        }
        #expect(try perform(.command))
        #expect(try perform([.command, .capsLock], "C"))
        #expect(copies == 2)
        for flag: NSEvent.ModifierFlags in [.shift, .option, .control, .function] {
            _ = try perform([.command, flag])
        }
        _ = try perform([])
        _ = try perform(.command, "x")
        #expect(copies == 2 && !panel.isVisible)
    }

    @Test func rejectedColorCopyReplacesAnEarlierCheckmark() throws {
        let card = ColorCard()
        let clipboard = ColorCardTestClipboard()
        card.pasteboard = clipboard
        let color = try #require(ScreenColor(srgbRed: 0.2, green: 0.4, blue: 1))
        card.show(color, format: .hex)
        let button = try #require(card.firstControl as? CardButton)
        clipboard.accepts = true
        card.copyLead()
        #expect(clipboard.text == color.hex && button.symbolName == "checkmark")
        clipboard.accepts = false
        card.copyLead()
        #expect(clipboard.text == nil && button.symbolName == "exclamationmark.triangle")
        card.show(color, format: .hex)
        #expect(button.symbolName == "doc.on.doc")
    }

    @Test func motionRespectsPreferencesAndLeavesContrastFreeToResizeTheCard() throws {
        #expect(FloatingCard.riseAnimation(reduceMotion: true) == nil)
        let rise = try #require(FloatingCard.riseAnimation(reduceMotion: false))
        #expect(rise.keyPath == "transform.translation.y")
        let card = ColorCard()
        let color = try #require(ScreenColor(srgbRed: 0.2, green: 0.4, blue: 1))
        card.show(color, format: .hex)
        card.frame.size = card.fittingSize()
        let before = card.frame.height
        let layer = try #require(card.layer)
        layer.add(rise, forKey: "rise")
        card.showContrast(with: color)
        card.frame.size = card.fittingSize()
        card.layoutSubtreeIfNeeded()
        #expect(card.frame.height > before && layer.bounds.height == card.frame.height)
        for view in [card, TextResultCard()] as [NSView] {
            let background = try #require(view.layer?.sublayers?.first { $0.shadowOpacity > 0 })
            #expect(view.isFlipped && view.layer?.masksToBounds == false)
            #expect(background.shadowOffset.height == Theme.Shadow.drop)
        }
    }

    private func button(_ symbol: String, in view: NSView) -> CardButton? {
        if let control = view as? CardButton, control.symbolName == symbol { return control }
        return view.subviews.lazy.compactMap { button(symbol, in: $0) }.first
    }

    @Test func drawingExposesActualStateAfterButtonAndShortcutChanges() throws {
        var drawing = false
        let bar = ControlBarView(actions: .init(
            pause: {}, resume: {}, restart: {}, delete: {}, stop: {}, drawOnScreen: { drawing.toggle() }
        ))
        let draw = try #require(button("hand.draw", in: bar))
        let pause = try #require(button("pause.fill", in: bar))
        #expect(draw.accessibilityRole() == .checkBox && pause.accessibilityRole() == .button)
        #expect((draw.accessibilityValue() as? NSNumber)?.boolValue == false)
        try #require(draw.accessibilityPerformPress())
        #expect(drawing)
        for active in [drawing, false, true, false] {
            bar.updateDrawing(active)
            #expect(draw.isSelected == active)
            #expect((draw.accessibilityValue() as? NSNumber)?.boolValue == active)
            #expect(draw.accessibilityLabel() == String(localized: "Draw on Screen", bundle: .module))
        }
    }

    @Test func translationStatusLeavesAnUnchangedHoverTagAlone() throws {
        let bar = ToolbarContentView(actions: .init(
            onChangePlacement: { _ in }, onSelectScope: { _ in }, onChangeTargetLanguage: { _ in },
            onToggleAppearsInRecordings: {}, onTogglePause: {}, onRefreshNow: {}, onClose: {}
        ))
        bar.apply(.init(status: .watching))
        let pause = try #require(button("pause.fill", in: bar))
        let visibility = try #require(button("video.fill", in: bar))
        for control in [pause, visibility] {
            defer { HoverTag.shared.withdraw(from: control) }
            let original = control.title
            HoverTag.shared.schedule(original, for: control)
            try #require(HoverTag.shared.isShowing(for: control))
            bar.apply(.init(status: .noText))
            #expect(HoverTag.shared.isShowing(for: control))
            bar.apply(.init(status: .paused, appearsInRecordings: false))
            #expect(!HoverTag.shared.isShowing(for: control))
            #expect(control.title != original && control.accessibilityLabel() == control.title)
            bar.apply(.init(status: .watching))
        }
    }

    @Test func dragReleaseAndTeardownAlwaysClearThePress() {
        func check(_ events: [(inside: Bool, released: Bool)], action: Bool, states: [Bool]) {
            var events = events.makeIterator()
            var observed: [Bool] = []
            let clicked = NSControl.trackRelease({ observed.append($0) }, next: { events.next() })
            #expect(clicked == action)
            #expect(observed == states)
        }
        check([(true, true)], action: true, states: [true, false])
        check([(false, true)], action: false, states: [true, false])
        check([(false, false), (true, false), (true, true)], action: true, states: [true, false, true, false])
        check([], action: false, states: [true, false])
    }

    @Test func displayPreferenceObserverFollowsAttachmentAndReplacement() {
        let center = NotificationCenter()
        var observer: DisplayOptionsObserver? = DisplayOptionsObserver(center: center)
        var callbacks: [Int] = []
        func changed() { center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil) }
        observer?.update(attached: true) { callbacks.append(1) }
        changed()
        observer?.update(attached: true) { callbacks.append(2) }
        changed()
        observer?.update(attached: false) { callbacks.append(3) }
        changed()
        observer?.update(attached: true) { callbacks.append(4) }
        changed()
        observer = nil
        changed()
        #expect(callbacks == [1, 2, 4])
    }

    @Test func saveAccessoriesMeasureTheirGridsWithMatchingInsets() throws {
        let picture = PictureSaveOptionsView(options: PictureSaveOptions(output: .standard))
        let pdf = PDFPageSizeView(pageSize: .letter)
        for view in [picture, pdf] as [NSView] {
            view.setFrameSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let grid = try #require(view.subviews.compactMap { $0 as? NSGridView }.first)
            #expect(grid.frame.width > 0 && grid.frame.height > 0)
            #expect(grid.frame == view.bounds.insetBy(dx: 20, dy: 12))
        }
        #expect(pdf.pageSize == .letter && !pdf.searchable)
    }
}
