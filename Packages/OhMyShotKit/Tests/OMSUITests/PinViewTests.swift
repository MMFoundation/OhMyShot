import AppKit
import CoreGraphics
import Foundation
import ImageIO
import OMSCore
import Testing
@testable import OMSUI

/// A pin session with its own preferences and archive, independent of every other session.
@MainActor
final class PinGroupFixture {
    private let suite = "OMSUITests-Groups-\(UUID().uuidString)"
    let settings: SettingsStore
    let archive = PinArchive(folder: FileManager.default.temporaryDirectory.appending(path: "PinGroups-\(UUID().uuidString)"))
    private var controllers: [PinController] = []

    init() throws {
        settings = SettingsStore(defaults: try #require(UserDefaults(suiteName: suite)))
        settings.pinsAppearInCaptures = true
        settings.pinsComeBack = true
    }

    func controller() -> PinController {
        let actions = PinController.Actions(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        let controller = PinController(settings: settings, actions: actions, archive: archive)
        controllers.append(controller)
        return controller
    }

    func finish() {
        settings.pinsComeBack = false
        for controller in controllers {
            controller.keepingChanged()
            controller.closeAll()
            controller.finishKeeping()
        }
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: archive.folder)
    }
}

@MainActor
struct PinViewTests {
    @Test func cornerButtonsTakeClicksOnlyWhileTheyShow() throws {
        // A one-line text card, where Close and More stand over the ends of the line.
        let content = PinController.Content.text("npm run dev")
        let view = PinView(content: content, appearance: PinAppearance(cornerRadius: 12, shadow: true, border: true))
        view.frame = CGRect(origin: .zero, size: PinWindow.baseSize(of: content))
        view.layout()
        let buttons = PinGeometry.cornerButtons(in: view.bounds.size, button: 24)
        let close = try #require(buttons.close)
        let more = try #require(buttons.more)
        // Faded out, they let the pin take the click, so it drags from there.
        for place in [close, more] {
            #expect(view.hitTest(CGPoint(x: place.midX, y: place.midY)) === view)
        }
        let entered = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        view.mouseEntered(with: entered)
        for place in [close, more] {
            #expect(view.hitTest(CGPoint(x: place.midX, y: place.midY)) is CardButton)
        }
    }

    #if DEBUG
    @Test func aPicturesTextTakesPressesOnlyWhereThereIsText() async throws {
        // A line of text near the top that starts at the left edge, and nothing below it.
        let image = try #require(Self.picture(size: CGSize(width: 600, height: 200)) {
            ("Capture Area and Pin keeps the capture in the history." as NSString).draw(
                at: CGPoint(x: 1, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
            )
        })
        // At its own size in points, whatever the screen's scale it was drawn at.
        let content = PinController.Content.image(image, scale: CGFloat(image.width) / 600)
        let view = PinView(content: content, appearance: PinAppearance(cornerRadius: 12, shadow: true, border: true), textReader: PinTextReader())
        // In a window, as a pin is, though never shown: out of one, VisionKit's hit queries go astray.
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: PinWindow.baseSize(of: content)), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = view
        view.layout()
        #expect(await view.debugReadText(selectAll: false) > 0)
        // The line spans about 22 to 54 pt from the top, so 162 pt from the bottom is on it.
        let onText = CGPoint(x: 160, y: 162)
        #expect(view.debugHasText(at: onText))
        #expect(view.hitTest(onText) !== view)
        // Below the line the pin takes the press and drags.
        let below = CGPoint(x: 300, y: 60)
        #expect(!view.debugHasText(at: below))
        #expect(view.hitTest(below) === view)
        // So it does on the text within 6 pt of the edge.
        let edge = CGPoint(x: 4, y: 162)
        #expect(view.debugHasText(at: edge))
        #expect(view.hitTest(edge) === view)

        let name = String(localized: "Copy Text", bundle: .module)
        func commandCount() -> Int { view.accessibilityCustomActions()?.filter { $0.name == name }.count ?? 0 }
        #expect(commandCount() == 1)
        let scale = CGFloat(image.width) / 600
        view.updateImage(image, scale: scale)
        #expect(commandCount() == 0)
        #expect(await view.debugReadText(selectAll: false) > 0)
        #expect(commandCount() == 1)
        let blank = try #require(Self.picture(size: CGSize(width: 600, height: 200)) {})
        view.updateImage(blank, scale: scale)
        #expect(await view.debugReadText(selectAll: false) == 0)
        #expect(commandCount() == 0)
    }
    #endif

    /// A white picture at 1 pixel per point with `draw` run in it, from its top left.
    private static func picture(size: CGSize, draw: @escaping () -> Void) -> CGImage? {
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            draw()
            return true
        }
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

extension PinViewTests {
    private static let appearance = PinAppearance(cornerRadius: 12, shadow: true, border: true)

    @Test func groupVisibilitySurvivesGlobalToggleEditingAndRelaunch() async throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()
        let image = try #require(Self.picture(size: CGSize(width: 120, height: 80)) {})
        let photo = controller.pin(image, scale: 1, origin: .clipboard)
        let text = controller.pin(text: "Reference")
        let color = controller.pin(color: try #require(PinColor.parse("#3366FF")))
        let one = try #require(controller.createGroup(named: " One ", moving: photo))
        let two = try #require(controller.createGroup(named: "Two", moving: color))
        controller.movePin(text, to: one)
        let pictureWindow = try #require(controller.window(for: photo))
        pictureWindow.transformImage(.rotateRight)
        pictureWindow.transformImage(.flipHorizontal)
        let revision = pictureWindow.pin.imageRevision
        #expect(revision != 0)
        pictureWindow.setZoom(1.25)
        pictureWindow.setOpacity(0.8)
        pictureWindow.setLocked(true)
        let colorWindow = try #require(controller.window(for: color))
        let onlyColor: Set<CGWindowID> = [CGWindowID(colorWindow.windowNumber)]
        controller.setGroupHidden(true, id: one)
        #expect(controller.capturedWindowIDs == onlyColor)
        #expect(!pictureWindow.isVisible && pictureWindow.lockBadgePanel?.isVisible == false)
        controller.setGroupHidden(false, id: one)
        controller.setGroupHidden(true, id: two)
        #expect(controller.capturedWindowIDs.count == 2 && pictureWindow.isVisible && !colorWindow.isVisible)
        controller.setHidden(true)
        #expect(controller.capturedWindowIDs.isEmpty)
        controller.setHidden(false)
        #expect(pictureWindow.isVisible && !colorWindow.isVisible && controller.capturedWindowIDs.count == 2)
        #expect(pictureWindow.isLocked && pictureWindow.lockBadgePanel?.parent === pictureWindow)
        fixture.settings.pinsAppearInCaptures = false
        #expect(controller.capturedWindowIDs.isEmpty)
        fixture.settings.pinsAppearInCaptures = true
        controller.setHidden(true)
        controller.finishKeeping()
        let manifest = try #require(fixture.archive.loadNow()?.0)
        #expect(manifest.pins.map(\.id) == [photo, text, color])
        #expect(manifest.pins.map(\.groupID) == [one, one, two])
        #expect(manifest.hidden && manifest.groups == controller.groups)
        let restored = fixture.controller()
        restored.restore()
        let deadline = ContinuousClock.now + .seconds(4)
        while restored.count < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(restored.count == 3 && restored.areHidden && restored.capturedWindowIDs.isEmpty)
        let picture = try #require(restored.window(for: photo))
        #expect(picture.groupID == one && picture.pin.imageRevision == revision && picture.isTransformed)
        #expect(picture.isLocked && picture.opacity == 0.8 && picture.zoom == 1.25)
        restored.setHidden(false)
        #expect(restored.capturedWindowIDs.count == 2 && restored.window(for: color)?.isVisible == false)
        restored.deleteGroup(two)
        #expect(restored.window(for: color)?.groupID == nil && restored.capturedWindowIDs.count == 3)
        #expect(restored.close(id: text))
        restored.deleteGroup(one)
        #expect(restored.restoreLastClosedPin())
        #expect(restored.window(for: text)?.groupID == nil && picture.groupID == nil)
    }

    @Test func groupMenusUseOneDestinationAndOfferManageCommandsToVoiceOverAndTheKeyboard() throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()
        let id = controller.pin(text: "Example")
        #expect(controller.createGroup(named: "  \n") == nil)
        #expect(controller.createGroup(named: PinGroup.ungrouped) == nil)
        let first = try #require(controller.createGroup(named: "  First  ", moving: id))
        let second = try #require(controller.createGroup(named: "Second"))
        #expect(controller.createGroup(named: "first") == nil)
        #expect(!controller.renameGroup(second, to: "First"))
        #expect(controller.renameGroup(first, to: "Design"))
        let window = try #require(controller.window(for: id))
        let view = try #require(window.contentView as? PinView)
        #expect((view.accessibilityValue() as? String)?.contains("Design") == true)
        let title = String(localized: "Move to Group", bundle: .module)
        #expect(view.accessibilityCustomActions()?.contains { $0.name == title } == true)
        let move = try #require(view.makeMenu().items.first { $0.title == title })
        func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "g", charactersIgnoringModifiers: "g",
                                         isARepeat: false, keyCode: 5))
        }
        let menu = try #require(move.submenu)
        let fromKeyboard = try #require(view.groupMenu(forKeyEquivalent: key([.command, .option])))
        #expect(fromKeyboard.items.map(\.title) == menu.items.map(\.title))
        #expect(try view.groupMenu(forKeyEquivalent: key(.command)) == nil)
        #expect(try view.groupMenu(forKeyEquivalent: key([.command, .shift])) == nil)
        #expect(move.toolTip?.contains("⌥⌘G") == true)
        #expect(menu.items.filter { $0.state == .on }.map(\.title) == ["Design"])
        #expect(menu.item(withTitle: String(localized: "Rename Group…", bundle: .module)) != nil)
        let status = try #require(controller.groupMenuEntries().first { $0.title == "Design" })
        let hide = try #require(status.children?().first)
        hide.perform()
        #expect(controller.capturedWindowIDs.isEmpty)
        controller.movePin(id, to: second)
        #expect(window.groupID == second && controller.capturedWindowIDs.count == 1)
        controller.movePin(id, to: UUID())
        #expect(window.groupID == second)
        controller.movePin(id, to: nil)
        #expect(controller.moveMenu(for: id).items.filter { $0.state == .on }.map(\.title) == [PinGroup.ungrouped])
    }

    @Test func disablingRestoreClearsGroupNamesAndStopsPendingWritesAndReads() async throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()
        let id = controller.pin(text: "Sample")
        let group = try #require(controller.createGroup(named: "Research", moving: id))
        controller.finishKeeping()
        #expect(fixture.archive.loadNow()?.0.groups?.first?.id == group)
        let next = fixture.controller()
        next.restore()
        // Finish reading while the callback is still waiting on this main-actor turn.
        fixture.archive.finish()
        fixture.settings.pinsComeBack = false
        controller.keepingChanged()
        next.keepingChanged()
        controller.setGroupHidden(true, id: group)
        controller.renameGroup(group, to: "Other")
        controller.finishKeeping()
        await Task.yield()
        next.finishKeeping()
        #expect(!FileManager.default.fileExists(atPath: fixture.archive.folder.path(percentEncoded: false)))
        #expect(controller.count == 1 && next.count == 0)
        #expect(controller.groups.first?.name == "Other")
    }

    @Test func quittingWhileRestoringKeepsEarlierPicturesAndNewPinsTogether() throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let image = try #require(Self.picture(size: CGSize(width: 100, height: 60)) {})
        let background = try ImageExporter.encoded(image, as: .png)
        let old = fixture.controller()
        let id = old.pin(image, scale: 1, origin: .capture(UUID()), onBackground: background)
        let group = try #require(old.createGroup(named: "Kept", moving: id))
        old.setHidden(true)
        old.finishKeeping()

        // Don't yield to the main actor between restore, the intervening changes and quit.
        let next = fixture.controller()
        next.restore()
        let new = next.pin(text: "Opened at launch")
        let added = try #require(next.createGroup(named: "New", moving: new))
        next.finishKeeping()
        #expect(next.count == 1)
        let (kept, pictures, backgrounds) = try #require(PinArchive(folder: fixture.archive.folder).loadNow())
        #expect(!kept.hidden && kept.pins.map(\.id) == [id, new])
        #expect(kept.groups?.map(\.id) == [group, added])
        #expect(kept.pins.map(\.groupID) == [group, added])
        #expect(pictures[id]?.width == image.width && backgrounds[id] == background)
    }

    /// A text card at `zoom` in its pin window, which is never shown.
    private func card(_ text: String, zoom: CGFloat = 1) throws -> (view: PinView, text: PinTextView) {
        let content = PinController.Content.text(text)
        let size = PinWindow.baseSize(of: content)
        let actions = PinController.Actions(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        let window = PinWindow(
            pin: PinController.Pin(id: UUID(), content: content, origin: .clipboard),
            frame: CGRect(x: 0, y: 0, width: size.width * zoom, height: size.height * zoom), zoom: zoom, appearance: Self.appearance, actions: actions
        )
        let view = try #require(window.contentView as? PinView)
        view.layout()
        return (view, try #require(view.textView))
    }

    /// A trackpad's scroll of `delta` points, up (positive) or down, at `point` in `view`, sent as the window sends it:
    /// to the view under the pointer. (The window drops a made-up scroll, which belongs to no window.)
    private static func scroll(by delta: Int32, at point: CGPoint, in view: PinView, flags: CGEventFlags = []) throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
        event.flags = flags
        try #require(view.hitTest(point)).scrollWheel(with: try #require(NSEvent(cgEvent: event)))
    }

    @Test func aPictureGoesOnlyAsTheAppHandsItOver() throws {
        let context = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let content = PinController.Content.image(try #require(context.makeImage()), scale: 1)
        let pin = PinController.Pin(id: UUID(), content: content, origin: .capture(UUID()))
        var actions = PinController.Actions(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        let frame = CGRect(origin: .zero, size: PinWindow.baseSize(of: content))
        // The app could not make the copy Settings ask for: the pin's own picture does not go in its place.
        actions.fileForDrag = { _ in nil }
        #expect(PinWindow(pin: pin, frame: frame, zoom: 1, appearance: Self.appearance, actions: actions).fileForDrag() == nil)
        // Left to itself, a pin hands over its own picture.
        actions.fileForDrag = nil
        let fallback = PinWindow(pin: pin, frame: frame, zoom: 1, appearance: Self.appearance, actions: actions)
        defer { fallback.tearDown() }
        let own = try #require(fallback.fileForDrag())
        #expect(FileManager.default.fileExists(atPath: own.path(percentEncoded: false)))
    }

    @Test func transformedFilePinHandsOverThePixelsShownByItsWindow() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Test.jpg")
        let image = try #require(Self.picture(size: CGSize(width: 120, height: 80)) {
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: 40, height: 30).fill()
        })
        try ImageExporter.encoded(image, as: .jpeg).write(to: file)
        let loaded = try #require(await PinController.Pin.loadFile(at: file, fallbackScale: 1))
        let pin = PinController.Pin(id: UUID(), content: .image(loaded.picture.image, scale: 1), origin: .file(file), sourceDigest: loaded.digest)
        let actions = PinController.Actions(
            copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in },
            fileForDrag: { $0.ownFile(in: folder) }
        )
        let window = PinWindow(pin: pin, frame: CGRect(origin: .zero, size: PinWindow.baseSize(of: pin.content)),
                               zoom: 1, appearance: Self.appearance, actions: actions)
        defer { window.tearDown() }
        #expect(window.fileForDrag()?.pathExtension == "jpg")
        for change in [PictureChange.rotateRight, .flipHorizontal, .flipVertical] {
            window.transformImage(change)
            let url = try #require(window.fileForDrag())
            guard case .image(let visible, _) = window.pin.content else {
                Issue.record("No picture")
                return
            }
            #expect(url.pathExtension == "png")
            #expect(try Data(contentsOf: url) == ImageExporter.encoded(visible, as: .png, pixelsPerPoint: 1))
        }
    }

    @Test func twoEditsOfOneCommittedPinCannotReuseEachOthersDragFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PinDrag-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = PinArchive(folder: folder.appending(path: "Pins"))
        let image = try #require(Self.picture(size: CGSize(width: 120, height: 80)) {})
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .clipboard)
        let frame = CGRect(origin: .zero, size: PinWindow.baseSize(of: pin.content))
        let record = try #require(PinArchive.Record(pin, frame: frame, zoom: 1, opacity: 1, locked: false))
        archive.save(.init(hidden: false, pins: [record]), pictures: [pin.id: image], waits: true)
        let actions = PinController.Actions(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        func exportAfterRelaunch(_ change: PictureChange) throws -> URL {
            let (manifest, pictures, _) = try #require(archive.loadNow())
            let reopened = try #require(manifest.pins.first?.pin(picture: pictures[pin.id]))
            #expect(reopened.imageRevision == 0)
            let window = PinWindow(pin: reopened, frame: frame, zoom: 1, appearance: Self.appearance, actions: actions)
            defer { window.tearDown() }
            window.transformImage(change)
            return try ExportedFiles.file(forPin: pin.id, revision: window.pin.imageRevision, named: "Pin", pixelsPerPoint: 1,
                                          output: .standard, in: folder.appending(path: "Exports")) {
                guard case .image(let transformed, _) = window.pin.content else { throw ImageExporter.ExportError.cannotRead }
                return transformed
            }
        }
        let rotated = try exportAfterRelaunch(.rotateRight)
        // The first export survived, but the first edit's manifest was never written.
        let flipped = try exportAfterRelaunch(.flipHorizontal)
        #expect(rotated != flipped)
        #expect(ImageLoader.load(contentsOf: rotated)?.image.width == image.height)
        #expect(ImageLoader.load(contentsOf: flipped)?.image.width == image.width)
    }

    /// A picture resized in the editor to fewer pixels than points pins at the size the editor shows it; a scale that is
    /// none at all pins at one point a pixel.
    @Test func aPictureKeepsAScaleBelowOne() throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let pins = fixture.controller()
        let image = try #require(Self.picture(size: CGSize(width: 200, height: 100)) {})

        let resized = pins.pin(image, scale: 0.5, origin: .clipboard)
        let unknown = pins.pin(image, scale: 0, origin: .clipboard)

        // The picture has as many pixels as the screen it was drawn for gives it.
        let pixels = CGSize(width: image.width, height: image.height)
        #expect(pins.window(for: resized)?.baseSize == CGSize(width: pixels.width * 2, height: pixels.height * 2))
        #expect(pins.window(for: unknown)?.baseSize == pixels)
    }

    @Test func aCardsTextBreaksWhereItsSizeWasMeasured() throws {
        for text in [
            "npm run dev",
            "Quick Access keeps every capture one click away. The text in a capture can be copied, edited, and searched, and a long line wraps where the card is widest.",
            "截图完成后，卡片会出现在屏幕左下角，可以直接拖到其他应用里。按住 Option 再松开鼠标，就能在面板里查看和编辑识别出的文字。",
            "func main() {\n    let pins = PinController()\n    pins.pinClipboard()\n}",
        ] {
            let (_, textView) = try card(text)
            let layout = try #require(textView.layoutManager), container = try #require(textView.textContainer)
            let used = layout.usedRect(for: container)
            let measured = PinText.textSize(for: text)
            #expect(ceil(used.height) == measured.height, "\(text.prefix(12)): \(used) vs \(measured)")
            #expect(used.width <= measured.width + 0.5, "\(text.prefix(12)): \(used) vs \(measured)")
        }
    }

    @Test func aLongCardCapsWindowHeightAtThirtyLinesAndScrollsAllLines() throws {
        let text = (1...45).map { "Line \($0) of the log" }.joined(separator: "\n")
        let (view, textView) = try card(text)
        let scrollView = try #require(view.textScrollView)
        let layout = try #require(textView.layoutManager), container = try #require(textView.textContainer)
        var lines = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in lines += 1 }
        // Initial card height stays capped at 30 lines, while all 45 lines lay out and scroll smoothly inside.
        #expect(lines == 45)
        #expect(view.bounds.height == PinText.cardSize(for: text).height)
        #expect(scrollView.canScrollVertically)
        #expect(textView.frame.height > scrollView.contentView.bounds.height)
    }

    @Test func aLongCardScrollsItsTextWhereverThePointerIsAndZoomsOnlyWithCommand() throws {
        // Short lines between long ones, so much of the card lies beside its text.
        let text = (1...45).map { $0.isMultiple(of: 2) ? "Line \($0)" : "Line \($0) of the log, longer than the next one" }.joined(separator: "\n")
        let (view, textView) = try card(text)
        let pin = try #require(view.pinWindow)
        let layout = try #require(textView.layoutManager), container = try #require(textView.textContainer)
        let shortLine = layout.boundingRect(
            forGlyphRange: layout.glyphRange(forCharacterRange: (text as NSString).range(of: "Line 2"), actualCharacterRange: nil), in: container
        )
        // Past the end of a short line and in the padding, where a press goes to the pin and drags it, and on the text.
        let pastLine = view.convert(CGPoint(x: shortLine.maxX + 40, y: shortLine.midY), from: textView)
        let beside = CGPoint(x: PinText.padding.width / 2 + 2, y: view.bounds.midY)
        let onText = CGPoint(x: PinText.padding.width + 20, y: view.bounds.midY)
        #expect(view.hitTest(pastLine) === view && view.hitTest(beside) === view && view.hitTest(onText) === textView)
        // A plain scroll is the text's wherever it lands: the scroll view moves the text on a later pass of the run loop.
        for point in [pastLine, beside, onText] {
            try Self.scroll(by: -30, at: point, in: view)
            #expect(pin.zoom == 1)
        }
        // ⌘ zooms it and ⌥ fades it, as any pin.
        try Self.scroll(by: 30, at: beside, in: view, flags: .maskCommand)
        #expect(pin.zoom > 1)
        try Self.scroll(by: -30, at: beside, in: view, flags: .maskAlternate)
        #expect(pin.opacity < 1)
    }

    @Test func aShortCardZoomsAsItScrolls() throws {
        let (view, _) = try card("npm run dev")
        let pin = try #require(view.pinWindow)
        try Self.scroll(by: 30, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY), in: view)
        #expect(pin.zoom > 1)
    }

    @Test func textPinDetectsClickableHTTPLinksWhilePreservingCommandDrag() throws {
        let text = "Visit https://example.com/docs for help."
        let (view, textView) = try card(text)
        let layout = try #require(textView.layoutManager), container = try #require(textView.textContainer)
        let linkRange = (text as NSString).range(of: "https://example.com/docs")
        let glyphRange = layout.glyphRange(forCharacterRange: linkRange, actualCharacterRange: nil)
        let linkRect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
        let linkCenter = CGPoint(x: linkRect.midX, y: linkRect.midY)
        #expect(textView.linkURL(at: linkCenter)?.absoluteString == "https://example.com/docs")

        let plainRange = (text as NSString).range(of: "Visit")
        let plainGlyphs = layout.glyphRange(forCharacterRange: plainRange, actualCharacterRange: nil)
        let plainRect = layout.boundingRect(forGlyphRange: plainGlyphs, in: container)
        #expect(textView.linkURL(at: CGPoint(x: plainRect.midX, y: plainRect.midY)) == nil)

        // Holding Command over a link lets the pin take the drag instead of opening the link.
        let inPin = view.convert(linkCenter, from: textView)
        #expect(view.takesTextPress(at: inPin, modifiers: []))
        #expect(!view.takesTextPress(at: inPin, modifiers: .command))
    }

    @Test func aCardsTextTakesPressesOnlyOnItsLines() throws {
        let (view, textView) = try card("Quick Access keeps every capture one click away.")
        // The pin's coordinates are y-up: the line is in the middle of the card's height.
        let middle = view.bounds.midY
        #expect(view.hitTest(CGPoint(x: PinText.padding.width + 30, y: middle)) === textView)
        // In the padding beside the text, and within 6 pt of the edge, the pin takes the press and drags.
        #expect(view.hitTest(CGPoint(x: PinText.padding.width / 2 + 2, y: middle)) === view)
        #expect(view.hitTest(CGPoint(x: 3, y: middle)) === view)
        // Past the end of a short line, too.
        let (short, _) = try card("npm run dev\nand a second, longer line that sets the card's width")
        #expect(short.hitTest(CGPoint(x: short.bounds.maxX - PinText.padding.width - 20, y: short.bounds.maxY - PinText.padding.height - 6)) === short)
    }

    @Test func atAZoomItsTextStillTakesPressesWhereItIs() throws {
        let (view, textView) = try card("Quick Access keeps every capture one click away.", zoom: 2)
        #expect(textView.bounds.width == textView.frame.width / 2)
        #expect(view.hitTest(CGPoint(x: (PinText.padding.width + 30) * 2, y: view.bounds.midY)) === textView)
    }

    @Test func copyingASelectionTakesOnlyHighlightedText() {
        let full = "first line\nsecond line\n\n"
        let shown = "first line\nsecond line"
        #expect(PinText.copied(selecting: NSRange(location: 6, length: 4), in: shown, of: full) == "line")
        #expect(PinText.copied(selecting: NSRange(location: 0, length: (shown as NSString).length), in: shown, of: full) == shown)
        #expect(PinText.copied(selecting: NSRange(location: 3, length: 0), in: shown, of: full) == nil)
    }

    @Test func previewSelectionNeverIncludesHiddenSuffix() throws {
        let prefix = String(repeating: "x", count: PinText.maxScrollableCharacters)
        let (view, text) = try card(prefix + "DO-NOT-COPY")
        text.selectAll(nil)
        #expect(text.isTruncated && text.selectionToCopy == prefix)
        #expect(view.makeMenu().items.prefix(3).map(\.title) == ["Copy Selection", "Copy All Text", "Select Preview"])
        #expect(view.accessibilityLabel()?.contains("DO-NOT-COPY") != true)
        let lines = String(repeating: "first\n", count: 40) + "line forty-one"
        let (shorter, _) = try card(lines)
        #expect(shorter.accessibilityLabel()?.contains("line forty-one") == true)
    }

    @Test func bulkCloseOnlyAsksBeyondTheRestoreBudget() throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()
        var calls: [Int] = []
        controller.confirmPinLoss = { calls.append($0); return .cancel }
        for i in 0..<5 { controller.pin(text: "Pin \(i)") }
        controller.requestCloseAll()
        #expect(calls.isEmpty && controller.isEmpty && controller.canRestoreClosedPin)
        for i in 0..<6 { controller.pin(text: "Pin \(i)") }
        controller.setHidden(true)
        controller.requestCloseAll()
        #expect(calls == [6] && controller.count == 6)
        controller.confirmPinLoss = { calls.append($0); return .hide }
        controller.setHidden(false)
        controller.requestCloseAll()
        #expect(controller.areHidden && controller.count == 6)
        controller.confirmPinLoss = { calls.append($0); return .discard }
        controller.requestCloseAll()
        #expect(calls == [6, 6, 6] && controller.isEmpty)
    }

    @Test func preloadUsesActualPNGSizeAndNeverChangesAnOversizedGroupWithoutConsent() async throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()
        var prompts: [Int] = []
        controller.confirmPinLoss = { prompts.append($0); return .cancel }
        let picture = try #require(Self.picture(size: CGSize(width: 8, height: 12)) {})
        let id = controller.pin(picture, scale: 1, origin: .clipboard)
        controller.requestCloseAll()
        try await requireEventually { controller.pendingCloses.isEmpty }
        #expect(prompts.isEmpty && controller.isEmpty && controller.restoreLastClosedPin())
        #expect(controller.window(for: id) != nil)
        _ = controller.pin(picture, scale: 1, origin: .clipboard, onBackground: Data(repeating: 0, count: PinController.closedByteLimit))
        controller.requestCloseAll()
        try await requireEventually { controller.pendingCloses.isEmpty }
        #expect(prompts == [2] && controller.count == 2)
        #expect(controller.closedBytes <= PinController.closedByteLimit)
    }

    @Test func theMenuCopiesTheSelectionOrAllOfTheText() throws {
        let (view, textView) = try card("Quick Access keeps every capture one click away.")
        #expect(view.makeMenu().items.prefix(2).map(\.title) == ["Copy Text", "Select All Text"])
        textView.setSelectedRange(NSRange(location: 6, length: 6))
        #expect(view.makeMenu().items.prefix(3).map(\.title) == ["Copy", "Copy All Text", "Select All Text"])
        #expect(textView.selectionToCopy == "Access")
        // Over the text, after the text's own menu: the whole text, without ⌘C, which copies the selection.
        let after = try #require(view.makeMenu(afterLiveText: true).items.first)
        #expect(after.title == "Copy All Text" && after.keyEquivalent.isEmpty)
        // A right-click on the text gets the text's own menu with the pin's after it.
        let window = try #require(view.window)
        let onText = view.convert(CGPoint(x: PinText.padding.width + 30, y: view.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: onText, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let titles = try #require(textView.menu(for: click)).items.map(\.title)
        #expect(titles.contains("Copy All Text") && titles.last == "Close All Pins", "\(titles)")
    }

    @Test func lockedPinProvidesClickableUnlockBadgeAndCornerDragResizesWindow() throws {
        let (view, _) = try card("Quick Access keeps every capture one click away.")
        let pin = try #require(view.pinWindow)
        let originalFrame = pin.frame

        // Dragging bottomRight corner scales the pin proportionally around topLeft.
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: originalFrame.width - 3, y: 3), modifierFlags: [], timestamp: 0,
            windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let dragged = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged, location: CGPoint(x: originalFrame.width * 1.5, y: -originalFrame.height * 0.5), modifierFlags: [], timestamp: 0,
            windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: CGPoint(x: originalFrame.width * 1.5, y: -originalFrame.height * 0.5), modifierFlags: [], timestamp: 0,
            windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        view.mouseDown(with: down)
        view.mouseDragged(with: dragged)
        view.mouseUp(with: up)
        #expect(abs(pin.zoom - 1.5) < 0.01)

        // Locking sets ignoresMouseEvents on main window, keeps PinView.lockMark hidden (sole badge is lockBadgePanel),
        // and clicking the badge panel button unlocks this pin alone.
        pin.setLocked(true)
        #expect(pin.isLocked && pin.ignoresMouseEvents)
        #expect(view.lockMark.isHidden)
        let badgePanel = try #require(pin.lockBadgePanel)
        #expect(!badgePanel.ignoresMouseEvents)
        let badgeButton = try #require(badgePanel.contentView as? CardButton)
        badgeButton.sendAction(badgeButton.action, to: badgeButton.target)
        #expect(!pin.isLocked && !pin.ignoresMouseEvents && pin.lockBadgePanel == nil)

        // Double-clicking on non-text area toggles between 100% and previous zoom (1.5x).
        let doubleClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 4, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1
        ))
        view.mouseDown(with: doubleClick)
        #expect(abs(pin.zoom - 1.0) < 0.01)
        view.mouseDown(with: doubleClick)
        #expect(abs(pin.zoom - 1.5) < 0.01)
    }

    @Test func zoomingOutAPinFittedBelowTheSmallestZoomLeavesItAsItIs() throws {
        let (view, _) = try card("npm run dev", zoom: 0.05)
        let pin = try #require(view.pinWindow)
        let frame = pin.frame
        pin.setZoom(pin.zoom / 1.25)
        #expect(pin.zoom == 0.05 && pin.frame == frame)
        let anchor = CGPoint(x: frame.midX, y: frame.midY)
        pin.toggleZoom(around: anchor)
        #expect(pin.zoom == 1)
        pin.toggleZoom(around: anchor)
        #expect(pin.zoom == 0.05)
        #expect(abs(pin.frame.midX - anchor.x) <= 1 && abs(pin.frame.midY - anchor.y) <= 1)
        pin.setZoom(0.08)
        #expect(pin.zoom == 0.08)
    }

    @Test func aClickBringsThePinInFrontOfTheOthers() throws {
        let (view, _) = try card("npm run dev")
        let pin = try #require(view.pinWindow)
        var raised: [PinWindow] = []
        pin.onRaise = { raised.append($0) }
        // At its bottom right corner, where a press only begins a resize.
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: pin.frame.width - 3, y: 3), modifierFlags: [], timestamp: 0,
            windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        pin.sendEvent(down)
        #expect(raised.count == 1 && raised.first === pin)
    }

    @Test func optionAndCommandSuppressTextPressForDragging() throws {
        let (view, _) = try card("Quick Access keeps every capture one click away.")
        let onText = CGPoint(x: PinText.padding.width + 30, y: view.bounds.midY)
        #expect(view.takesTextPress(at: onText, modifiers: []))
        #expect(!view.takesTextPress(at: onText, modifiers: .option))
        #expect(!view.takesTextPress(at: onText, modifiers: .command))
    }

    @Test func pinMenuIncludesShortcutsAndHintsAndSupportsInAppDrag() throws {
        let image = try #require(Self.picture(size: CGSize(width: 200, height: 120)) {})
        let content = PinController.Content.image(image, scale: 2)
        let size = PinWindow.baseSize(of: content)
        let actions = PinController.Actions(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        let window = PinWindow(
            pin: PinController.Pin(id: UUID(), content: content, origin: .clipboard),
            frame: CGRect(origin: .zero, size: size), zoom: 1, appearance: Self.appearance, actions: actions
        )
        defer { window.tearDown() }
        let view = try #require(window.contentView as? PinView)
        let menu = view.makeMenu()
        #expect(menu.items.last?.title == "Close All Pins")
        #expect(menu.items.first { $0.title == "Annotate…" }?.keyEquivalent == "e")
        #expect(menu.items.first { $0.title == "Recognize Text…" }?.keyEquivalent == "t")
        #expect(menu.items.first { $0.title == "Lock" }?.keyEquivalent == "l")
        #expect(menu.items.first { $0.title == "Close All Pins" }?.keyEquivalentModifierMask == [.command, .option])

        // Dragging a picture pin writes a Retina-DPI file under ExportedFiles and cleans it up on tearDown.
        let dragURL = try #require(window.fileForDrag())
        #expect(FileManager.default.fileExists(atPath: dragURL.path(percentEncoded: false)))
        let source = try #require(CGImageSourceCreateWithURL(dragURL as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue == 144)

        // Updating image refreshes baseSize and removes stale drag file.
        let wider = try #require(Self.picture(size: CGSize(width: 400, height: 120)) {})
        window.updateImage(wider, scale: 2)
        #expect(window.baseSize == CGSize(width: CGFloat(wider.width) / 2, height: CGFloat(wider.height) / 2))
        #expect(!FileManager.default.fileExists(atPath: dragURL.path(percentEncoded: false)))

        // Locking and tearing down removes lockBadgePanel cleanly.
        window.setLocked(true)
        #expect(window.lockBadgePanel != nil)
        window.tearDown()
        #expect(window.lockBadgePanel == nil)
    }

    @Test func pinGeometryClampsCascadeAndRescuesDisconnectedPins() {
        let visible = CGRect(x: 0, y: 0, width: 300, height: 200)
        let first = CGRect(x: 240, y: 10, width: 50, height: 50)
        let second = PinGeometry.cascaded(first, avoiding: [first], in: visible)
        #expect(second != first && visible.contains(second))

        let screens = [(frame: visible, visible: visible)]
        let offscreen = CGRect(x: 2500, y: 400, width: 120, height: 80)
        #expect(PinGeometry.recovered(offscreen, on: screens) == CGRect(x: 180, y: 120, width: 120, height: 80))
        #expect(PinGeometry.recovered(first, on: screens) == nil)
        let left = visible.offsetBy(dx: -300, dy: -100)
        let oversized = CGRect(x: -1200, y: 400, width: 450, height: 300)
        #expect(PinGeometry.recovered(oversized, on: screens + [(left, left)]) == CGRect(x: -300, y: -200, width: 450, height: 300))
    }

    @Test(arguments: [true, false])
    func closeAllCancelsPictureUndoBeforeEncodingFinishes(anotherWindow: Bool) async throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()
        if anotherWindow { controller.pin(text: "Still open") }
        let image = try #require(Self.picture(size: CGSize(width: 120, height: 80)) {})
        let id = controller.pin(image, scale: 1, origin: .clipboard)
        #expect(controller.close(id: id))
        #expect(controller.restoreLastClosedPin())
        let pending = try #require(controller.pendingRestores[id])
        controller.closeAll()
        await pending.value
        #expect(controller.isEmpty && controller.pendingRestores.isEmpty)
        controller.finishKeeping()
        #expect(fixture.archive.loadNow() == nil)
    }

    @Test func pinControllerRestoresUpToFiveRecentlyClosedPinsLIFOWithState() throws {
        let fixture = try PinGroupFixture()
        defer { fixture.finish() }
        let controller = fixture.controller()

        #expect(!controller.canRestoreClosedPin)
        #expect(!controller.restoreLastClosedPin())

        // Open and close 6 pins; only the 5 most recently closed are retained.
        for index in 1...6 {
            let id = controller.pin(text: "Pin \(index)")
            let window = try #require(controller.window(for: id))
            window.setOpacity(CGFloat(index) * 0.1 + 0.3)
            if index == 6 {
                window.toggleShadow()
                window.toggleBorder()
            }
            #expect(controller.close(id: id))
        }
        #expect(controller.isEmpty)
        #expect(controller.canRestoreClosedPin)

        // First restore returns pin 6 with its opacity and shadow/border overrides preserved.
        #expect(controller.restoreLastClosedPin())
        let restored6 = try #require(controller.newestWindow)
        if case .text(let value) = restored6.pin.content {
            #expect(value == "Pin 6")
        } else {
            Issue.record("Expected text pin")
        }
        #expect(abs(restored6.opacity - 0.9) < 0.01)
        #expect(restored6.shadowOverride != nil)
        #expect(restored6.borderOverride != nil)

        // Remaining 4 restores return pins 5, 4, 3, 2 in LIFO order; pin 1 was evicted past the cap of 5.
        for expected in [5, 4, 3, 2] {
            #expect(controller.restoreLastClosedPin())
            let restored = try #require(controller.newestWindow)
            if case .text(let value) = restored.pin.content {
                #expect(value == "Pin \(expected)")
            } else {
                Issue.record("Expected text pin \(expected)")
            }
        }
        #expect(!controller.canRestoreClosedPin)
        #expect(!controller.restoreLastClosedPin())
    }

    @Test func imagePinTransformsShadowBorderOverridesTranslateAndColorCopyFormats() throws {
        let image = try #require(Self.picture(size: CGSize(width: 200, height: 120)) {
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: 20, height: 20).fill()
        })
        let content = PinController.Content.image(image, scale: 2)
        var translatedPins: [UUID] = []
        let actions = PinController.Actions(
            copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in },
            translate: { translatedPins.append($0.id) }
        )
        let pin = PinController.Pin(id: UUID(), content: content, origin: .clipboard)
        let window = PinWindow(
            pin: pin, frame: CGRect(origin: .zero, size: PinWindow.baseSize(of: content)),
            zoom: 1, appearance: Self.appearance, actions: actions
        )
        defer { window.tearDown() }
        let view = try #require(window.contentView as? PinView)

        let menu = view.makeMenu()
        #expect(menu.items.contains { $0.title == "Translate…" })
        let transformSubmenu = try #require(menu.items.first { $0.title == "Transform" }?.submenu)
        #expect(transformSubmenu.items.compactMap { $0.isSeparatorItem ? nil : $0.title } == [
            "Rotate Left", "Rotate Right", "Flip Horizontal", "Flip Vertical",
        ])
        let shadowItem = try #require(menu.items.first { $0.title == "Shadow" })
        let borderItem = try #require(menu.items.first { $0.title == "Border" })
        #expect(shadowItem.state == .on && borderItem.state == .on)

        // Translate invokes action.
        window.translatePin()
        #expect(translatedPins == [pin.id])

        // Follow the marked top-left corner in the actual pixels after each change.
        func isMarked(right: Bool, bottom: Bool) throws -> Bool {
            guard case .image(let visible, _) = window.pin.content else { return false }
            let corner = CGRect(x: right ? visible.width - 3 : 2, y: bottom ? visible.height - 3 : 2, width: 1, height: 1)
            let pixel = try #require(visible.cropping(to: corner))
            let color = try #require(NSBitmapImageRep(cgImage: pixel).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
            return color.redComponent < 0.1
        }
        #expect(try isMarked(right: false, bottom: false))
        let beforeSize = window.baseSize
        window.transformImage(.rotateRight)
        #expect(window.baseSize == CGSize(width: beforeSize.height, height: beforeSize.width))
        #expect(window.isTransformed)
        #expect(try isMarked(right: true, bottom: false))
        window.transformImage(.flipHorizontal)
        #expect(try isMarked(right: false, bottom: false))
        window.transformImage(.flipVertical)
        #expect(try isMarked(right: false, bottom: true))

        // Per-pin Shadow and Border overrides survive global appearance updates.
        window.toggleShadow()
        window.toggleBorder()
        #expect(!window.showsShadow && !window.showsBorder)
        window.apply(PinAppearance(cornerRadius: 8, shadow: true, border: true))
        #expect(!window.showsShadow && !window.showsBorder)
        #expect(window.resolvedAppearance.cornerRadius == 8)

        // Color pin exposes Copy Format submenu with all ColorFormat options.
        let color = try #require(PinColor.parse("#3366FF"))
        let colorContent = PinController.Content.color(color)
        let colorWindow = PinWindow(
            pin: PinController.Pin(id: UUID(), content: colorContent, origin: .clipboard),
            frame: CGRect(origin: .zero, size: PinWindow.baseSize(of: colorContent)),
            zoom: 1, appearance: Self.appearance, actions: actions
        )
        defer { colorWindow.tearDown() }
        let colorView = try #require(colorWindow.contentView as? PinView)
        let copyFormatMenu = try #require(colorView.makeMenu().items.first { $0.title == "Copy Format" }?.submenu)
        #expect(copyFormatMenu.items.map(\.title) == ColorFormat.allCases.map(\.title))
    }
}
