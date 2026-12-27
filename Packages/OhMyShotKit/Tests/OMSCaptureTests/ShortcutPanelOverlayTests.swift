import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

/// The overlay's shortcut panel (Settings › Capture › Shortcut Hints): the keys that work right then, by what is being
/// chosen, in a corner of the pointer's display clear of the pointer and of what is chosen.
@MainActor
struct ShortcutPanelOverlayTests {
    /// What the overlay told its controller, by name.
    private final class Recorder: OverlayViewDelegate {
        var heard: [String] = []

        func overlayView(_ view: OverlayView, didPressAt point: CGPoint) { heard.append("press") }
        func overlayView(_ view: OverlayView, didAnchorKeyboardAt point: CGPoint) { heard.append("anchor") }
        func overlayView(_ view: OverlayView, didDragTo point: CGPoint, modifiers: NSEvent.ModifierFlags) { heard.append("drag") }
        func overlayView(_ view: OverlayView, didReleaseWith modifiers: NSEvent.ModifierFlags) { heard.append("release") }
        func overlayView(_ view: OverlayView, didChangeModifiers modifiers: NSEvent.ModifierFlags) { heard.append("modifiers") }
        func overlayView(_ view: OverlayView, didSeeShiftHeld held: Bool) {}
        func overlayView(_ view: OverlayView, didMovePointerTo point: CGPoint) { heard.append("move") }
        func overlayView(_ view: OverlayView, didPressSpace isRepeat: Bool) { heard.append("space") }
        func overlayViewDidReleaseSpace(_ view: OverlayView) { heard.append("space up") }
        func overlayView(_ view: OverlayView, didSelect rect: CGRect, modifiers: NSEvent.ModifierFlags) { heard.append("select") }
        func overlayView(_ view: OverlayView, didSelectWindow target: WindowTarget, modifiers: NSEvent.ModifierFlags) { heard.append("window") }
        func overlayView(_ view: OverlayView, didSwitchTo mode: OverlayView.Mode) { heard.append("switch") }
        func overlayViewDidRequestWindowPicker(_ view: OverlayView) { heard.append("windowPicker") }
        func overlayViewDidRequestLastArea(_ view: OverlayView) { heard.append("lastArea") }
        func overlayViewDidCancel(_ view: OverlayView) { heard.append("cancel") }
        func overlayView(_ view: OverlayView, didPickColorAt point: CGPoint, modifiers: NSEvent.ModifierFlags, keyboard: Bool) { heard.append("pick") }
        func overlayView(_ view: OverlayView, didChangeColorFormat format: ColorFormat) { heard.append("colorFormat") }
        func overlayView(_ view: OverlayView, didNudge pixels: CGVector) { heard.append("nudge") }
        func overlayViewDidRequestSizing(_ view: OverlayView) { heard.append("size") }
        func overlayView(_ view: OverlayView, didCopyMeasurement text: String, ending: Bool) { heard.append("copy") }
        func overlayView(_ view: OverlayView, didCaptureMeasurement measurement: RulerMeasurement, of frame: CapturedFrame) { heard.append("capture") }
        func overlayView(_ view: OverlayView, didChangeUnit unit: MeasureUnit) { heard.append("unit") }
        func overlayView(_ view: OverlayView, didChangeTolerance tolerance: MeasureTolerance) { heard.append("tolerance") }
        func overlayView(_ view: OverlayView, didChooseMode choice: AllInOneChoice) { heard.append("mode") }
        func overlayViewDidRequestMeasure(_ view: OverlayView) { heard.append("measure") }
    }

    /// Takes the keys the overlay passes on, so none reaches the end of the chain and beeps.
    private final class PassedOn: NSResponder {
        var keys: [UInt16] = []

        override func keyDown(with event: NSEvent) {
            keys.append(event.keyCode)
        }
    }

    private static let display = DisplayInfo(
        id: 1, name: "Test", frame: CGRect(x: 0, y: 0, width: 800, height: 600), pixelSize: CGSize(width: 1600, height: 1200),
        backingScale: 2, maximumPotentialEDR: 1
    )
    private static let middle = CGPoint(x: 400, y: 300)
    private static let purposes: [OverlayController.Purpose] = [.screenshot, .annotate, .text, .color, .measure, .record, .scroll]

    /// An overlay for a purpose and what hears it: the overlay holds its delegate weakly, so this keeps it.
    @MainActor
    private final class Session {
        let view = OverlayView(display: ShortcutPanelOverlayTests.display)
        let recorder = Recorder()
        let passedOn = PassedOn()

        init(_ purpose: OverlayController.Purpose, hints: ShortcutHints, mode: OverlayView.Mode, windows: [WindowTarget], pointer: CGPoint) {
            view.delegate = recorder
            view.nextResponder = passedOn
            view.reset(pointer: pointer, mode: mode, windows: windows, showsToolbar: false, purpose: purpose, shortcutHints: hints)
        }
    }

    private func overlay(
        _ purpose: OverlayController.Purpose, hints: ShortcutHints = .always, mode: OverlayView.Mode = .area,
        windows: [WindowTarget] = [], pointer: CGPoint = middle
    ) -> Session {
        Session(purpose, hints: hints, mode: mode, windows: windows, pointer: pointer)
    }

    private func key(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    private func keys(_ view: OverlayView) -> [String] {
        view.debugShortcuts.map(\.key)
    }

    /// The display's frame, held still: a clear picture as large as its pixels.
    private static func frame() throws -> CapturedFrame {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: Int(display.pixelSize.width), height: Int(display.pixelSize.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    /// Each purpose lists its own keys before an area is chosen, as its key handling answers them: Space where it
    /// chooses a window, Tab where it does something, W, L, and the letters only where they work; ? and Escape last.
    @Test func eachPurposeListsItsOwnKeys() {
        let expected: [OverlayController.Purpose: [String]] = [
            .screenshot: ["⇧", "Tab", "Space", "W", "L", "←↑↓→", "?", "Esc"],
            .annotate: ["⇧", "Tab", "Space", "L", "←↑↓→", "?", "Esc"],
            .text: ["Space", "←↑↓→", "⇧↩", "?", "Esc"],
            .color: ["↩", "⌥", "Tab", "←↑↓→", "?", "Esc"],
            .measure: ["⌘C", "↩", "F", "Tab", "T", "←↑↓→", "⇧↩", "?", "Esc"],
            .record: ["⇧", "Space", "W", "L", "←↑↓→", "?", "Esc"],
            .scroll: ["⇧", "Space", "L", "←↑↓→", "⇧↩", "?", "Esc"],
        ]
        for purpose in Self.purposes {
            let session = overlay(purpose)
            #expect(keys(session.view) == expected[purpose], "\(purpose)")
            #expect(session.view.showsShortcuts, "\(purpose)")
            #expect(session.view.debugShortcuts.allSatisfy { !$0.label.isEmpty && $0.label.count <= 30 }, "\(purpose)")
        }
    }

    /// The panel names a key exactly when the overlay answers it: each one it lists is taken, and each one it leaves out
    /// is passed on.
    @Test func thePanelListsAKeyExactlyWhenItWorks() throws {
        let candidates: [(cap: String, code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags)] = [
            ("Tab", 48, "\t", []), ("Space", 49, " ", []), ("↩", 36, "\r", []), ("⇧↩", 36, "\r", .shift), ("←↑↓→", 123, "", []),
            ("W", 13, "w", []), ("L", 37, "l", []), ("F", 3, "f", []), ("T", 17, "t", []), ("P", 35, "p", []), ("C", 8, "c", []),
            ("?", 44, "?", .shift), ("Esc", 53, "\u{1b}", []),
        ]
        for purpose in Self.purposes {
            for candidate in candidates {
                let session = overlay(purpose)
                let shown = keys(session.view)
                // Shift-Return is Return where nothing else answers it.
                let listed = shown.contains(candidate.cap) || (candidate.cap == "⇧↩" && shown.contains("↩"))
                session.view.keyDown(with: try key(candidate.code, candidate.characters, modifiers: candidate.modifiers))
                #expect(session.passedOn.keys.isEmpty == listed, "\(purpose) \(candidate.cap) listed: \(listed)")
            }
        }
    }

    /// Dragging out an area lists the drag's own keys, choosing a window the window's, and the keyboard's frame, once its
    /// first corner is set, the frame's.
    @Test func theKeysFollowWhatIsBeingDone() throws {
        let dragging = overlay(.screenshot)
        var selection = SelectionModel(bounds: Self.display.frame, pixelsPerPoint: Self.display.pixelsPerPoint)
        selection.begin(at: CGPoint(x: 300, y: 250))
        selection.drag(to: CGPoint(x: 420, y: 340))
        dragging.view.show(selection: selection, showsReading: true, isDragging: true)
        #expect(keys(dragging.view) == ["⇧", "⌥", "Space", "Tab", "←↑↓→", "⌫", "Esc"])
        let empty = SelectionModel(bounds: Self.display.frame, pixelsPerPoint: Self.display.pixelsPerPoint)
        dragging.view.show(selection: empty, showsReading: false, isDragging: false)
        #expect(keys(dragging.view).first == "⇧" && keys(dragging.view).contains("W"))

        let window = WindowTarget(id: 10, frame: CGRect(x: 100, y: 100, width: 300, height: 200), ownerName: "Notes", title: nil)
        let windows = overlay(.screenshot, mode: .window, windows: [window])
        #expect(keys(windows.view) == ["Tab", "↩", "⇧", "Scroll", "Space", "W", "?", "Esc"])
        let textWindows = overlay(.text, mode: .window, windows: [window])
        #expect(keys(textWindows.view) == ["Tab", "↩", "⇧", "Space", "?", "Esc"])

        let text = overlay(.text)
        text.view.keyDown(with: try key(36, "\r", modifiers: .shift))
        #expect(text.recorder.heard == ["anchor"])
        var framed = SelectionModel(bounds: Self.display.frame, pixelsPerPoint: Self.display.pixelsPerPoint)
        framed.begin(at: CGPoint(x: 300, y: 250), usingKeyboard: true)
        text.view.show(selection: framed, showsReading: true, isDragging: true)
        #expect(keys(text.view) == ["←↑↓→", "↩", "Esc"])
        text.view.show(selection: empty, showsReading: false, isDragging: false)
        #expect(keys(text.view) == ["Space", "←↑↓→", "⇧↩", "?", "Esc"])
    }

    @Test func tabAdjustsBeforeAndDuringADragAndReturnConfirmsOnlyAfterFraming() throws {
        for purpose: OverlayController.Purpose in [.screenshot, .annotate] {
            let session = overlay(purpose)
            let view = session.view
            let tab = try #require(view.debugShortcuts.first { $0.key == KeyCap.tab })
            #expect(tab.label == "Adjust selection, then ↩")
            #expect(view.keyHelp.contains(OverlayView.adjustAreaHelp))
            #expect(!keys(view).contains(KeyCap.returnKey))
            var selection = SelectionModel(bounds: Self.display.frame, pixelsPerPoint: Self.display.pixelsPerPoint)
            selection.begin(at: CGPoint(x: 300, y: 250))
            selection.drag(to: CGPoint(x: 420, y: 340))
            view.show(selection: selection, showsReading: true, isDragging: true)
            #expect(view.debugShortcuts.contains(tab))
            #expect(!keys(view).contains(KeyCap.returnKey))
            #expect(view.keyHelp.contains(OverlayView.adjustAreaHelp))
            #expect(view.keyHelp.contains("Hold Space to move"))
            view.keyDown(with: try key(44, "?", modifiers: .shift))
            #expect(view.debugKeys.contains("Press Tab before or during a drag"))
            #expect(view.debugKeys.contains("Then press Return to confirm."))
            view.keyDown(with: try key(48, "\t"))
            #expect(session.recorder.heard == ["size"])
            #expect(!view.showsKeys)
        }
    }

    @Test func tabDoesNotPromiseAnAdjustableAreaInOtherModes() throws {
        var selection = SelectionModel(bounds: Self.display.frame, pixelsPerPoint: Self.display.pixelsPerPoint)
        selection.begin(at: CGPoint(x: 300, y: 250))
        selection.drag(to: CGPoint(x: 420, y: 340))
        for purpose: OverlayController.Purpose in [.screenshot, .text, .scroll, .record] {
            let session = overlay(purpose)
            let view = session.view
            if purpose == .screenshot {
                view.reset(pointer: Self.middle, mode: .area, windows: [], showsToolbar: true, purpose: .screenshot,
                           allInOne: true, shortcutHints: .always)
                #expect(view.debugShortcuts.first { $0.key == KeyCap.tab }?.label == "Next window")
            }
            #expect(!view.keyHelp.contains(OverlayView.adjustAreaHelp))
            view.show(selection: selection, showsReading: true, isDragging: true)
            #expect(!keys(view).contains(KeyCap.tab))
            #expect(!view.keyHelp.contains(OverlayView.adjustAreaHelp))
            #expect(!view.keyHelp.contains("Tab to cycle windows"))
            view.keyDown(with: try key(48, "\t"))
            #expect(!session.recorder.heard.contains("size"))
            if purpose == .screenshot {
                view.show(selection: SelectionModel(bounds: Self.display.frame, pixelsPerPoint: 2), showsReading: false, isDragging: false)
                #expect(view.keyHelp.contains("Tab to cycle windows"))
                view.markSelection(window: false, areaOnly: true)
                #expect(!keys(view).contains(KeyCap.tab))
                #expect(!view.keyHelp.contains(OverlayView.adjustAreaHelp))
            }
        }
    }

    @Test func adjustmentHintAndExpandedHelpFitANarrowScreen() throws {
        let display = DisplayInfo(
            id: 8, name: "Narrow", frame: CGRect(x: 0, y: 0, width: 320, height: 480),
            pixelSize: CGSize(width: 640, height: 960), backingScale: 2, maximumPotentialEDR: 1
        )
        let view = OverlayView(display: display)
        let recorder = Recorder()
        view.delegate = recorder
        view.reset(pointer: CGPoint(x: 120, y: 400), mode: .area, windows: [], showsToolbar: false,
                   purpose: .screenshot, shortcutHints: .always)
        var selection = SelectionModel(bounds: display.frame, pixelsPerPoint: display.pixelsPerPoint)
        selection.begin(at: CGPoint(x: 40, y: 300))
        selection.drag(to: CGPoint(x: 120, y: 400))
        view.show(selection: selection, showsReading: true, isDragging: true)
        let panel = try #require(view.debugShortcutFrame)
        #expect(view.bounds.insetBy(dx: OverlayView.shortcutInset, dy: OverlayView.shortcutInset).contains(panel))
        #expect(view.debugShortcuts.contains { $0.key == KeyCap.tab && $0.label.contains("↩") })
        view.keyDown(with: try key(44, "?", modifiers: .shift))
        #expect(view.showsKeys && view.bounds.contains(view.keyList.layer.frame))
    }

    /// Settings say when the panel shows: always from the moment the overlay opens, with ? showing the keys in full
    /// sentences in its place; when asked, once ? is pressed, ? again showing the sentences and any other key putting
    /// it away; or never, ? showing the sentences alone.
    @Test func settingsSayWhenThePanelShows() throws {
        let question = try key(44, "?", modifiers: .shift)

        let alwaysSession = overlay(.screenshot, hints: .always)
        let always = alwaysSession.view
        #expect(always.showsShortcuts && !always.showsKeys)
        always.keyDown(with: question)
        #expect(always.showsKeys && !always.showsShortcuts)
        always.keyDown(with: question)
        #expect(!always.showsKeys && always.showsShortcuts)
        #expect(alwaysSession.recorder.heard.isEmpty)

        let session = overlay(.screenshot, hints: .whenAsked)
        let asked = session.view
        #expect(!asked.showsShortcuts)
        asked.keyDown(with: question)
        #expect(asked.showsShortcuts && !asked.showsKeys)
        asked.keyDown(with: question)
        #expect(asked.showsKeys && !asked.showsShortcuts)
        asked.keyDown(with: question)
        #expect(!asked.showsKeys && !asked.showsShortcuts)
        asked.keyDown(with: question)
        asked.keyDown(with: try key(49, " "))
        #expect(!asked.showsShortcuts && session.recorder.heard == ["space"])
        asked.keyDown(with: question)
        asked.keyDown(with: try key(53, "\u{1b}"))
        #expect(!asked.showsShortcuts && session.recorder.heard == ["space"])
        // A new session starts without it.
        asked.keyDown(with: question)
        asked.reset(pointer: Self.middle, mode: .area, windows: [], showsToolbar: false, purpose: .screenshot, shortcutHints: .whenAsked)
        #expect(!asked.showsShortcuts)

        let offSession = overlay(.screenshot, hints: .off)
        let off = offSession.view
        #expect(!off.showsShortcuts)
        off.keyDown(with: question)
        #expect(off.showsKeys && !off.showsShortcuts)
        #expect(offSession.recorder.heard.isEmpty)
    }

    /// Measure's reading at the foot of the display says the tolerance alone while the panel lists the keys, and Tab,
    /// ⌘C, and T as well while it doesn't.
    @Test func measuresReadingLeavesTheKeysToThePanel() throws {
        let frame = try Self.frame()
        let listed = overlay(.measure).view
        listed.show(frame, frozen: true)
        #expect(listed.measure?.debugToleranceReading == "Tolerance: Medium")

        let session = overlay(.measure, hints: .whenAsked)
        let asked = session.view
        asked.show(frame, frozen: true)
        #expect(asked.measure?.debugToleranceReading == "Tab Unit · ⌘C Copy · T Tolerance: Medium")
        asked.keyDown(with: try key(44, "?", modifiers: .shift))
        #expect(asked.showsShortcuts && asked.measure?.debugToleranceReading == "Tolerance: Medium")
        // Any other key puts the panel away, and does what it does.
        asked.keyDown(with: try key(17, "t"))
        #expect(!asked.showsShortcuts && asked.measure?.debugToleranceReading == "Tab Unit · ⌘C Copy · T Tolerance: Medium")
        #expect(session.recorder.heard == ["tolerance"])
    }

    /// The panel takes a corner of the pointer's display, the bottom left first; it steps to another as the pointer comes
    /// near, stays there while that one is clear, and keeps off a selection where a corner allows.
    @Test func thePanelKeepsOutOfThePointersWay() throws {
        let view = overlay(.screenshot).view
        let first = try #require(view.debugShortcutFrame)
        #expect(first.origin == CGPoint(x: 20, y: 20))
        #expect(view.bounds.contains(first))

        view.movePointer(to: CGPoint(x: first.midX, y: first.maxY + 20))
        let stepped = try #require(view.debugShortcutFrame)
        #expect(stepped.minX > view.bounds.midX && stepped.minY == 20)
        view.movePointer(to: Self.middle)
        #expect(view.debugShortcutFrame == stepped)

        // Off the display, there is no pointer to list keys for.
        view.movePointer(to: CGPoint(x: 2000, y: 300))
        #expect(!view.showsShortcuts)
        view.movePointer(to: Self.middle)
        #expect(view.showsShortcuts)
        #expect(!overlay(.screenshot, pointer: CGPoint(x: -400, y: 300)).view.showsShortcuts)

        let size = first.size
        let bounds = view.bounds
        #expect(OverlayView.shortcutCorner(for: size, in: bounds, current: nil, pointer: nil, controls: [], content: []) == .bottomLeft)
        // A selection over the bottom left sends it right; one over the bottom sends it up.
        let left = CGRect(x: 0, y: 0, width: 300, height: 300)
        #expect(OverlayView.shortcutCorner(for: size, in: bounds, current: nil, pointer: nil, controls: [], content: [left]) == .bottomRight)
        let bottom = CGRect(x: 0, y: 0, width: 800, height: 300)
        #expect(OverlayView.shortcutCorner(for: size, in: bounds, current: nil, pointer: nil, controls: [], content: [bottom]) == .topLeft)
        // Covering every corner, a selection leaves it where it stands; the pointer never does.
        #expect(OverlayView.shortcutCorner(for: size, in: bounds, current: .topRight, pointer: nil, controls: [], content: [bounds]) == .topRight)
        let near = CGPoint(x: 780, y: 580)
        #expect(OverlayView.shortcutCorner(for: size, in: bounds, current: .topRight, pointer: near, controls: [], content: [bounds]) == .bottomLeft)
        // A bar it would cover rules a corner out.
        let bar = CGRect(x: 0, y: 0, width: 800, height: 60)
        #expect(OverlayView.shortcutCorner(for: size, in: bounds, current: nil, pointer: nil, controls: [bar], content: []) == .topLeft)
        let tiny = CGRect(x: 0, y: 0, width: 200, height: 150)
        #expect(OverlayView.shortcutCorner(for: size, in: tiny, current: nil, pointer: CGPoint(x: 100, y: 75), controls: [], content: []) == nil)
    }

    /// In-place annotation names its own keys on its toolbar: the panel goes. A frame set up for what comes next lists
    /// its keys while it has the display, clear of the frame and its bar, and they go with it.
    @Test func aFrameSetUpListsItsOwnKeys() throws {
        let annotating = overlay(.annotate).view
        #expect(annotating.showsShortcuts)
        annotating.enterAnnotation()
        #expect(!annotating.showsShortcuts)

        let view = overlay(.scroll).view
        view.enterAnnotation()
        let setup = ScrollingSetupView(display: Self.display, area: CGRect(x: 100, y: 120, width: 300, height: 200))
        setup.frame = view.bounds
        view.addSubview(setup)
        #expect(keys(view) == ["↩", "Tab", "←↑↓→", "?", "Esc"])
        let panel = try #require(view.debugShortcutFrame)
        #expect(!setup.shortcutObstacles.isEmpty)
        for obstacle in setup.shortcutObstacles {
            #expect(!panel.intersects(obstacle), "\(obstacle)")
        }
        setup.removeFromSuperview()
        #expect(!view.showsShortcuts)

        let allInOne = overlay(.screenshot).view
        allInOne.enterAnnotation()
        let frame = AllInOneSetupView(display: Self.display, area: CGRect(x: 100, y: 120, width: 300, height: 200), offersUpload: false)
        frame.frame = allInOne.bounds
        allInOne.addSubview(frame)
        #expect(keys(allInOne) == ["↩", "Tab", "Space", "W", "F", "⌫", "←↑↓→", "?", "Esc"])
        // The ways Customize Toolbar… leaves off the bar keep their keys, and the panel names them.
        frame.removeFromSuperview()
        let customized = AllInOneSetupView(
            display: Self.display, area: CGRect(x: 100, y: 120, width: 300, height: 200), offersUpload: false,
            toolbar: ItemLayout(hidden: ["pin", "text", "upload"])
        )
        customized.frame = allInOne.bounds
        allInOne.addSubview(customized)
        #expect(Array(keys(allInOne).suffix(4)) == ["P", "O", "?", "Esc"])
        let sizing = AllInOneSetupView(
            display: Self.display, area: CGRect(x: 100, y: 120, width: 300, height: 200), offersUpload: false, kind: .sizing
        )
        customized.removeFromSuperview()
        sizing.frame = allInOne.bounds
        allInOne.addSubview(sizing)
        #expect(keys(allInOne) == ["↩", "Tab", "←↑↓→", "?", "Esc"])
        #expect(allInOne.debugShortcuts.first?.label == sizing.primaryActionTitle)
        #expect(allInOne.debugShortcuts.first { $0.key == KeyCap.tab }?.label == "Type a size")
    }

    /// While Mark Up waits for the pictures of the windows it marks up, the overlay answers only Escape, which cancels:
    /// the panel goes then, as it does once marking up begins, rather than list keys that do nothing meanwhile.
    @Test func thePanelGoesWhileMarkUpWaitsForItsWindows() throws {
        let session = overlay(.annotate)
        #expect(session.view.showsShortcuts)
        session.view.awaitAnnotation()
        #expect(keys(session.view).isEmpty && !session.view.showsShortcuts)
        session.view.keyDown(with: try key(53, "\u{1b}"))
        #expect(session.recorder.heard.last == "cancel" && session.passedOn.keys.isEmpty)
    }

    /// While a size is typed, the field has Return, Tab, and Escape: the panel lists what they do there, and the frame's
    /// keys again as the field lets them go.
    @Test func aSizeBeingTypedListsTheFieldsKeys() throws {
        let view = overlay(.screenshot).view
        let window = NSWindow(contentRect: Self.display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.enterAnnotation()
        let setup = AllInOneSetupView(display: Self.display, area: CGRect(x: 100, y: 120, width: 300, height: 200), offersUpload: false)
        setup.frame = view.bounds
        view.addSubview(setup)
        window.makeFirstResponder(setup)
        let frameKeys = keys(view)
        #expect(frameKeys.first == "↩" && frameKeys.last == "Esc")

        setup.keyDown(with: try key(48, "\t"))
        #expect(keys(view) == ["↩", "Tab", "Esc"])
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(keys(view) == ["↩", "Esc"])
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(keys(view) == frameKeys && !(window.firstResponder is NSText))

        setup.keyDown(with: try key(48, "\t"))
        try #require(window.firstResponder as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(keys(view) == frameKeys && !(window.firstResponder is NSText))
    }

    /// C takes a color only with the pointer on the display and its frame in: the panel lists it as the pointer arrives.
    @Test func thePointersArrivalListsTheColorKey() throws {
        let view = overlay(.screenshot, pointer: CGPoint(x: -400, y: 300)).view
        view.show(try Self.frame(), frozen: true)
        #expect(!keys(view).contains("C"))
        view.movePointer(to: Self.middle)
        #expect(keys(view).contains("C") && view.showsShortcuts)
        view.movePointer(to: CGPoint(x: 2000, y: 300))
        #expect(!keys(view).contains("C") && !view.showsShortcuts)
    }

    /// A way to take All-In-One's area that the bar leaves out is listed with the key its frame answers.
    @Test func eachWayToTakeTheAreaHasTheKeyItsFrameAnswers() {
        let keys: [AllInOneToolbarItem: String?] = [
            .capture: "↩", .copy: "⌘C", .copyAndClose: nil, .save: "⌘S", .markUp: "E", .pin: "P", .upload: "U",
            .selfTimer: "D", .text: "O", .translate: "T", .color: "C", .scroll: "S", .record: "R",
        ]
        for item in AllInOneToolbarItem.allCases {
            #expect(AllInOneSetupView.key(for: item) == keys[item] ?? nil, "\(item)")
        }
    }

    /// The controller keeps every display's panel in step: it shows on the display the pointer is over, and ? brings
    /// it up on all of them where Settings show it only when asked, so it is there wherever the pointer goes.
    @Test func everyDisplayFollowsTheSession() throws {
        let left = DisplayInfo(
            id: 301, name: "Left", frame: CGRect(x: 200_000, y: 0, width: 1000, height: 700),
            pixelSize: CGSize(width: 2000, height: 1400), backingScale: 2, maximumPotentialEDR: 1
        )
        let right = DisplayInfo(
            id: 302, name: "Right", frame: CGRect(x: 201_000, y: 0, width: 1000, height: 700),
            pixelSize: CGSize(width: 2000, height: 1400), backingScale: 2, maximumPotentialEDR: 1
        )
        let layout = DisplayLayout(displays: [left, right])
        let controller = OverlayController(layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache()))
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }
        controller.shortcutHints = .whenAsked
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let viewA = try #require(controller.overlayView(for: left.id))
        let viewB = try #require(controller.overlayView(for: right.id))
        #expect(viewA.shortcutHints == .whenAsked && viewB.shortcutHints == .whenAsked)
        let pointer = CGPoint(x: left.frame.midX, y: left.frame.midY)
        for view in [viewA, viewB] { view.movePointer(to: pointer) }
        #expect(!viewA.showsShortcuts && !viewB.showsShortcuts)

        controller.overlayViewDidToggleKeys(viewA)
        #expect(viewA.showsShortcuts && !viewB.showsShortcuts && viewB.shortcutsRequested)
        let moved = CGPoint(x: right.frame.midX, y: right.frame.midY)
        for view in [viewA, viewB] { view.movePointer(to: moved) }
        #expect(!viewA.showsShortcuts && viewB.showsShortcuts)
        controller.overlayViewDidToggleKeys(viewB)
        #expect(!viewA.shortcutsRequested && !viewB.showsShortcuts)
        #expect(viewA.showsKeys || viewB.showsKeys)
        controller.overlayViewDidToggleKeys(viewB)
        #expect(!viewA.showsKeys && !viewB.showsKeys && !viewB.showsShortcuts)
    }
}
