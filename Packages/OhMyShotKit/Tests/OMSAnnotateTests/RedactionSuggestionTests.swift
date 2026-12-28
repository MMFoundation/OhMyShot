import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import OMSAnnotate

@MainActor
@Suite(.serialized)
struct RedactionSuggestionTests {
    private static let email = RedactionSuggestion(rect: CGRect(x: 100, y: 20, width: 200, height: 30), label: "Email address")
    private static let phone = RedactionSuggestion(rect: CGRect(x: 100, y: 80, width: 180, height: 30), label: "Phone number")

    private let scratch = ScratchDefaults()

    /// A session whose capture reads as holding an email address and a phone number, counting each read;
    /// each read takes `delay`.
    private func makeSession(reads: ReadCounter, delay: Duration = .zero) throws -> AnnotationSession {
        let found = [Self.email, Self.phone]
        let session = AnnotationSession(image: try whiteCapture(), scale: 1, tool: .arrow, defaults: scratch.make())
        session.undoManager.groupsByEvent = false
        session.textReader = { _ in
            CaptureReading(redactionSuggestions: {
                await reads.increment()
                if delay > .zero { try? await Task.sleep(for: delay) }
                return found
            })
        }
        return session
    }

    private func waitForSuggestions(_ session: AnnotationSession) async {
        for _ in 0..<100 where session.isFindingRedactions || session.redactionSuggestions.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func theCaptureIsReadOnceTheRedactionToolIsInHand() async throws {
        let reads = ReadCounter()
        let session = try makeSession(reads: reads)
        #expect(session.redactionSuggestions.isEmpty)
        session.tool = .redact
        await waitForSuggestions(session)
        #expect(session.openRedactionSuggestions == [Self.email, Self.phone])
        session.tool = .arrow
        session.tool = .redact
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await reads.value == 1)
    }

    @Test func aClickCoversOneAndUndoBringsItBack() async throws {
        let session = try makeSession(reads: ReadCounter())
        session.tool = .redact
        await waitForSuggestions(session)
        step(session) { #expect(session.acceptRedactionSuggestion(at: CGPoint(x: 150, y: 35))) }
        guard case .redaction(let redaction) = session.document.items.first?.shape else {
            Issue.record("no redaction")
            return
        }
        // A little larger than the text, so its anti-aliased edges are covered too.
        #expect(redaction.rect.contains(Self.email.rect))
        #expect(redaction.method == session.settings(for: .redact).redaction)
        #expect(session.openRedactionSuggestions == [Self.phone])
        // Nowhere near a suggestion: nothing.
        #expect(!session.acceptRedactionSuggestion(at: CGPoint(x: 10, y: 190)))
        session.undoManager.undo()
        #expect(session.document.items.isEmpty)
        #expect(session.openRedactionSuggestions == [Self.email, Self.phone])
    }

    @Test func redactAllIsOneStep() async throws {
        let session = try makeSession(reads: ReadCounter())
        session.tool = .redact
        await waitForSuggestions(session)
        step(session) { session.acceptAllRedactionSuggestions() }
        #expect(session.document.items.count == 2)
        #expect(session.openRedactionSuggestions.isEmpty)
        #expect(session.undoManager.undoActionName == "Redact All")
        session.undoManager.undo()
        #expect(session.document.items.isEmpty)
    }

    enum Acceptance: CaseIterable { case all, click, voiceOver }

    @Test(arguments: Acceptance.allCases, [Redaction.Method.solid, .blur, .pixelate])
    func acceptingUsesTheVisibleMaskWithoutChangingTheNextDefault(_ action: Acceptance, method: Redaction.Method) async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session, focus: true)
        defer { window.close() }
        session.tool = .redact
        await waitForSuggestions(session)
        session.changeSettings("First mark") {
            $0.redaction = method
            $0.redactionStrength = Redaction.Strength.high.rawValue
            $0.color = .blue
        }
        step(session) { #expect(session.acceptRedactionSuggestion(Self.email)) }
        try #require(session.selection.isEmpty)
        session.changeSettings("Next mark") {
            $0.redaction = method == .solid ? .blur : .solid
            $0.redactionStrength = Redaction.Strength.low.rawValue
            $0.color = .black
        }
        let next = session.settings(for: .redact)
        canvas.keyDown(with: try key("\t", keyCode: 48))
        let shown = session.currentSettings
        try #require(session.tool == .select && shown.redaction == method && shown.redaction != next.redaction)
        let capsule = StyleCapsule()
        capsule.bind(to: session, canvas: canvas, refresh: {})
        capsule.refresh(from: session, canvas: canvas)
        let controls = capsuleChips(in: capsule)
        #expect(controls.contains { $0.accessibilityLabel() == StyleCapsule.name(of: method) && $0.isSelected })
        let original = session.document
        try step(session) {
            switch action {
            case .all:
                try #require(controls.first { $0.accessibilityLabel() == "Redact All (1)" }).performClick(nil)
            case .click:
                let point = CGPoint(x: 180, y: 95)
                canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: point))
                canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: point))
            case .voiceOver:
                let button = try #require((canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }.first)
                #expect(button.accessibilityPerformPress())
            }
        }
        try #require(session.document.items.count == 2)
        let mark = session.document.items[1]
        guard case .redaction(let newMask) = mark.shape else { Issue.record("No second mask"); return }
        #expect(newMask.method == method && newMask.strength == shown.redactionStrength)
        #expect(mark.style.color == shown.color)
        #expect(session.settings(for: .redact) == next)
        if method == .solid {
            let rendered = try #require(AnnotationRenderer.flatten(session.document, base: session.base))
            let pixels = Pixels(rendered)
            #expect(pixels[180, 95] == pixels[180, 35])
        }
        session.undo()
        #expect(session.document == original && session.openRedactionSuggestions == [Self.phone])
        session.redo()
        #expect(session.document.items.last == mark && session.openRedactionSuggestions.isEmpty)
    }

    @Test func completeCoverageUsesTheUnionOfVisibleTextInBothDimensions() async throws {
        let session = try makeSession(reads: ReadCounter())
        session.tool = .redact
        await waitForSuggestions(session)
        let box = Self.email.rect
        func check(_ rectangles: [CGRect], covered: Bool) {
            var document = session.document
            document.items = rectangles.map { rect in
                Annotation(shape: .redaction(Redaction(rect: rect.offsetBy(dx: box.minX, dy: box.minY))), style: Style(color: .black))
            }
            step(session) { session.commit(document, actionName: "Cover") }
            #expect(session.openRedactionSuggestions.contains(Self.email) == !covered, "Masks \(rectangles)")
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: width, height: height)
        }
        check([rect(0, 0, 180, 30)], covered: false)
        check([rect(0, 0, 199, 30)], covered: false)
        check([rect(0, 0, 200, 29)], covered: false)
        check([rect(0, 0, 100, 30), rect(100, 0, 100, 30)], covered: true)
        check([rect(0, 0, 120, 30), rect(80, 0, 119, 30)], covered: false)
        check([rect(0, 0, 100, 30), rect(101, 0, 99, 30)], covered: false)
        check([rect(0, 0, 99.6, 30), rect(100.4, 0, 99.6, 30)], covered: false)
        check([rect(0, 0, 200, 14), rect(0, 15, 200, 15), rect(0, 14, 99, 1), rect(100, 14, 100, 1)], covered: false)
        check([rect(0, 0, 110, 30), rect(100, 0, 100, 16), rect(110, 16, 90, 14)], covered: true)
        check([rect(0, 0, 100, 30)], covered: false)
        step(session) { session.crop(to: CGRect(x: 60, y: 10, width: 140, height: 150)) }
        #expect(session.openRedactionSuggestions == [Self.phone])
        session.undo()
        #expect(session.openRedactionSuggestions == [Self.email, Self.phone])
        session.redo()
        #expect(session.openRedactionSuggestions == [Self.phone])
        step(session) { session.crop(to: session.document.imageBounds) }
        #expect(session.openRedactionSuggestions == [Self.email, Self.phone])
    }

    @Test func aPointerClickWhileRedactStaysActiveUsesTheRestoredMaskStyle() async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session, focus: true)
        defer { window.close() }
        session.tool = .redact
        await waitForSuggestions(session)
        try step(session) {
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: CGPoint(x: 90, y: 15)))
            canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: CGPoint(x: 310, y: 55)))
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: CGPoint(x: 310, y: 55)))
        }
        step(session) { session.changeSettings("Blur") { $0.redaction = .blur } }
        session.undo()
        try #require(session.tool == .redact && session.currentSettings.redaction == .solid)
        try #require(session.settings(for: .redact).redaction == .blur)
        try step(session) {
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: Self.phone.rect.middle))
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: Self.phone.rect.middle))
        }
        try #require(session.document.items.count == 2)
        guard case .redaction(let mask) = session.document.items.last?.shape else { Issue.record("No mask"); return }
        #expect(mask.method == .solid && session.settings(for: .redact).redaction == .blur)
    }

    /// The email spans x=100...300. Its last pixel is next to a resize handle, or its
    /// middle pixel lies in the hit tolerance of two masks with different styles.
    private func makeSliver(twoMasks: Bool, zoomedOut: Bool) async throws -> (AnnotationCanvasView, NSWindow, CGPoint) {
        let session = try makeSession(reads: ReadCounter())
        let size = zoomedOut ? CGSize(width: 200, height: 100) : CGSize(width: 400, height: 200)
        let (canvas, window) = mountCanvas(session, size: size, focus: true)
        session.tool = .redact
        await waitForSuggestions(session)
        session.changeSettings("Drawing default") { $0.redaction = .blur }
        let left = twoMasks ? CGRect(x: 100, y: 0, width: 99, height: 140) : CGRect(x: 100, y: 20, width: 199, height: 30)
        let selected = Annotation(shape: .redaction(Redaction(rect: left)), style: Style(color: .blue))
        var document = session.document
        document.items.append(selected)
        if twoMasks {
            let right = Redaction(rect: CGRect(x: 200, y: 0, width: 100, height: 140), method: .pixelate)
            document.items.append(Annotation(shape: .redaction(right), style: Style(color: .black)))
        }
        session.tool = .select
        step(session) { session.commit(document, selecting: [selected.id], actionName: "Masks") }
        return (canvas, window, CGPoint(x: left.maxX + 0.5, y: 35))
    }

    @Test(arguments: [false, true], [false, true])
    func anUncoveredPixelTakesAClickEvenBesideAMaskOrHandle(twoMasks: Bool, zoomedOut: Bool) async throws {
        let (canvas, window, gap) = try await makeSliver(twoMasks: twoMasks, zoomedOut: zoomedOut)
        defer { window.close() }
        let session = canvas.session
        let original = session.document
        let selected = session.selection
        try #require(canvas.zoom == (zoomedOut ? 0.5 : 1))
        try #require(session.openRedactionSuggestions.contains(Self.email))
        #expect(canvas.view(canvas, stringForToolTip: 0, point: canvas.viewPoint(gap), userData: nil) == "Email address\nClick to redact")
        try step(session) {
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: gap))
            #expect(session.selection == selected && session.document == original)
            let jitter = CGPoint(x: gap.x - 2 / canvas.zoom, y: gap.y)
            canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: jitter))
            #expect(session.document == original && session.selection == selected)
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: jitter))
        }
        try #require(session.document.items.count == original.items.count + 1)
        let mark = try #require(session.document.items.last)
        guard case .redaction(let mask) = mark.shape else { Issue.record("No new redaction"); return }
        #expect(mask.method == .solid && mark.style.color == .blue && mask.rect == Self.email.coveringRect)
        #expect(session.settings(for: .redact).redaction == .blur)
        #expect(!session.openRedactionSuggestions.contains(Self.email))
        #expect(session.undoManager.undoActionName == "Redact")
        session.undo()
        #expect(session.document == original && session.selection == selected)
        #expect(session.openRedactionSuggestions.contains(Self.email))
        try step(session) { try press(canvas, in: window, from: gap) }
        #expect(!session.openRedactionSuggestions.contains(Self.email))
    }

    @Test func neighboringPaddingCannotStealAnUncoveredPixel() async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session, focus: true)
        defer { window.close() }
        let neighbor = RedactionSuggestion(rect: CGRect(x: 300, y: 20, width: 40, height: 30), label: "Neighbor")
        let found = [Self.email, neighbor]
        session.textReader = { _ in CaptureReading(redactionSuggestions: { found }) }
        session.tool = .redact
        await waitForSuggestions(session)
        let gap = CGPoint(x: 300.5, y: 35)
        try #require(Self.email.coveringRect.contains(gap))
        #expect(session.redactionSuggestion(at: gap) == neighbor)
        try step(session) { try press(canvas, in: window, from: gap) }
        #expect(session.openRedactionSuggestions == [Self.email])
    }

    @Test(arguments: [false, true])
    func draggingTheSamePixelStillMovesOrResizesTheMask(twoMasks: Bool) async throws {
        let (canvas, window, gap) = try await makeSliver(twoMasks: twoMasks, zoomedOut: true)
        defer { window.close() }
        let session = canvas.session
        let original = session.document
        let end = CGPoint(x: gap.x + 24, y: gap.y)
        try step(session) { try press(canvas, in: window, from: gap, to: end) }
        #expect(session.document.items.count == original.items.count)
        let changed = try #require(session.document.redactedRects.last)
        if twoMasks {
            #expect(changed.origin.x == 224 && changed.width == 100)
            #expect(session.undoManager.undoActionName == "Move")
        } else {
            #expect(changed.minX == 100 && changed.maxX == end.x)
            #expect(session.undoManager.undoActionName == "Resize")
        }
        session.undo()
        #expect(session.document == original)
    }

    @Test func anAmbiguousPressCanBeCancelledAndACompletedDragCannotTurnBackIntoAClick() async throws {
        let (canvas, window, gap) = try await makeSliver(twoMasks: false, zoomedOut: false)
        defer { window.close() }
        let session = canvas.session
        let original = session.document
        let selection = session.selection
        canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: gap))
        canvas.keyDown(with: try key("\u{1b}", keyCode: 53))
        canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: gap))
        #expect(!canvas.isDragging && !session.isInLiveChange)
        #expect(session.document == original && session.selection == selection)
        #expect(session.undoManager.undoActionName == "Masks")

        try step(session) {
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: gap))
            canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: CGPoint(x: gap.x - 4, y: gap.y)))
            #expect(session.isInLiveChange)
            canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: gap))
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: gap))
        }
        #expect(session.document.items.count == 1 && session.selection == selection)
        #expect(session.undoManager.undoActionName == "Resize")
    }

    @Test func coveredFacesAndModifiedPressesKeepTheirSelectionBehavior() async throws {
        let (canvas, window, gap) = try await makeSliver(twoMasks: true, zoomedOut: false)
        defer { window.close() }
        let session = canvas.session
        let original = session.document
        let covered = CGPoint(x: 250, y: gap.y)
        #expect(canvas.view(canvas, stringForToolTip: 0, point: canvas.viewPoint(covered), userData: nil).isEmpty)
        try press(canvas, in: window, from: covered)
        #expect(session.document == original && session.selection == [original.items[1].id])
        session.select([original.items[0].id])
        try press(canvas, in: window, from: gap, modifiers: .shift)
        #expect(session.selection.count == 2 && session.document == original)
        session.select([original.items[0].id])
        try press(canvas, in: window, from: gap, modifiers: .command)
        #expect(session.document == original && session.selection == [original.items[1].id])
        #expect(session.undoManager.undoActionName == "Masks")
    }

    @Test(arguments: [false, true])
    func undoRestoringAMaskUnderArrowDoesNotOfferAnInactiveSuggestion(inPlace: Bool) async throws {
        let (canvas, window, _) = try await makeSliver(twoMasks: false, zoomedOut: false)
        defer { window.close() }
        if inPlace { canvas.configureInPlace() }
        let session = canvas.session
        step(session) { session.changeSettings("Change mask") { $0.redaction = .pixelate } }
        session.tool = .arrow
        session.undo()
        try #require(session.tool == .arrow && session.currentKind == .redact)
        try #require(session.openRedactionSuggestions.contains(Self.phone))
        let capsule = StyleCapsule()
        capsule.refresh(from: session, canvas: canvas)
        #expect(!capsuleChips(in: capsule).contains { $0.accessibilityLabel()?.hasPrefix("Redact All") == true })
        #expect((canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }.isEmpty)
        #expect(canvas.accessibilityValue() as? String == nil)
        let point = Self.phone.rect.middle
        #expect(canvas.view(canvas, stringForToolTip: 0, point: canvas.viewPoint(point), userData: nil).isEmpty)
        try step(session) { try press(canvas, in: window, from: point, to: CGPoint(x: point.x + 25, y: point.y)) }
        guard case .arrow = session.document.items.last?.shape else { Issue.record("Arrow lost its drag"); return }
        session.tool = .select
        session.select([session.document.items[0].id])
        #expect(canvas.showsRedactionSuggestions)
        try step(session) { try press(canvas, in: window, from: CGPoint(x: 125, y: point.y)) }
        #expect(!session.openRedactionSuggestions.contains(Self.phone))
    }

    @Test func aSuggestionCoveredByHandIsNotOffered() async throws {
        let session = try makeSession(reads: ReadCounter())
        session.tool = .redact
        await waitForSuggestions(session)
        step(session) {
            var document = session.document
            document.items.append(Annotation(shape: .redaction(Redaction(rect: CGRect(x: 90, y: 70, width: 210, height: 50))), style: Style()))
            session.commit(document, actionName: "Add Redaction")
        }
        #expect(session.openRedactionSuggestions == [Self.email])
    }

    @Test(arguments: [false, true])
    func swappingCoveredTextReplacesTheTargetEvenWhenTheCountIsUnchanged(inPlace: Bool) async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session, focus: true)
        defer { window.close() }
        if inPlace { canvas.configureInPlace() }
        session.tool = .redact
        await waitForSuggestions(session)
        func assertOnly(_ open: RedactionSuggestion, hidden: RedactionSuggestion) throws {
            let children = (canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }
            #expect(children.map { $0.accessibilityLabel() } == ["\(open.label), suggested redaction"])
            #expect(session.openRedactionSuggestions == [open])
            #expect(session.redactionSuggestion(at: open.rect.middle) == open)
            #expect(session.redactionSuggestion(at: hidden.rect.middle) == nil)
            #expect(canvas.accessibilityValue() as? String == "1 suggestion to redact")
        }
        step(session) { #expect(session.acceptRedactionSuggestion(Self.email)) }
        try assertOnly(Self.phone, hidden: Self.email)
        let stale = try #require((canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }.first)
        session.tool = .select
        #expect(!stale.accessibilityPerformPress())
        #expect(canvas.accessibilityValue() as? String == nil)
        session.tool = .redact
        try assertOnly(Self.phone, hidden: Self.email)
        let beforeMove = try #require((canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }.first)
        var changed = session.document
        changed.items[0].shape = .redaction(Redaction(rect: Self.phone.coveringRect))
        step(session) { session.commit(changed, actionName: "Move") }
        #expect(!beforeMove.accessibilityPerformPress())
        try assertOnly(Self.email, hidden: Self.phone)
        session.undo()
        try assertOnly(Self.phone, hidden: Self.email)
        session.redo()
        try assertOnly(Self.email, hidden: Self.phone)
    }

    @Test func aSuggestionCroppedAwayIsNotOffered() async throws {
        let session = try makeSession(reads: ReadCounter())
        session.tool = .redact
        await waitForSuggestions(session)
        step(session) {
            var document = session.document
            document.canvas = CGRect(x: 0, y: 60, width: 400, height: 140)
            session.commit(document, actionName: "Crop")
        }
        #expect(session.openRedactionSuggestions == [Self.phone])
        // Redact All covers only what is left to see.
        step(session) { session.acceptAllRedactionSuggestions() }
        #expect(session.document.items.count == 1)
    }
}

extension RedactionSuggestionTests {
    @Test func aSuggestionPartlyCroppedIsCoveredOnlyWithinTheCrop() async throws {
        let session = try makeSession(reads: ReadCounter())
        session.tool = .redact
        await waitForSuggestions(session)
        step(session) {
            var document = session.document
            document.canvas = CGRect(x: 0, y: 0, width: 200, height: 200)
            session.commit(document, actionName: "Crop")
        }
        #expect(session.openRedactionSuggestions.count == 2)
        step(session) { session.acceptAllRedactionSuggestions() }
        for item in session.document.items {
            guard case .redaction(let redaction) = item.shape else { continue }
            #expect(redaction.rect.maxX <= 200, "\(redaction.rect)")
        }
        // What the crop keeps of them is covered.
        #expect(session.openRedactionSuggestions.isEmpty)
    }

    @Test func aReadingDroppedMidwayReadsAgainTheNextTime() async throws {
        let reads = ReadCounter()
        let session = try makeSession(reads: reads, delay: .milliseconds(150))
        session.tool = .redact
        #expect(session.isFindingRedactions)
        session.cancelReading()
        #expect(!session.isFindingRedactions)
        try? await Task.sleep(for: .milliseconds(250))
        // The dropped reading never lands.
        #expect(session.redactionSuggestions.isEmpty)
        session.tool = .arrow
        session.tool = .redact
        await waitForSuggestions(session)
        #expect(session.openRedactionSuggestions == [Self.email, Self.phone])
        #expect(await reads.value == 2)
    }

    @Test func aCanvasLeavingItsWindowDropsTheReading() async throws {
        let session = try makeSession(reads: ReadCounter(), delay: .milliseconds(150))
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        session.tool = .redact
        #expect(session.isFindingRedactions)
        canvas.removeFromSuperview()
        #expect(!session.isFindingRedactions)
    }

    @Test func aSuggestionsHelpTagNamesItsKindAndWhatAClickDoes() async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        session.tool = .redact
        await waitForSuggestions(session)
        // AppKit asks the owner through Objective-C; without the protocol it shows the view's description.
        #expect(canvas.responds(to: #selector(NSViewToolTipOwner.view(_:stringForToolTip:point:userData:))))
        let point = canvas.viewPoint(CGPoint(x: 150, y: 35))
        #expect(canvas.view(canvas, stringForToolTip: 0, point: point, userData: nil) == "Email address\nClick to redact")
    }

    @Test func voiceOverFindsEachSuggestionAsAButtonThatCoversIt() async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        session.tool = .redact
        await waitForSuggestions(session)
        let buttons = (canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }
        #expect(buttons.map { $0.accessibilityLabel() } == ["Email address, suggested redaction", "Phone number, suggested redaction"])
        #expect(buttons.allSatisfy { $0.accessibilityRole() == .button })
        // The count is the canvas's value, read after its label, so each string holds one count and takes its plural.
        #expect(canvas.accessibilityValue() as? String == "2 suggestions to redact")
        // Each sits where its outline is, on the screen.
        let frame = try #require(buttons.first).accessibilityFrame()
        #expect(frame.width > 0 && frame.height > 0)
        var pressed = false
        step(session) { pressed = buttons.last?.accessibilityPerformPress() ?? false }
        #expect(pressed)
        #expect(session.openRedactionSuggestions == [Self.email])
        #expect((canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }.count == 1)
    }

    @Test func escapingARedactionDrawnByHandBringsTheSuggestionsBack() async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        session.tool = .redact
        await waitForSuggestions(session)
        func shown() -> Int { (canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }.count }
        #expect(shown() == 2)
        // Drawn by hand, clear of them: the suggestions step aside.
        canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: CGPoint(x: 20, y: 150)))
        canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: CGPoint(x: 80, y: 190)))
        #expect(shown() == 0)
        // Escape abandons the redaction mid-drag: they come back, and stay when the button is let go.
        let escape = try key("\u{1b}", keyCode: 53, windowNumber: window.windowNumber)
        canvas.keyDown(with: escape)
        #expect(session.document.items.isEmpty)
        #expect(shown() == 2)
        canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: CGPoint(x: 80, y: 190)))
        #expect(shown() == 2)
    }

    @Test func drawingAManualRedactionKeepsToolRemainingSuggestionsAndRedactAll() async throws {
        let session = try makeSession(reads: ReadCounter())
        let (canvas, window) = mountCanvas(session)
        defer { window.close() }
        let capsule = StyleCapsule()
        func suggestionElements() -> [SuggestionElement] {
            (canvas.accessibilityChildren() ?? []).compactMap { $0 as? SuggestionElement }
        }
        func chipLabels() -> [String] {
            func walk(_ view: NSView) -> [CapsuleChip] {
                (view as? CapsuleChip).map { [$0] } ?? view.subviews.flatMap(walk)
            }
            return walk(capsule).compactMap { $0.accessibilityLabel() }
        }

        session.tool = .redact
        await waitForSuggestions(session)
        capsule.refresh(from: session, canvas: canvas)
        #expect(suggestionElements().count == 2)
        #expect(chipLabels().contains("Redact All (2)"))

        // Drag a manual redaction covering the email address: Redact stays in hand, the new redaction is
        // selected, and the remaining phone number suggestion plus Redact All (1) stay visible.
        try step(session) {
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: CGPoint(x: 90, y: 15)))
            canvas.mouseDragged(with: try canvas.documentMouse(.leftMouseDragged, at: CGPoint(x: 310, y: 55)))
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: CGPoint(x: 310, y: 55)))
        }
        let manual = try #require(session.document.items.first)
        #expect(session.tool == .redact)
        #expect(session.selection == [manual.id])
        #expect(session.openRedactionSuggestions == [Self.phone])
        #expect(suggestionElements().map { $0.accessibilityLabel() } == ["Phone number, suggested redaction"])
        #expect(canvas.accessibilityValue() as? String == "1 suggestion to redact")
        #expect(capsule.countsStaleSuggestions(of: session))

        capsule.refresh(from: session, canvas: canvas)
        #expect(!capsule.countsStaleSuggestions(of: session))
        #expect(chipLabels().contains("Delete"))
        #expect(chipLabels().contains("Redact All (1)"))

        // Even with Select in hand, selecting a redaction keeps open suggestions and Redact All visible;
        // deselecting hides them, and reselecting brings them back.
        session.tool = .select
        session.select([])
        #expect(suggestionElements().isEmpty)
        #expect((canvas.accessibilityValue() as? String) == nil)
        session.select([manual.id])
        #expect(session.currentKind == .redact)
        #expect(suggestionElements().count == 1)
        #expect(canvas.accessibilityValue() as? String == "1 suggestion to redact")
        capsule.refresh(from: session, canvas: canvas)
        #expect(chipLabels().contains("Delete"))
        #expect(chipLabels().contains("Redact All (1)"))

        // Clicking the remaining visible suggestion covers it.
        try step(session) {
            canvas.mouseDown(with: try canvas.documentMouse(.leftMouseDown, at: CGPoint(x: 150, y: 95)))
            canvas.mouseUp(with: try canvas.documentMouse(.leftMouseUp, at: CGPoint(x: 150, y: 95)))
        }
        #expect(session.document.items.count == 2)
        #expect(session.openRedactionSuggestions.isEmpty)
        #expect(suggestionElements().isEmpty)
    }
}

/// Counts calls from any task.
actor ReadCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
