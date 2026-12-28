import AppKit
import Foundation
import Testing
@testable import OMSCore
@testable import OMSUI

/// Exercise the history commands without opening a window or touching the system pasteboard or Trash.
@MainActor
struct HistoryWindowRegressionTests {
    private final class Fixture {
        let suite = "HistoryWindowTests-\(UUID())"
        let defaults: UserDefaults
        let settings: SettingsStore
        let store = HistoryStore(directory: URL.temporaryDirectory.appending(path: "HistoryWindowTests-\(UUID())"))
        var actions = HistoryActions(
            restore: { _ in }, copy: { _ in }, save: { _ in }, open: { _ in }, annotate: { _ in }, reveal: { _ in },
            recognizeText: { _ in }, pin: { _ in }, moveToTrash: { _ in }
        )

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            settings = SettingsStore(defaults: defaults)
            settings.historyRetention = .oneWeek
            settings.deletesCapturesImmediately = false
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: store.directory)
        }

        func add(_ name: String, app: String? = nil) throws -> HistoryItem {
            try store.add(data: Data([1]), name: name, fileExtension: "png", kind: .screenshot,
                          pixelWidth: 1, pixelHeight: 1, appName: app)
        }

        func model(
            store: HistoryStore? = nil, loader: HistoryModel.ItemsLoader? = nil,
            thumbnails: HistoryModel.ThumbnailLoader? = nil, delay: Duration = .seconds(60)
        ) -> HistoryModel {
            HistoryModel(store: store ?? self.store, settings: settings, actions: actions, itemsLoader: loader,
                         searchDelay: .zero, thumbnailLoader: thumbnails, trashDelay: delay)
        }
    }

    /// Hold just the first directory listing, after it has captured its snapshot.
    private final class Listing {
        private let start = AsyncStream<Bool>.makeStream()
        private let resume = AsyncStream<Bool>.makeStream()
        private(set) var calls = 0

        func read(_ store: HistoryStore) async -> [HistoryItem] {
            let items = await store.loadItems()
            calls += 1
            if calls == 1 {
                start.continuation.yield(true)
                start.continuation.finish()
                _ = await waitForEvent(from: AsyncEventReader(resume.stream))
            }
            return items
        }

        func waitForStart() async throws {
            try #require(await waitForEvent(from: AsyncEventReader(start.stream)) == true)
        }

        func finish() {
            resume.continuation.yield(true)
            resume.continuation.finish()
        }
    }

    @Test func duplicateRecordsSurviveListingAndCannotBeAutomaticallyRemoved() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let first = try fixture.add("A.report.original.json")
        let record = store.fileURL(for: first).appendingPathExtension("json")
        let firstBytes = try Data(contentsOf: record)
        let stray = store.directory.appending(path: "backup.json")
        try firstBytes.write(to: stray)
        let model = fixture.model()
        defer { model.release() }
        model.query = "report"
        model.reload()
        #expect(await model.waitForCurrentResults())
        #expect(model.visibleItems.map(\.fileName) == [first.fileName])

        // A different primary with its own matching sidecar, but the same UUID.
        let second = HistoryItem(id: first.id, kind: .screenshot, pixelWidth: 2, pixelHeight: 1,
                                 appName: nil, fileName: "Z.report.json")
        let secondFile = store.fileURL(for: second)
        let secondRecord = secondFile.appendingPathExtension("json")
        let secondBytes = try JSONEncoder.records.encode(second)
        try Data([2]).write(to: secondFile)
        try secondBytes.write(to: secondRecord)
        let reversed = HistoryStore(directory: store.directory, listingDirectory: {
            try FileManager.default.contentsOfDirectory(atPath: $0).sorted(by: >)
        }, writingRecords: { _, _ in Issue.record("Listing must never repair a conflicting record on disk") })
        #expect(reversed.items().map(\.fileName) == [first.fileName])
        for _ in 0..<2 {
            model.reload()
            #expect(await model.waitForCurrentResults())
            #expect(model.visibleItems.map(\.fileName) == [first.fileName])
            #expect(store.item(id: first.id)?.fileName == first.fileName)
        }
        #expect(await store.loadRetentionPreview(retention: .never) == nil)
        #expect(store.removeExpired(retention: .never) == 0)
        #expect(try Data(contentsOf: stray) == firstBytes)
        #expect(try Data(contentsOf: record) == firstBytes)
        #expect(try Data(contentsOf: secondRecord) == secondBytes)
        #expect(try Data(contentsOf: store.fileURL(for: first)) == Data([1]))
        #expect(try Data(contentsOf: secondFile) == Data([2]))
    }

    @Test func repeatedIDsFromALoaderAreIndexedOnlyOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("same")
        let model = fixture.model(loader: { _ in [item, item] })
        defer { model.release() }
        model.query = "same"
        for _ in 0..<2 {
            model.reload()
            #expect(await model.waitForCurrentResults())
            #expect(model.visibleItems == [item])
        }
    }

    @Test func olderDragProviderExportsOnlyTheGrabbedFileAndTheContainerPreservesOrder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.add("A"), last = try fixture.add("B")
        let store = fixture.store
        var handedOver = [UUID]()
        fixture.actions.fileToHandOver = { item in
            handedOver.append(item.id)
            return store.fileURL(for: item)
        }
        let model = fixture.model()
        defer { model.release() }
        model.items = [first, last]
        for multiple in [false, true] {
            model.click(last.id, modifiers: [])
            if multiple { model.click(first.id, modifiers: .command) }
            handedOver = []
            let provider = model.singleDragProvider(for: last.id)
            let received: URL? = await withCheckedContinuation { result in
                provider.loadObject(ofClass: NSURL.self) { value, _ in
                    result.resume(returning: value as? URL)
                }
            }
            #expect(received == store.fileURL(for: last))
            #expect(handedOver == [last.id])
            #expect(model.filesToHandOver(from: last.id).map(\.id) == (multiple ? [first.id, last.id] : [last.id]))
        }
        #expect(model.singleDragProvider(for: UUID()).registeredTypeIdentifiers.isEmpty)
    }

    @Test func editedThumbnailIsEvictedBeforeRefreshAndCanBeRetriedAfterFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("photo")
        let context = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let old = try #require(context.makeImage())
        let replacement = try #require(context.makeImage())
        var attempts = 0
        let model = fixture.model(thumbnails: { _ in
            attempts += 1
            return attempts == 1 ? nil : replacement
        })
        defer { model.release() }
        model.items = [item]
        model.thumbnails[item.id] = old
        model.toggleFavorite(model.items)
        #expect(model.thumbnails[item.id] === old)
        model.reload(changed: [item.id])
        #expect(model.thumbnails[item.id] == nil)
        await model.waitForReload()
        await model.pendingWork().value
        #expect(model.thumbnails[item.id] == nil && model.failedThumbnails.contains(item.id))
        await model.loadThumbnail(for: item)
        #expect(model.thumbnails[item.id] === replacement && attempts == 2)
        #expect(!model.failedThumbnails.contains(item.id))
    }

    @Test(arguments: [false, true])
    func aListingCannotUndoAFavoriteChange(initiallyFavorite: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.store.setFavorite(initiallyFavorite, of: fixture.add("toggle"))
        let listing = Listing()
        let model = fixture.model(loader: listing.read)
        defer { listing.finish(); model.release() }
        model.items = [item]
        model.filter = .favorites
        model.reload()
        try await listing.waitForStart()
        model.toggleFavorite([item])
        #expect(model.visibleItems.isEmpty == initiallyFavorite)
        listing.finish()
        await model.waitForReload()
        #expect(listing.calls == 2)
        #expect(model.items.first?.isFavorite == !initiallyFavorite)
        #expect(model.visibleItems.isEmpty == initiallyFavorite)
        #expect(fixture.store.item(id: item.id)?.isFavorite == !initiallyFavorite)
    }

    @Test func aFavoriteWriteThatFindsANewerRevisionEvictsOldPixelsAndIndexesTheNewText() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("before")
        let model = fixture.model(thumbnails: { _ in nil })
        defer { model.release() }
        model.items = [item]
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let original = try #require(context.makeImage())
        model.thumbnails[item.id] = original
        let edited = try fixture.store.replacePicture(of: item, with: Data([2, 3]), pixelWidth: 1, pixelHeight: 1)
        try fixture.store.setText("updated", of: edited, readFrom: #require(fixture.store.stamp(of: edited)))
        model.query = "updated"
        model.toggleFavorite([item])
        #expect(model.thumbnails[item.id] == nil && model.items.first?.isFavorite == true)
        #expect(await model.waitForCurrentResults())
        await model.pendingWork().value
        #expect(model.visibleItems.first?.contentRevision == edited.contentRevision)
        #expect(model.failedThumbnails.contains(item.id))
    }

    @Test(arguments: [false, true])
    func returnWaitsForTheDirectoryAndRejectsAnEditedQuery(changeQuery: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("new capture")
        let listing = Listing()
        let model = fixture.model(loader: listing.read)
        defer { listing.finish(); model.release() }
        model.reload()
        try await listing.waitForStart()
        model.query = "new"
        await model.waitForSearch()
        let (entered, signal) = AsyncStream<Bool>.makeStream()
        var finished = false
        let submitted = Task {
            signal.yield(true)
            signal.finish()
            let ready = await model.waitForCurrentResults()
            finished = true
            return ready
        }
        try #require(await waitForEvent(from: AsyncEventReader(entered)) == true)
        #expect(!finished)
        if changeQuery {
            model.query = "different"
            model.query = "new"
        }
        listing.finish()
        #expect(await submitted.value == !changeQuery)
        if !changeQuery { #expect(model.visibleItems.map(\.id) == [item.id]) }
    }

    @Test func appNamesMatchTheMenuAndRemainSelectedWhenOnlyThePaddedValueIsLeft() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let clean = try fixture.add("one", app: "Editor")
        let padded = try fixture.add("two", app: " \nEditor\t")
        let blank = try fixture.add("three", app: "  ")
        let model = fixture.model()
        defer { model.release() }
        model.items = [clean, padded, blank]
        #expect(model.availableApps == ["Editor"])
        model.appFilter = "Editor"
        #expect(model.visibleItems.map(\.id) == [clean.id, padded.id])
        model.items = [padded, blank]
        #expect(model.appFilter == "Editor" && model.visibleItems == [padded])
        model.items = [blank]
        #expect(model.appFilter == nil)
    }

    @Test func shiftGestureUsesOneSnapshotAtTheDateBoundary() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let boundary = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let recent = HistoryItem(kind: .screenshot, createdAt: boundary, pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: "a")
        let expiring = HistoryItem(kind: .screenshot, createdAt: boundary.addingTimeInterval(-7 * 86_400),
                                   pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: "b")
        let model = fixture.model()
        defer { model.release() }
        model.dateFilter = .last7Days
        model.items = [recent, expiring]
        model.click(expiring.id, modifiers: [], now: boundary)
        model.click(recent.id, modifiers: .shift, now: boundary)
        #expect(model.selection == [recent.id, expiring.id])
        model.click(recent.id, modifiers: .shift, now: boundary.addingTimeInterval(0.001))
        #expect(model.selection == [recent.id])
    }

    @Test func removingAStarDropsHiddenSelectionAndDeletionAdvances() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let items = try ["a", "b", "c"].map { try fixture.store.setFavorite(true, of: fixture.add($0)) }
        let model = fixture.model()
        defer { model.release() }
        model.items = items
        model.filter = .favorites
        model.click(items[1].id, modifiers: [])
        model.click(items[0].id, modifiers: .command)
        model.toggleFavorite([items[0]])
        #expect(model.selection == [items[1].id] && model.focus == nil)
        model.trashSelection()
        #expect(model.selection == [items[2].id] && model.focus == items[2].id)
        model.clearFilters()
        #expect(model.selectedItems.map(\.id) == [items[2].id])
        #expect(model.undoPendingTrash())
    }

    @Test func favoriteWriteErrorsAreReportedWithoutLosingSuccessfulChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let good = try fixture.add("good"), gone = try fixture.add("gone")
        let failures = try [fixture.add("failure1"), fixture.add("failure2")]
        let store = HistoryStore(directory: fixture.store.directory) { bytes, url in
            if url.lastPathComponent.hasPrefix("failure") { throw CocoaError(.fileWriteNoPermission) }
            try bytes.write(to: url, options: .atomic)
        }
        let model = fixture.model(store: store)
        defer { model.release() }
        model.items = [good, gone] + failures
        fixture.store.delete(gone)
        model.toggleFavorite(model.items)
        #expect(model.favoriteFailure?.contains("2") == true)
        await model.waitForReload()
        #expect(model.items.filter(\.isFavorite).map(\.id) == [good.id])
        #expect(store.item(id: good.id)?.isFavorite == true)
        #expect(!model.items.contains { $0.id == gone.id })
        model.favoriteFailure = nil
        model.toggleFavorite([gone])
        #expect(model.favoriteFailure == nil)
        model.toggleFavorite([failures[0]])
        #expect(model.favoriteFailure != nil)
    }

    @Test(arguments: [false, true])
    func sharedUndoOutlivesTheWindowAndTransfersTheLeaseBeforeRelease(reopen: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.settings.historyRetention = .never
        let item = try fixture.add("never")
        var log = [String]()
        let undo = CaptureUndoController(acquireLease: { id in
            #expect(id == item.id)
            log.append("held")
            return { log.append("released") }
        }, restoreCard: { entry in
            #expect(entry.id == item.id)
            log.append("visible")
        })
        undo.showsNotice = false
        fixture.actions.undo = undo
        fixture.actions.moveToTrash = { _ in Issue.record("Window close committed early") }
        weak var releasedModel: HistoryModel?
        do {
            let first = fixture.model()
            releasedModel = first
            first.items = [item]
            first.stageTrash(item)
            first.setPendingTrashHovered(true)
            first.release()
        }
        #expect(releasedModel == nil)
        #expect(log == ["held"] && undo.canUndo)
        let current = reopen ? fixture.model() : nil
        current?.items = [item]
        if let current { #expect(current.visibleItems.isEmpty) }
        #expect(undo.undoLast())
        #expect(log == ["held", "visible", "released"])
        if let current { #expect(current.visibleItems == [item] && current.selection == [item.id]) }
        #expect(!undo.canUndo && !undo.undoLast())
        current?.release()
    }

    @Test func anIncompleteListingOnReopenCannotReleaseTheLastUndoHold() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.settings.historyRetention = .never
        let item = try fixture.add("unlisted")
        var transferred = false, releases = 0
        let undo = CaptureUndoController(acquireLease: { _ in
            return {
                releases += 1
                if !transferred { fixture.store.delete(item) }
            }
        }, restoreCard: { transferred = $0.id == item.id })
        undo.showsNotice = false
        fixture.actions.undo = undo
        let first = fixture.model()
        first.items = [item]
        first.stageTrash(item)
        first.release()
        var calls = 0
        let reopened = fixture.model(loader: { _ in
            calls += 1
            return calls == 1 ? [] : [item]
        })
        defer { reopened.release() }
        reopened.reload()
        await reopened.waitForReload()
        #expect(undo.canUndo && releases == 0 && reopened.visibleItems.isEmpty)
        #expect(undo.undoLast())
        await reopened.waitForReload()
        #expect(transferred && releases == 1 && !undo.canUndo)
        #expect(reopened.visibleItems == [item] && fixture.store.item(id: item.id) != nil)
    }

    @Test func sharedUndoStillCommitsAfterAWindowCloseExactlyOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("once")
        var removed = [UUID](), releases = 0
        let undo = CaptureUndoController(acquireLease: { _ in { releases += 1 } })
        undo.showsNotice = false
        fixture.actions.undo = undo
        fixture.actions.deleteImmediately = { removed.append($0.id) }
        fixture.settings.deletesCapturesImmediately = true
        let model = fixture.model(delay: .milliseconds(30))
        model.items = [item]
        model.stageTrash(item)
        model.release()
        fixture.settings.deletesCapturesImmediately = false
        #expect(removed.isEmpty && releases == 0)
        try await requireEventually { !undo.canUndo }
        undo.finishOnQuit()
        #expect(removed == [item.id] && releases == 1)
    }

    @Test func quittingWithAnEditableOriginalRequiresAnExplicitAnswer() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("editable")
        try Data([42]).write(to: fixture.store.originalURL(for: item))
        var confirmations = 0, removals = 0
        let undo = CaptureUndoController()
        undo.showsNotice = false
        fixture.actions.undo = undo
        fixture.actions.moveToTrash = { _ in removals += 1 }
        let model = fixture.model()
        model.items = [item]
        model.stageTrash(item)
        model.release()
        undo.confirmQuit = { count in confirmations += 1; #expect(count == 1); return false }
        #expect(!undo.canQuit() && confirmations == 1 && removals == 0)
        undo.confirmQuit = { _ in
            #expect(undo.undoLast())
            return true
        }
        #expect(!undo.canQuit() && !undo.canUndo)
        #expect(undo.canQuit() && removals == 0)
    }

    @Test(arguments: [false, true])
    func stagedRemovalProtectsTheLastUploadHoldAndRejectsAnEditedRevision(detached: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.settings.historyRetention = .never
        let item = try fixture.add("moving")
        var held = false, restored: HistoryItem?, removed = 0
        let undo = CaptureUndoController(acquireLease: { _ in
            held = true
            return { held = false }
        }, restoreCard: { restored = $0 })
        undo.showsNotice = false
        fixture.actions.undo = undo
        fixture.actions.sharing.cancel = { entry in
            if !held { fixture.store.delete(entry) }
        }
        fixture.actions.moveToTrash = { _ in removed += 1 }
        let model = fixture.model()
        model.items = [item]
        model.stageTrash(item)
        #expect(held && fixture.store.item(id: item.id) != nil)
        if detached { model.release() }
        let changed = try fixture.store.replacePicture(of: item, with: Data([9]), pixelWidth: 2, pixelHeight: 1)
        undo.finishOnQuit()
        #expect(!held && !undo.canUndo && removed == 0)
        #expect(restored?.effectiveContentRevision == changed.effectiveContentRevision)
        if !detached {
            #expect(model.visibleItems.first?.effectiveContentRevision == changed.effectiveContentRevision)
            model.release()
        }
    }

    @Test(arguments: [false, true], [false, true])
    func historyUndoProtectsAnExternalReplacement(detached: Bool, replaceInsideCallback: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("external")
        let file = fixture.store.fileURL(for: item)
        let stamp = try #require(RegularFileStamp(file))
        var callbacks = 0, restored = 0
        let undo = CaptureUndoController(restoreCard: { _ in restored += 1 })
        undo.showsNotice = false
        fixture.actions.undo = undo
        fixture.actions.moveToTrash = { _ in Issue.record("Bypassed the checked operation") }
        fixture.actions.removeChecked = { [store = fixture.store] entry, _, expected in
            callbacks += 1
            #expect(expected == stamp)
            if replaceInsideCallback { try Data([7]).write(to: file, options: .atomic) }
            try store.moveToTrash(entry, expectedPrimary: expected) { _ in Issue.record("Removed replacement") }
        }
        let model = fixture.model()
        model.items = [item]
        model.stageTrash(item)
        if detached { model.release() }
        if !replaceInsideCallback { try Data([7]).write(to: file, options: .atomic) }
        undo.finishOnQuit()
        #expect(callbacks == (replaceInsideCallback ? 1 : 0))
        #expect(!undo.canUndo && restored == (detached ? 1 : 0))
        #expect(try Data(contentsOf: file) == Data([7]))
        if !detached {
            #expect(model.trashFailure != nil && model.visibleItems.map(\.id) == [item.id])
            model.release()
        }
    }

    enum RemovalSurface: CaseIterable { case menu, selectionMenu, voiceOver }
    enum ChangedOffer: CaseIterable { case primary, disposition, selection, filters }

    @Test(arguments: RemovalSurface.allCases, ChangedOffer.allCases)
    func historyRemovalUsesTheFilesAndWordingOfferedToTheUser(surface: RemovalSurface, change: ChangedOffer) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.add("first"), second = try fixture.add("second"), third = try fixture.add("third")
        fixture.actions.moveToTrash = { _ in Issue.record("Removed a stale target") }
        fixture.actions.deleteImmediately = { _ in Issue.record("Deleted a stale target") }
        let model = fixture.model()
        defer { model.release() }
        model.items = [first, second, third]
        model.selection = surface == .selectionMenu ? [first.id, second.id] : [second.id]
        let source = surface == .voiceOver ? nil : first
        let offer = model.trashOffer(surface == .voiceOver ? [first] : model.itemsActedOn(from: first))
        let file = fixture.store.fileURL(for: surface == .selectionMenu ? second : first)
        switch change {
        case .primary: try Data([8]).write(to: file, options: .atomic)
        case .disposition: fixture.settings.deletesCapturesImmediately = true
        case .selection: model.selection = [third.id]
        case .filters:
            model.filter = .screenshots
            model.filter = .all
        }
        model.requestTrash(offer, from: source)
        #expect(model.trashFailure?.deletion.immediately == false)
        #expect(model.trashRequest == nil && model.pendingTrashes.isEmpty)
        #expect(try Data(contentsOf: file) == Data([change == .primary ? 8 : 1]))

        // A fresh action on the same thumbnail works, including after an external replacement.
        let fresh = model.trashOffer(surface == .voiceOver ? [first] : model.itemsActedOn(from: first))
        model.requestTrash(fresh, from: source)
        if fresh.items.count == 1 {
            #expect(model.pendingTrash?.expectedPrimary == RegularFileStamp(fixture.store.fileURL(for: first)))
            #expect(model.pendingTrash?.immediately == fixture.settings.deletesCapturesImmediately)
            #expect(model.undoPendingTrash())
        } else {
            #expect(model.trashRequest?.items == fresh.items && model.trashRequest?.expectedPrimaries == fresh.primaries)
            #expect(model.trashRequest?.immediately == fixture.settings.deletesCapturesImmediately)
        }
    }

    @Test func confirmationOfAStaleHistoryBatchRemovesNothing() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.add("first"), second = try fixture.add("second")
        fixture.actions.moveToTrash = { _ in Issue.record("Removed part of a stale batch") }
        let model = fixture.model()
        defer { model.release() }
        model.items = [first, second]
        model.trashShown()
        let request = try #require(model.trashRequest)
        try Data([6]).write(to: fixture.store.fileURL(for: second), options: .atomic)
        model.confirmRemoval(request)
        #expect(model.trashFailure != nil && model.items == [first, second])
    }

    enum CommitRoute: CaseIterable { case timer, close, quit, direct, confirmed, shown }

    @Test(arguments: CommitRoute.allCases, [false, true])
    func deletionKeepsTheOriginalDisposition(_ route: CommitRoute, immediately: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.add("first"), second = try fixture.add("second")
        let (stream, completion) = AsyncStream<Bool>.makeStream()
        defer { completion.finish() }
        var trash = [UUID](), permanent = [UUID]()
        fixture.actions.moveToTrash = { item in trash.append(item.id); completion.yield(false) }
        fixture.actions.deleteImmediately = { item in permanent.append(item.id); completion.yield(true) }
        let model = fixture.model(delay: route == .timer ? .zero : .seconds(60))
        defer { model.release() }
        model.items = [first, second]
        fixture.settings.deletesCapturesImmediately = immediately
        if route == .confirmed || route == .shown {
            if route == .confirmed { model.requestTrash(model.items) } else { model.trashShown() }
            let request = try #require(model.trashRequest)
            fixture.settings.deletesCapturesImmediately.toggle()
            #expect(request.immediately == immediately)
            model.moveToTrash(request.items, immediately: request.immediately)
        } else {
            model.stageTrash(first)
            fixture.settings.deletesCapturesImmediately.toggle()
            #expect(model.pendingTrash?.immediately == immediately)
            switch route {
            case .timer:
                #expect(await waitForEvent(from: AsyncEventReader(stream)) == immediately)
            case .close: model.release()
            case .quit: model.commitPendingTrash()
            case .direct: model.moveToTrash(first)
            case .confirmed, .shown: Issue.record("Unexpected batch")
            }
        }
        let expected = route == .confirmed || route == .shown ? [first.id, second.id] : [first.id]
        #expect(trash == (immediately ? [] : expected))
        #expect(permanent == (immediately ? expected : []))
        #expect(model.pendingTrash == nil)
    }

    @Test func mixedDispositionsUndoAndEditorFailuresKeepTheirOwnMeaning() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let items = try ["a", "b", "c", "d"].map { try fixture.add($0) }
        var editing = Set<UUID>()
        var trash = [UUID](), permanent = [UUID]()
        fixture.actions.moveToTrash = { trash.append($0.id) }
        fixture.actions.deleteImmediately = { permanent.append($0.id) }
        fixture.actions.isBeingEdited = { editing.contains($0.id) }
        let model = fixture.model()
        defer { model.release() }
        model.items = items
        model.stageTrash(items[0])
        fixture.settings.deletesCapturesImmediately = true
        model.stageTrash(items[1])
        model.stageTrash(items[2])
        model.stageTrash(items[3])
        #expect(model.undoPendingTrash())
        editing.insert(items[2].id)
        fixture.settings.deletesCapturesImmediately = false
        model.commitPendingTrash()
        #expect(trash == [items[0].id] && permanent == [items[1].id])
        #expect(model.trashFailure?.deletion.immediately == true)
        #expect(model.selection == [items[2].id] && model.focus == items[2].id)
        #expect(model.visibleItems == Array(items.suffix(2)))
    }

    @Test func aDirectBatchTakesOneSnapshotAndLegacyCallersCanOnlyTrash() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let items = try ["first", "second"].map { try fixture.add($0) }
        let settings = fixture.settings
        var trash = [UUID]()
        fixture.actions.moveToTrash = {
            trash.append($0.id)
            settings.deletesCapturesImmediately = true
        }
        fixture.actions.deleteImmediately = { _ in Issue.record("Disposition changed mid-batch") }
        let model = fixture.model()
        defer { model.release() }
        model.items = items
        model.moveToTrash(items)
        #expect(trash == items.map(\.id))
        fixture.actions.deleteImmediately = nil
        let legacy = fixture.model()
        defer { legacy.release() }
        legacy.items = items
        legacy.stageTrash(items[0])
        #expect(legacy.pendingTrash?.immediately == false)
        legacy.commitPendingTrash()
        #expect(trash == [items[0].id, items[1].id, items[0].id])
    }

    @Test func failedIndexingTracksStagingUndoRemovalAndHistoryOff() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("unread")
        let model = fixture.model(loader: { _ in [] })
        defer { model.release() }
        var retries = 0
        model.onRetryIndexing = { retries += 1 }
        model.items = [item]
        model.refreshFailedIndexingCount()
        await model.pendingWork().value
        #expect(model.failedIndexingCount == 1)
        model.stageTrash(item)
        #expect(model.failedIndexingCount == 0)
        #expect(model.undoPendingTrash())
        #expect(model.failedIndexingCount == 1)
        fixture.settings.historyRetention = .never
        #expect(model.failedIndexingCount == 0)
        model.retryIndexing()
        #expect(retries == 0)
        fixture.settings.historyRetention = .oneWeek
        model.refreshFailedIndexingCount()
        let pending = model.pendingWork()
        model.stageTrash(item)
        model.commitPendingTrash()
        await pending.value
        await model.waitForReload()
        #expect(model.activeItems.isEmpty && model.failedIndexingCount == 0)
    }

    @Test func completingOCRIncludesNewTextFilesInTheFooter() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.add("first"), second = try fixture.add("second")
        let model = fixture.model()
        defer { model.release() }
        model.items = [first, second]
        await model.waitForDiskUsage()
        let baseline = try #require(model.totalDiskBytes)
        model.updateReading(2)
        for (index, item) in model.items.enumerated() {
            let stamp = try #require(fixture.store.stamp(of: item))
            try fixture.store.setText(String(repeating: "x", count: 4_096), of: item, readFrom: stamp)
            model.loadText(of: [item.id])
            model.updateReading(1 - index)
            if index == 0 { #expect(model.totalDiskBytes == baseline) }
        }
        await model.waitForDiskUsage()
        await model.pendingWork().value
        #expect(try #require(model.totalDiskBytes) >= baseline + 8_192)
        #expect(model.failedIndexingCount == 0)
    }

    @available(macOS 26, *)
    @Test func aCancelledExcerptDoesNotBlockTheReappearingCard() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = try fixture.add("photo")
        try fixture.store.setText("first second", of: item, readFrom: #require(fixture.store.stamp(of: item)))
        let model = fixture.model()
        defer { model.release() }
        model.items = [item]
        model.query = "first"
        model.loadText(of: [item.id])
        #expect(await model.waitForCurrentResults())
        // Both cards start on MainActor before the first task can resume from the index actor.
        let cancelled = Task.immediate { await model.loadExcerpt(for: item.id) }
        cancelled.cancel()
        let replacement = Task.immediate { await model.loadExcerpt(for: item.id) }
        await cancelled.value
        await replacement.value
        #expect(model.matches?[item.id]?.excerpt?.found == "first")
        model.query = "second"
        #expect(await model.waitForCurrentResults())
        await model.loadExcerpt(for: item.id)
        #expect(model.matches?[item.id]?.excerpt?.found == "second")
    }

    @Test(arguments: [0, 3])
    func confirmingAPreviewCannotApplyRetention(count: Int) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let selection = RetentionSelection(settings: fixture.settings) { _ in
            RetentionPreviewCounts(count: count, favorites: 0)
        }
        selection.select(.never, previewOnly: true)
        await selection.scan?.value
        let preview = try #require(selection.request)
        selection.confirm(preview)
        #expect(selection.request == nil && fixture.settings.historyRetention == .oneWeek)
        selection.select(.never)
        await selection.scan?.value
        if count > 0 {
            let live = try #require(selection.request)
            selection.confirm(preview)
            #expect(selection.request?.id == live.id && fixture.settings.historyRetention == .oneWeek)
            selection.confirm(live)
        }
        #expect(fixture.settings.historyRetention == .never)
    }

    @Test func printRequiresExactlyOneVisibleScreenshot() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.add("first"), second = try fixture.add("second")
        let recording = HistoryItem(kind: .recording, pixelWidth: 1, pixelHeight: 1, appName: nil, fileName: "movie.mp4")
        var printed: [UUID] = []
        fixture.actions.print = { item, _ in printed.append(item.id) }
        let model = fixture.model()
        defer { model.release() }
        model.items = [first, second, recording]
        #expect(!model.printSelection())
        model.selection = [first.id, second.id]
        #expect(!model.printSelection())
        model.selection = [recording.id]
        #expect(!model.printSelection())
        model.selection = [second.id]
        #expect(model.printSelection())
        #expect(printed == [second.id])
    }
}
