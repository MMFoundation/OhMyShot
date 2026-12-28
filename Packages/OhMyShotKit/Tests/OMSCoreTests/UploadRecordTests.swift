import Foundation
import Testing
@testable import OMSCore

@MainActor
struct UploadRecordTests {
    private func destination(_ configuration: UploadDestination.Configuration? = nil) -> UploadDestination {
        UploadDestination(name: "Mine", configuration: configuration ?? .s3(S3Settings(endpoint: URL(string: "https://s3.test")!, bucket: "bk")))
    }

    private func record(
        capture: UUID? = UUID(), date: Date = .now, expires: Date? = nil, key: String? = "a/b.png", deletion: URL? = nil,
        link: String = "https://x.test/b.png", to destination: UploadDestination? = nil, version: UploadSourceVersion? = .untracked
    ) -> UploadRecord {
        UploadRecord(
            captureID: capture, date: date, fileName: "b.png", destination: destination ?? self.destination(),
            result: UploadResult(link: URL(string: link)!, deletionURL: deletion, fileName: "b.png", expiresAt: expires, remoteKey: key),
            sourceVersion: version
        )
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "OMSRecords-\(UUID().uuidString)/Uploads.json")
    }

    @Test func recordsSurviveARelaunchNewestFirst() throws {
        let file = scratch()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = UploadRecordStore(fileURL: file)
        let first = record(date: .now.addingTimeInterval(-60))
        let second = record()
        store.add(first)
        store.add(second)
        let again = UploadRecordStore(fileURL: file)
        try #require(again.records.map(\.id) == [second.id, first.id])
        #expect(again.records[0].link == second.link)
        #expect(again.records[0].remoteKey == "a/b.png")
    }

    @Test func aDamagedFileIsAnEmptyList() throws {
        let file = scratch()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let original = Data("not json".utf8)
        try original.write(to: file)
        let store = UploadRecordStore(fileURL: file)
        #expect(store.records.isEmpty)
        let added = record()
        store.add(added)
        #expect(UploadRecordStore(fileURL: file).records.map(\.id) == [added.id])
        #expect(try backups(of: file) == [original])
    }

    private func backups(of file: URL) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Uploads.recovery-") }
            .map { try Data(contentsOf: $0) }
    }

    @Test func aBadEntryDoesNotHideNeighboringLinksOrLoseTheOriginalOnTheNextSave() throws {
        let file = scratch()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = record(date: now), last = record(date: now.addingTimeInterval(-1))
        var list = try #require(JSONSerialization.jsonObject(with: JSONEncoder.records.encode([first, last])) as? [[String: Any]])
        try #require(list.count == 2)
        var damaged = list[0]
        damaged["id"] = "bad-id"
        list.insert(damaged, at: 1)
        let original = try JSONSerialization.data(withJSONObject: list)
        try original.write(to: file)
        let store = UploadRecordStore(fileURL: file)
        #expect(store.records == [first, last])
        #expect(try Data(contentsOf: file) == original)
        let added = record(date: now.addingTimeInterval(1))
        store.add(added)
        let reopened = UploadRecordStore(fileURL: file)
        #expect(reopened.records == [added, first, last])
        reopened.forget(id: added.id)
        #expect(try backups(of: file) == [original])
    }

    @Test func anUnreadableListIsRetriedBeforeReplacingIt() throws {
        let file = scratch()
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = UploadRecordStore(fileURL: file)
        let pending = record(), added = record(), old = record()
        store.add(pending)
        #expect(try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        try FileManager.default.removeItem(at: file)
        try JSONEncoder.records.encode([old]).write(to: file)
        store.add(added)
        let again = UploadRecordStore(fileURL: file)
        #expect(Set(again.records.map(\.id)) == [old.id, pending.id, added.id])
        #expect(try backups(of: file).isEmpty)
    }

    @Test(arguments: [false, true])
    func onlyTheCurrentVersionCanSupplyALinkEvenAfterExpiryRelaunchOrForgetting(recording: Bool) throws {
        let url = scratch()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = UploadRecordStore(fileURL: url)
        let capture = UUID()
        let old: UploadSourceVersion = recording ? .recording(UUID()) : .screenshot(UUID())
        let redacted: UploadSourceVersion = recording ? .recording(UUID()) : .screenshot(UUID())
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let before = record(capture: capture, date: now, link: "https://x.test/a.png", version: old)
        let current = record(capture: capture, date: now.addingTimeInterval(5), expires: now.addingTimeInterval(60),
                             link: "https://x.test/b.png", version: redacted)
        let legacy = record(capture: capture, date: now.addingTimeInterval(15), link: "https://x.test/legacy.png", version: nil)
        store.sourceVersion = { _ in old }
        store.add(before)
        #expect(store.link(for: capture, at: now) == before.link)
        store.sourceVersion = { _ in redacted }
        #expect(!store.isCurrent(before))
        #expect(store.link(for: capture, at: now) == nil)
        store.add(current)
        // The older transfer finished after the marked-up picture, followed by a record from before versioning.
        store.add(record(capture: capture, date: now.addingTimeInterval(10), link: "https://x.test/late.png", version: old))
        store.add(legacy)
        let reopened = UploadRecordStore(fileURL: url)
        reopened.sourceVersion = { _ in redacted }
        #expect(reopened.records.count == 4)
        #expect(reopened.record(id: legacy.id) == legacy)
        #expect(!reopened.isCurrent(legacy))
        #expect(reopened.isCurrent(current))
        #expect(reopened.link(for: capture, at: now) == current.link)
        #expect(reopened.link(for: capture, at: now.addingTimeInterval(61)) == nil)
        reopened.sourceVersion = { _ in .unavailable }
        #expect(reopened.link(for: capture, at: now) == nil)
        reopened.sourceVersion = { _ in redacted }
        reopened.forget(id: current.id)
        #expect(reopened.link(for: capture, at: now) == nil)
        #expect(reopened.records.count == 3)
    }

    @Test func replacingTheSourceOutsideHistoryInvalidatesItsLinkAcrossRelaunch() throws {
        let log = scratch()
        let folder = log.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primary = folder.appending(path: "Current.png")
        try Data([1, 2, 3]).write(to: primary)
        let id = UUID(), revision = UploadSourceVersion.screenshot(UUID())
        let link = URL(string: "https://x.test/render.png")!
        let stamp = try #require(RegularFileStamp(primary))
        let upload = UploadRecord(captureID: id, date: .now, fileName: "render.png", destination: destination(),
                                  result: UploadResult(link: link, fileName: "render.png"), sourceVersion: revision,
                                  sourceFile: stamp)
        func open() -> UploadRecordStore {
            let store = UploadRecordStore(fileURL: log)
            store.sourceVersion = { _ in revision }
            store.sourceFile = { _ in RegularFileStamp(primary) }
            return store
        }
        let current = open()
        current.add(upload)
        #expect(open().link(for: id) == link)
        try Data([3, 2, 1]).write(to: primary, options: .atomic)
        for store in [current, open()] {
            #expect(store.link(for: id) == nil)
            #expect(!store.isCurrent(upload))
            #expect(store.latest(for: id)?.link == link)
        }
    }

    @Test func aCaptureFindsItsNewestWorkingLink() {
        let store = UploadRecordStore(fileURL: nil)
        let capture = UUID()
        let expiry = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let old = record(capture: capture, date: expiry.addingTimeInterval(-120), link: "https://x.test/old.png")
        let newer = record(capture: capture, date: expiry.addingTimeInterval(-60), expires: expiry, link: "https://x.test/new.png")
        store.add(old)
        store.add(newer)
        #expect(store.link(for: capture, at: expiry.addingTimeInterval(-1)) == newer.link)
        #expect(store.link(for: capture, at: expiry) == old.link)
        #expect(store.link(for: UUID(), at: expiry) == nil)
        #expect(newer.isExpired(at: expiry))
        #expect(!old.isExpired(at: expiry))
    }

    @Test func aLinkThatHasExpiredIsNotOffered() {
        let store = UploadRecordStore(fileURL: nil)
        let capture = UUID()
        store.add(record(capture: capture, expires: .now.addingTimeInterval(60)))
        #expect(store.link(for: capture) != nil)
        #expect(store.link(for: capture, at: .now.addingTimeInterval(120)) == nil)
    }

    @Test func deletingTheNewestUploadOffersTheOneBeforeUntilItExpires() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = UploadRecordStore(fileURL: nil)
        let capture = UUID()
        let older = record(capture: capture, date: now.addingTimeInterval(-120), expires: now.addingTimeInterval(3600), link: "https://x.test/older.png")
        let newest = record(capture: capture, date: now.addingTimeInterval(-60), link: "https://x.test/newest.png")
        store.add(older)
        store.add(newest)
        #expect(store.link(for: capture, at: now) == newest.link)
        store.forget(id: newest.id)
        #expect(store.link(for: capture, at: now) == older.link)
        #expect(store.link(for: capture, at: now.addingTimeInterval(3599)) == older.link)
        #expect(store.link(for: capture, at: now.addingTimeInterval(3600)) == nil)
    }

    @Test func deletingAFileForgetsEveryUploadOfIt() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = UploadRecordStore(fileURL: nil)
        let capture = UUID(), storage = destination()
        // Sent twice under its own name to the same storage, so the second replaced the first there; and once elsewhere.
        let first = record(capture: capture, date: now.addingTimeInterval(-180), key: "b.png", link: "https://x.test/1/b.png", to: storage)
        let elsewhere = record(capture: capture, date: now.addingTimeInterval(-120), key: "b.png", link: "https://y.test/b.png")
        let second = record(capture: capture, date: now.addingTimeInterval(-60), key: "b.png", link: "https://x.test/2/b.png", to: storage)
        store.add(first)
        store.add(elsewhere)
        store.add(second)
        let forgotten = store.forgetDeleted(second)
        #expect(Set(forgotten.map(\.id)) == [first.id, second.id])
        #expect(store.records.map(\.id) == [elsewhere.id])
        #expect(store.link(for: capture, at: now) == elsewhere.link)
    }

    @Test func aDeletedFileWithoutAKeyTakesOnlyItsOwnRecord() {
        let store = UploadRecordStore(fileURL: nil)
        let capture = UUID(), storage = destination()
        let older = record(capture: capture, date: .now.addingTimeInterval(-60), key: nil, deletion: URL(string: "https://x.test/delete/1"), to: storage)
        let newer = record(capture: capture, key: nil, deletion: URL(string: "https://x.test/delete/2"), to: storage)
        store.add(older)
        store.add(newer)
        #expect(store.forgetDeleted(newer).map(\.id) == [newer.id])
        #expect(store.records.map(\.id) == [older.id])
    }

    @Test func removalIsASignedRequestOrTheServersAddress() {
        #expect(record(key: "k").removal == .request)
        let address = URL(string: "https://x.test/delete/1")!
        #expect(record(key: nil, deletion: address).removal == .openAddress(address))
        #expect(record(key: nil).removal == nil)
        let store = UploadRecordStore(fileURL: nil)
        let capture = UUID()
        store.add(record(capture: capture, key: nil))
        #expect(store.removable(for: capture) == nil)
        let deletable = record(capture: capture)
        store.add(deletable)
        #expect(store.removable(for: capture)?.id == deletable.id)
    }

    @Test func forgettingTakesARecordOffTheListAndTheFile() {
        let file = scratch()
        let store = UploadRecordStore(fileURL: file)
        let kept = record(), gone = record()
        store.add(kept)
        store.add(gone)
        store.forget(id: gone.id)
        #expect(UploadRecordStore(fileURL: file).records.map(\.id) == [kept.id])
        store.forgetAll()
        #expect(UploadRecordStore(fileURL: file).records.isEmpty)
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    @Test func theListIsCapped() {
        let store = UploadRecordStore(fileURL: nil)
        for _ in 0..<(UploadRecordStore.limit + 20) { store.add(record()) }
        #expect(store.records.count == UploadRecordStore.limit)
    }
}
