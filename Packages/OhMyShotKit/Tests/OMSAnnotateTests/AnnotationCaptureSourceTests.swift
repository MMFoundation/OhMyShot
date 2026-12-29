import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

struct AnnotationCaptureSourceTests {
    private struct Fixture {
        let history = HistoryStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let item: HistoryItem
        var document: AnnotationDocument

        init(base: CGImage = makeBase()) throws {
            let size = CGSize(width: base.width, height: base.height)
            let mark = Annotation(shape: .redaction(Redaction(rect: CGRect(x: 10, y: 10, width: 20, height: 20))), style: Style(color: .black))
            document = AnnotationDocument(pixelSize: size, scale: 1, items: [mark])
            item = try history.add(data: ImageExporter.encoded(base, as: .png), fileExtension: "png", kind: .screenshot,
                                   pixelWidth: base.width, pixelHeight: base.height, appName: nil)
            let flattened = try #require(AnnotationRenderer.flatten(document, base: base))
            try history.replaceImage(of: item, with: ImageExporter.encoded(flattened, as: .png), pixelWidth: base.width, pixelHeight: base.height,
                                     annotations: JSONEncoder().encode(document))
        }
    }

    enum Damage: CaseIterable {
        case missingMarks, corruptMarks, newerFormat, wrongSize, empty, badScale, badCanvas, duplicateID
        case invalidRedaction, invalidTransform, missingOriginal, corruptOriginal
    }

    @Test(arguments: Damage.allCases) func brokenPairOnlyOffersTheFlattenedPixels(damage: Damage) async throws {
        var fixture = try Fixture()
        let history = fixture.history, item = fixture.item
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let annotations = history.annotationsURL(for: item)
        switch damage {
        case .missingMarks: try FileManager.default.removeItem(at: annotations)
        case .corruptMarks: try Data("broken".utf8).write(to: annotations)
        case .newerFormat:
            // A decoder that silently drops the unfamiliar mark would still see an editable document.
            fixture.document.items.append(Annotation(shape: .counter(Counter(center: CGPoint(x: 80, y: 50), value: 1)), style: Style()))
            let encoded = try JSONEncoder().encode(fixture.document)
            var sidecar = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let valid = try JSONSerialization.data(withJSONObject: sidecar)
            try #require(try JSONDecoder().decode(AnnotationDocument.self, from: valid) == fixture.document)
            var marks = try #require(sidecar["items"] as? [[String: Any]])
            try #require(marks.count == 2)
            marks[0]["shape"] = ["futureShape": ["_0": ["x": 1]]]
            sidecar["items"] = marks
            try JSONSerialization.data(withJSONObject: sidecar).write(to: annotations)
        case .missingOriginal: try FileManager.default.removeItem(at: history.originalURL(for: item))
        case .corruptOriginal: try Data("bad image".utf8).write(to: history.originalURL(for: item))
        default:
            switch damage {
            case .wrongSize: fixture.document.pixelSize.width += 1
            case .empty: fixture.document.items = []
            case .badScale: fixture.document.scale = 0
            case .badCanvas: fixture.document.canvas = .zero
            case .duplicateID: fixture.document.items += fixture.document.items
            case .invalidRedaction: fixture.document.items[0].shape = .redaction(Redaction(rect: .zero))
            case .invalidTransform: fixture.document.transform = CaptureTransform(size: CGSize(width: 100_000, height: 100_000))
            default: break
            }
            try JSONEncoder().encode(fixture.document).write(to: annotations)
        }
        let loaded = try #require(await AnnotationCaptureSource.load(item, from: history))
        #expect(loaded.requiresFlattenedCopy && loaded.document == nil)
        #expect(Pixels(loaded.image)[20, 20].r == 0)
    }

    @Test(arguments: [nil, 2.0] as [Double?], [false, true])
    func flattenedRecoveryKeepsTheSourceResolution(scale: Double?, legacyRender: Bool) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let history = HistoryStore(directory: folder.appending(path: "History"))
        let file = folder.appending(path: "Original.png")
        let image = makeBase()
        try ImageExporter.encoded(image, as: .png, pixelsPerPoint: scale).write(to: file)
        let item = try await history.add(copyOf: file)
        if legacyRender {
            let older = try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2)
            try history.replaceImage(of: item, with: older, pixelWidth: image.width, pixelHeight: image.height,
                                     annotations: Data("broken".utf8))
        } else {
            try Data("broken".utf8).write(to: history.annotationsURL(for: item))
        }
        let source = try #require(await AnnotationCaptureSource.load(item, from: history))
        try #require(source.requiresFlattenedCopy)
        let copy = try await source.itemForEditing(item, in: history)
        let reopened = try #require(await AnnotationCaptureSource.load(copy, from: history))
        #expect(copy.id != item.id)
        #expect(copy.pixelsPerPoint == scale)
        #expect(reopened.sourcePixelsPerPoint == scale)
    }

    @Test func recoveringAndRestoringACopyNeverTouchesTheDamagedCapture() async throws {
        let fixture = try Fixture(), history = fixture.history, item = fixture.item
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let badMarks = Data("broken".utf8)
        try badMarks.write(to: history.annotationsURL(for: item))
        let original = try Data(contentsOf: history.originalURL(for: item))
        let shown = try Data(contentsOf: history.fileURL(for: item))
        let loaded = try #require(await AnnotationCaptureSource.load(item, from: history))
        let copy = try await loaded.itemForEditing(item, in: history)
        #expect(copy.id != item.id)
        try history.replaceImage(of: copy, with: shown, pixelWidth: copy.pixelWidth, pixelHeight: copy.pixelHeight,
                                 annotations: JSONEncoder().encode(fixture.document))
        let restored = try history.restoreOriginal(of: copy)
        let reopened = try #require(await AnnotationCaptureSource.load(restored, from: history))
        #expect(!reopened.requiresFlattenedCopy && reopened.document == nil)
        #expect(Pixels(reopened.image)[20, 20].r == 0)
        #expect(try Data(contentsOf: history.fileURL(for: item)) == shown)
        #expect(try Data(contentsOf: history.originalURL(for: item)) == original)
        #expect(try Data(contentsOf: history.annotationsURL(for: item)) == badMarks)
    }

    @Test(arguments: [
        CGRect(x: 0, y: 0, width: 1e30, height: 40),
        CGRect(x: 0, y: 0, width: 64, height: 262_145),
        CGRect(x: 0.5, y: 0, width: 262_144, height: 2),
        CGRect(x: 0, y: 0, width: 16_385, height: 16_384)
    ])
    func oversizedCanvasOnlyOpensTheFlattenedRendition(canvas: CGRect) async throws {
        var fixture = try Fixture()
        let history = fixture.history, item = fixture.item
        defer { try? FileManager.default.removeItem(at: history.directory) }
        fixture.document.canvas = canvas
        let sidecar = try JSONEncoder().encode(fixture.document)
        try sidecar.write(to: history.annotationsURL(for: item))

        let loaded = try #require(await AnnotationCaptureSource.load(item, from: history))
        #expect(loaded.requiresFlattenedCopy && loaded.document == nil)
        #expect(Pixels(loaded.image)[20, 20].r == 0)
        #expect(try Data(contentsOf: history.annotationsURL(for: item)) == sidecar)
        #expect(history.items().map(\.id) == [item.id])
    }

    @Test(arguments: [
        CGRect(x: 10, y: 10, width: 64, height: 40),
        CGRect(x: -10, y: -20, width: AnnotationDocument.maxPictureSide, height: 40),
        CGRect(x: -10, y: -20, width: 10_000, height: 10_000)
    ])
    func inBudgetCropsAndExpandedCanvasesStayEditable(canvas: CGRect) async throws {
        var fixture = try Fixture()
        let history = fixture.history, item = fixture.item
        defer { try? FileManager.default.removeItem(at: history.directory) }
        fixture.document.canvas = canvas
        try JSONEncoder().encode(fixture.document).write(to: history.annotationsURL(for: item))

        let loaded = try #require(await AnnotationCaptureSource.load(item, from: history))
        #expect(!loaded.requiresFlattenedCopy && loaded.document == fixture.document)
    }

    @Test func aLongNativeCaptureRemainsEditableWithoutResizing() async throws {
        let fixture = try Fixture(base: makeBase(width: 2, height: AnnotationDocument.maxPictureSide + 1))
        defer { try? FileManager.default.removeItem(at: fixture.history.directory) }
        let loaded = try #require(await AnnotationCaptureSource.load(fixture.item, from: fixture.history))
        #expect(!loaded.requiresFlattenedCopy && loaded.document == fixture.document)
    }

    @Test(arguments: [PictureOperation.rotateRight, .flipHorizontally])
    func orientationOnlyEditsToLongCapturesReopenWithTheirMarks(operation: PictureOperation) async throws {
        let fixture = try Fixture(base: makeBase(width: 16, height: 18_000))
        defer { try? FileManager.default.removeItem(at: fixture.history.directory) }
        let document = try #require(fixture.document.applying(operation))
        try JSONEncoder().encode(document).write(to: fixture.history.annotationsURL(for: fixture.item))
        let loaded = try #require(await AnnotationCaptureSource.load(fixture.item, from: fixture.history))
        #expect(!loaded.requiresFlattenedCopy && loaded.document == document)
    }

    /// An old render can have a DPI guessed from a different screen. Only the original
    /// supplies a real image scale when reopening editable marks.
    @Test(arguments: [nil, 2.0] as [Double?])
    func reopeningUsesTheOriginalResolution(scale: Double?) async throws {
        let fixture = try Fixture()
        let history = fixture.history
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let picture = makeBase()
        let original = try ImageExporter.encoded(picture, as: .png, pixelsPerPoint: scale)
        let rendition = try ImageExporter.encoded(picture, as: .png, pixelsPerPoint: 3)
        try original.write(to: history.originalURL(for: fixture.item))
        try rendition.write(to: history.fileURL(for: fixture.item))
        let loaded = try #require(await AnnotationCaptureSource.load(fixture.item, from: history))
        #expect(loaded.document == fixture.document)
        #expect(loaded.sourcePixelsPerPoint == scale)
    }

    @Test func aValidPairKeepsItsOriginalAndEditableMarks() async throws {
        let fixture = try Fixture(), history = fixture.history, item = fixture.item
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let loaded = try #require(await AnnotationCaptureSource.load(item, from: history))
        #expect(!loaded.requiresFlattenedCopy && loaded.document == fixture.document)
        #expect(Pixels(loaded.image)[20, 20].r == 255)
        #expect(try await loaded.itemForEditing(item, in: history) == item)
    }

    @Test func openingAnEditablePairRejectsAReplacementWhileTheOriginalLoads() async throws {
        let fixture = try Fixture()
        let history = fixture.history
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let item = try #require(history.item(id: fixture.item.id))
        let opening = try HistoryImageBatch([item], store: history)
        let loaded = try #require(await AnnotationCaptureSource.load(item, from: history))
        let (same, file) = try await loaded.fileForEditing(item, in: history, original: opening)
        #expect(same == item && loaded.document == fixture.document)
        try file.validate()
        let unmasked = try Data(contentsOf: history.originalURL(for: item))
        try unmasked.write(to: history.fileURL(for: item), options: .atomic)
        #expect(throws: HistoryImageBatch.Failure.changed) { try file.validate() }
        await #expect(throws: HistoryImageBatch.Failure.changed) {
            _ = try await loaded.fileForEditing(item, in: history, original: opening)
        }
        #expect(try Data(contentsOf: history.fileURL(for: item)) == unmasked)
    }

    @Test func missingBothMarksAndRenditionNeverOpensTheOriginal() async throws {
        let fixture = try Fixture(), history = fixture.history, item = fixture.item
        defer { try? FileManager.default.removeItem(at: history.directory) }
        try FileManager.default.removeItem(at: history.annotationsURL(for: item))
        try FileManager.default.removeItem(at: history.fileURL(for: item))
        #expect(await AnnotationCaptureSource.load(item, from: history) == nil)
    }
}
