import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

/// What is kept of the pins for the next launch, in a folder of the test's own.
@MainActor
struct PinArchiveTests {
    private func archive() -> PinArchive {
        PinArchive(folder: FileManager.default.temporaryDirectory.appending(path: "PinArchiveTests-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    private func picture(width: Int = 6, height: Int = 4) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func record(_ pin: PinController.Pin, x: CGFloat = 10) throws -> PinArchive.Record {
        try #require(PinArchive.Record(pin, frame: CGRect(x: x, y: 20, width: 300, height: 200), zoom: 1.5, opacity: 0.6, locked: true))
    }

    @Test func everyKindComesBackAsItWas() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let p3 = try #require(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [1, 0, 0, 0.5]))
        let pins = [
            PinController.Pin(id: UUID(), content: .image(image, scale: 2), origin: .capture(UUID())),
            PinController.Pin(id: UUID(), content: .text("npm run dev"), origin: .clipboard),
            PinController.Pin(id: UUID(), content: .color(try #require(PinColor(p3))), origin: .file(URL(filePath: "/tmp/a b.png"))),
        ]
        let manifest = PinArchive.Manifest(hidden: true, pins: try pins.enumerated().map { try record($1, x: CGFloat($0) * 100) })
        archive.keepPicture(image, id: pins[0].id)
        archive.save(manifest)

        let (loaded, pictures, _) = try #require(archive.loadNow())
        #expect(loaded == manifest)
        let kept = try #require(pictures[pins[0].id])
        #expect(kept.width == 6 && kept.height == 4)
        guard case .image(_, let scale) = loaded.pins[0].pinContent(picture: kept) else { Issue.record("not a picture"); return }
        #expect(scale == 2)
        guard case .text("npm run dev") = loaded.pins[1].pinContent(picture: nil) else { Issue.record("not the text"); return }
        guard case .color(let color) = loaded.pins[2].pinContent(picture: nil) else { Issue.record("not a color"); return }
        // A Display P3 color comes back in Display P3, not clamped to sRGB.
        #expect(color.original.colorSpace?.name == CGColorSpace.displayP3)
        #expect(color.hex == (try #require(PinColor(p3))).hex)
    }

    @Test func groupMembershipAndVisibilityRoundTripWithoutChangingThePicturesOrTheirOrder() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let picturePin = PinController.Pin(
            id: UUID(), content: .image(image, scale: 2), origin: .clipboard, imageRevision: 7, sourceDigest: Data([1, 2])
        )
        let text = PinController.Pin(id: UUID(), content: .text("Sample"), origin: .clipboard)
        let group = PinGroup(name: "Research", isHidden: true)
        var back = try record(picturePin)
        back.groupID = group.id
        back.isTransformed = true
        let front = try record(text)
        let manifest = PinArchive.Manifest(hidden: false, pins: [back, front], groups: [group])
        archive.save(manifest, pictures: [picturePin.id: image], waits: true)
        let (reopened, pictures, _) = try #require(archive.loadNow())
        #expect(reopened == manifest)
        #expect(pictures[picturePin.id]?.width == image.width)
        let list = archive.folder.appending(path: "Pins.json")
        var prior = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: list)) as? [String: Any])
        prior["groups"] = nil
        var pins = try #require(prior["pins"] as? [[String: Any]])
        pins[0]["groupID"] = nil
        prior["pins"] = pins
        try JSONSerialization.data(withJSONObject: prior).write(to: list)
        let (legacy, oldPictures, _) = try #require(archive.loadNow())
        #expect(legacy.groups == nil && legacy.pins.allSatisfy { $0.groupID == nil })
        back.groupID = nil
        #expect(legacy.pins == [back, front])
        #expect(oldPictures[picturePin.id]?.width == image.width)
        archive.save(.init(hidden: false, pins: [], groups: [group]), waits: true)
        #expect(!FileManager.default.fileExists(atPath: archive.folder.path(percentEncoded: false)))
    }

    @Test func aPinComesBackPinnedWhenItWasWithItsCaptureOnItsBackground() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        // To the fraction of a second, which an ISO 8601 date drops: Capture Area and Pin writes its capture's file just before.
        let pinnedAt = Date(timeIntervalSinceReferenceDate: 785_000_000.375)
        let onBackground = Data("its capture on its background, as the history kept it".utf8)
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 2), origin: .capture(UUID()), pinnedAt: pinnedAt, onBackground: onBackground)
        archive.keepPicture(image, onBackground: onBackground, id: pin.id)
        archive.save(PinArchive.Manifest(hidden: false, pins: [try record(pin)]), waits: true)

        let (manifest, pictures, kept) = try #require(archive.loadNow())
        let back = try #require(manifest.pins.first?.pin(picture: pictures[pin.id], onBackground: kept[pin.id]))
        #expect(back.pinnedAt == pinnedAt && back.onBackground == onBackground)
        // Its capture, marked up after it was pinned and before the app quit, holds a picture other than the pin's.
        #expect(back.shows(fileChangedAt: pinnedAt.addingTimeInterval(-0.25)))
        #expect(!back.shows(fileChangedAt: pinnedAt.addingTimeInterval(0.25)))
    }

    @Test func aReplacementKeepsTheCommittedBackgroundUntilItsOwnManifestIsWritten() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture(), replacement = try picture(width: 9)
        let background = try ImageExporter.encoded(picture(width: 12), as: .png)
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .capture(UUID()), onBackground: background)
        let original = try record(pin)
        archive.save(.init(hidden: false, pins: [original]), pictures: [pin.id: image], onBackground: [pin.id: background], waits: true)
        archive.keepPicture(replacement, id: pin.id, revision: 1)
        archive.finish()

        // Relaunch after writing the replacement PNG, before its manifest was committed.
        let next = PinArchive(folder: archive.folder)
        let (prior, images, backgrounds) = try #require(next.loadNow())
        #expect(prior.pins == [original] && images[pin.id]?.width == image.width)
        #expect(backgrounds[pin.id] == background)

        var edited = original
        edited.imageRevision = 1
        edited.requiresBackground = false
        let blocked = archive.folder.appending(path: "\(pin.id.uuidString)-1.png")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        next.save(.init(hidden: false, pins: [edited]), pictures: [pin.id: replacement], waits: true)
        let (unchanged, _, afterFailure) = try #require(next.loadNow())
        #expect(unchanged.pins == [original] && afterFailure[pin.id] == background)
        try? FileManager.default.removeItem(at: blocked)
        next.save(.init(hidden: false, pins: [edited]), pictures: [pin.id: replacement], waits: true)
        let sidecar = archive.folder.appending(path: "\(pin.id.uuidString)-background.png")
        #expect(!FileManager.default.fileExists(atPath: sidecar.path))
        // Even if cleanup failed, the explicit flag wins over a stale background.
        try background.write(to: sidecar)
        let (saved, visible, stale) = try #require(next.loadNow())
        #expect(saved.pins == [edited] && visible[pin.id]?.width == replacement.width)
        #expect(stale[pin.id] == nil && edited.pin(picture: visible[pin.id], onBackground: background)?.onBackground == nil)

        // Older archives inferred the flag from the sidecar.
        edited.requiresBackground = nil
        try background.write(to: sidecar)
        next.save(.init(hidden: false, pins: [edited]), waits: true)
        let (legacy, pictures, kept) = try #require(next.loadNow())
        let restored = try #require(legacy.pins.first?.pin(picture: pictures[pin.id], onBackground: kept[pin.id]))
        #expect(restored.requiresBackground && restored.onBackground == background)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sidecar.path)
        let (unreadable, _, missing) = try #require(next.loadNow())
        #expect(unreadable.pins.first?.requiresBackground == true && missing[pin.id] == nil)
        next.save(unreadable, waits: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecar.path)
        #expect(try #require(next.loadNow()).2[pin.id] == background)
    }

    @Test func invalidStoredPictureScalesFallBackWithoutChangingHealthyPins() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let records = try [CGFloat(0), -1, 1e-300, 1e-30, 0.5, 2].map { scale in
            try record(PinController.Pin(id: UUID(), content: .image(image, scale: scale), origin: .clipboard))
        }
        archive.save(.init(hidden: false, pins: records), pictures: Dictionary(uniqueKeysWithValues: records.map { ($0.id, image) }), waits: true)
        let (loaded, pictures, _) = try #require(archive.loadNow())
        let scales = loaded.pins.compactMap { record -> CGFloat? in
            guard case .image(_, let scale) = record.pin(picture: pictures[record.id])?.content else { return nil }
            return scale
        }
        #expect(scales == [1, 1, 1, 1, 0.5, 2])
    }

    @Test func aPinKeptBeforeItsPinnedTimeWasHandsOverItsOwnPicture() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 2), origin: .capture(UUID()))
        archive.keepPicture(image, id: pin.id)
        archive.save(PinArchive.Manifest(hidden: false, pins: [try record(pin)]), waits: true)
        // The list as an earlier version wrote it, without the pinned time.
        let list = archive.folder.appending(path: "Pins.json")
        var written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: list)) as? [String: Any])
        var pins = try #require(written["pins"] as? [[String: Any]])
        #expect(pins[0]["pinnedAt"] != nil)
        pins[0]["pinnedAt"] = nil
        written["pins"] = pins
        try JSONSerialization.data(withJSONObject: written).write(to: list)

        let (manifest, pictures, _) = try #require(archive.loadNow())
        let back = try #require(manifest.pins.first?.pin(picture: pictures[pin.id]))
        // Taken as changed whenever its capture was last written, so it hands over the picture it shows.
        #expect(!back.shows(fileChangedAt: Date(timeIntervalSince1970: 0)))
    }

    @Test func aPinWhosePictureIsMissingIsLeftOutAndALeftoverPictureRemoved() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let shown = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .clipboard)
        let lost = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .clipboard)
        let closed = UUID()
        archive.keepPicture(image, id: shown.id)
        archive.keepPicture(image, onBackground: Data("closed".utf8), id: closed)
        archive.save(PinArchive.Manifest(hidden: false, pins: [try record(shown), try record(lost)]))

        let (loaded, pictures, _) = try #require(archive.loadNow())
        #expect(loaded.pins.map(\.id) == [shown.id])
        #expect(Set(pictures.keys) == [shown.id])
        let files = try FileManager.default.contentsOfDirectory(atPath: archive.folder.path(percentEncoded: false))
        #expect(Set(files) == ["Pins.json", "\(shown.id.uuidString).png"])
        archive.save(loaded, waits: true)
        #expect(try #require(archive.loadNow()).0 == loaded)
    }

    @Test func anUnreadablePinAndItsBackgroundSurviveSavingTheOtherWindows() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let background = try ImageExporter.encoded(picture(width: 9), as: .png)
        let first = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .capture(UUID()), onBackground: background)
        let second = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .clipboard)
        let manifest = PinArchive.Manifest(hidden: false, pins: [try record(first), try record(second)])
        archive.save(manifest, pictures: [first.id: image, second.id: image], onBackground: [first.id: background], waits: true)
        let file = archive.folder.appending(path: "\(first.id.uuidString).png")
        let bytes = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let (available, pictures, _) = try #require(archive.loadNow())
        #expect(available.pins.map(\.id) == [second.id] && Set(pictures.keys) == [second.id])
        archive.save(.init(hidden: true, pins: available.pins), pictures: pictures, waits: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == bytes)
        let (recovered, all, kept) = try #require(PinArchive(folder: archive.folder).loadNow())
        #expect(recovered.hidden && recovered.pins == manifest.pins)
        #expect(all.count == 2 && kept[first.id] == background)

        // A decode failure has the same protection, even after closing the only visible pin.
        let unreadable = Data("incomplete".utf8)
        try unreadable.write(to: file, options: .atomic)
        #expect(try #require(archive.loadNow()).0.pins.map(\.id) == [second.id])
        archive.save(.init(hidden: false, pins: []), waits: true)
        #expect(try Data(contentsOf: file) == unreadable)
        try bytes.write(to: file, options: .atomic)
        let (last, _, backgrounds) = try #require(PinArchive(folder: archive.folder).loadNow())
        #expect(last.pins.map(\.id) == [first.id] && backgrounds[first.id] == background)
    }

    @Test func closingThePinsRemovesWhatWasKept() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let first = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .clipboard, onBackground: Data("kept".utf8))
        let second = PinController.Pin(id: UUID(), content: .text("kept"), origin: .clipboard)
        archive.keepPicture(image, onBackground: first.onBackground, id: first.id)
        archive.save(PinArchive.Manifest(hidden: false, pins: [try record(first), try record(second)]))
        #expect(try #require(archive.loadNow()).2[first.id] == first.onBackground)
        // Closing one forgets its picture, and its capture on its background, and the list follows.
        archive.forget(first.id)
        archive.save(PinArchive.Manifest(hidden: false, pins: [try record(second)]), waits: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: archive.folder.path(percentEncoded: false))
        #expect(files == ["Pins.json"])
        // With none left, nothing is.
        archive.save(PinArchive.Manifest(hidden: false, pins: []), waits: true)
        #expect(!FileManager.default.fileExists(atPath: archive.folder.path(percentEncoded: false)))
        #expect(archive.loadNow() == nil)
    }

    @Test func nothingKeptReadsNothing() throws {
        let archive = archive()
        #expect(archive.loadNow() == nil)
        #expect(!FileManager.default.fileExists(atPath: archive.folder.path(percentEncoded: false)))
    }

    @Test func savesBeforeTheRestoreCallbackKeepOldPinsOnlyUntilTheMergeCompletes() async throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let (events, sink) = AsyncStream<PinArchive.Manifest>.makeStream()
        defer { sink.finish() }
        let reader = AsyncEventReader(events)
        let image = try picture()
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 1), origin: .clipboard)
        let original = PinArchive.Manifest(hidden: true, pins: [try record(pin)])
        let new = try record(PinController.Pin(id: UUID(), content: .text("New"), origin: .clipboard))
        let current = PinArchive.Manifest(hidden: false, pins: [new])
        archive.save(original, pictures: [pin.id: image], waits: true)
        archive.load { manifest, _, _ in sink.yield(manifest) }
        archive.save(current, waits: true)
        let (merged, pictures, _) = try #require(PinArchive(folder: archive.folder).loadNow())
        #expect(!merged.hidden && merged.pins == original.pins + [new] && pictures[pin.id] != nil)
        #expect(await waitForEvent(from: reader) == original)
        archive.save(current, waits: true)
        #expect(try #require(archive.loadNow()).0 == current)

        archive.removeAll()
        archive.load { manifest, _, _ in sink.yield(manifest) }
        #expect(await waitForEvent(from: reader)?.pins.isEmpty == true)
    }

    @Test func aListThatCantBeReadIsRemoved() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        try FileManager.default.createDirectory(at: archive.folder, withIntermediateDirectories: true)
        try Data("not a list".utf8).write(to: archive.folder.appending(path: "Pins.json"))
        #expect(archive.loadNow() == nil)
        #expect(!FileManager.default.fileExists(atPath: archive.folder.path(percentEncoded: false)))
    }

    @Test func aPictureWhoseFirstWriteFailedIsWrittenWithTheNextList() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let onBackground = Data("its capture on its background".utf8)
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 2), origin: .clipboard, onBackground: onBackground)
        // No keepPicture: as if its write had failed when the pin opened.
        archive.save(
            PinArchive.Manifest(hidden: false, pins: [try record(pin)]), pictures: [pin.id: image], onBackground: [pin.id: onBackground], waits: true
        )
        let (manifest, pictures, kept) = try #require(archive.loadNow())
        #expect(manifest.pins.map(\.id) == [pin.id] && pictures[pin.id]?.width == image.width && kept[pin.id] == onBackground)
    }

    @Test func aBackgroundWriteFailureKeepsTheVisiblePinAndRetriesOnTheNextSave() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let onBackground = try ImageExporter.encoded(image, as: .png)
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 2), origin: .capture(UUID()), onBackground: onBackground)
        let backgroundURL = archive.folder.appending(path: "\(pin.id.uuidString)-background.png")
        try FileManager.default.createDirectory(at: backgroundURL, withIntermediateDirectories: true)

        archive.save(
            PinArchive.Manifest(hidden: false, pins: [try record(pin)]), pictures: [pin.id: image], onBackground: [pin.id: onBackground], waits: true
        )

        let (manifest, pictures, backgrounds) = try #require(archive.loadNow())
        #expect(manifest.pins.map(\.id) == [pin.id])
        let restored = try #require(manifest.pins.first?.pin(picture: pictures[pin.id], onBackground: backgrounds[pin.id]))
        guard case .image(let visible, _) = restored.content else { Issue.record("not a picture"); return }
        #expect(visible.width == image.width && visible.height == image.height)
        #expect(restored.requiresBackground && restored.onBackground == nil)
        #expect(throws: ImageExporter.ExportError.cannotRead) {
            try PinController.Pin.pictureForHandOver(
                visible, onBackground: restored.onBackground, requiresBackground: restored.requiresBackground
            )
        }

        try FileManager.default.removeItem(at: backgroundURL)
        archive.save(
            manifest, pictures: [pin.id: image], onBackground: [pin.id: onBackground], waits: true
        )
        let (retriedManifest, retriedPictures, retriedBackgrounds) = try #require(archive.loadNow())
        let retried = try #require(retriedManifest.pins.first?.pin(picture: retriedPictures[pin.id], onBackground: retriedBackgrounds[pin.id]))
        #expect(retried.onBackground == onBackground && retried.requiresBackground)
        guard case .image(let retriedVisible, _) = retried.content else { Issue.record("not a picture"); return }
        #expect(try PinController.Pin.pictureForHandOver(
            retriedVisible, onBackground: retried.onBackground, requiresBackground: retried.requiresBackground
        ).width == image.width)
    }

    @Test func aPinHandsOverItsBackgroundWhenRequiredAndItsOwnPictureOtherwise() throws {
        let image = try picture()
        let background = try picture(width: 2, height: 3)
        let onBackground = try ImageExporter.encoded(background, as: .png)
        let restoredCapture = try PinController.Pin.pictureForHandOver(image, onBackground: onBackground, requiresBackground: true)
        #expect(restoredCapture.width == background.width && restoredCapture.height == background.height)
        let pinPicture = try PinController.Pin.pictureForHandOver(image, onBackground: nil, requiresBackground: false)
        #expect(pinPicture === image)
    }

    @Test func aColorWithAProfileOfItsOwnComesBackAsItLooked() throws {
        let space = try #require(CGColorSpace(calibratedGrayWhitePoint: [0.9505, 1, 1.089], blackPoint: [0, 0, 0], gamma: 2.2))
        #expect(space.name == nil)
        let gray = try #require(CGColor(colorSpace: space, components: [0.4, 0.8]))
        let color = try #require(PinColor(gray))
        let pin = PinController.Pin(id: UUID(), content: .color(color), origin: .clipboard)
        let kept = try #require(PinArchive.Record(pin, frame: CGRect(x: 0, y: 0, width: 128, height: 128), zoom: 1, opacity: 1, locked: false))
        guard case .color(let back) = try #require(kept.pinContent(picture: nil)) else {
            Issue.record("not a color")
            return
        }
        #expect(abs(back.red - color.red) < 0.001 && abs(back.green - color.green) < 0.001 && abs(back.blue - color.blue) < 0.001)
        #expect(abs(back.alpha - 0.8) < 0.001)
    }

    @Test func picturesLeftWithoutAListAreRemoved() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        // The app stopped after a pin's picture was written and before the list was.
        archive.keepPicture(try picture(), id: UUID())
        archive.finish()
        #expect(archive.loadNow() == nil)
        #expect(!FileManager.default.fileExists(atPath: archive.folder.path(percentEncoded: false)))
    }

    @Test func aListThatCantBeReadNowIsLeftForTheNextLaunch() throws {
        let archive = archive()
        defer { try? FileManager.default.removeItem(at: archive.folder) }
        let image = try picture()
        let pin = PinController.Pin(id: UUID(), content: .image(image, scale: 2), origin: .clipboard)
        archive.keepPicture(image, id: pin.id)
        archive.save(PinArchive.Manifest(hidden: false, pins: [try record(pin)]), waits: true)
        let list = archive.folder.appending(path: "Pins.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: list)
        #expect(archive.loadNow() == nil)
        archive.save(.init(hidden: false, pins: []), waits: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: list)
        let (manifest, pictures, _) = try #require(archive.loadNow())
        #expect(manifest.pins.map(\.id) == [pin.id] && pictures[pin.id] != nil)
    }
}
