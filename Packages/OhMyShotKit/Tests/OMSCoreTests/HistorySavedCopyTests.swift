import Darwin
import Foundation
import Testing
@testable import OMSCore

/// Where a capture's copy was saved last: kept in its record, and only good while the file is as it was written.
struct HistorySavedCopyTests {
    @Test func theSavedCopyOutlivesEditsAndIsLetGoOnceChanged() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HistorySavedCopyTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory.appending(path: "History"))
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        #expect(item.savedCopy == nil)
        let copy = directory.appending(path: "copy.png")
        try Data([1]).write(to: copy)
        let receipt = try #require(HistoryItem.SavedCopy(destination: copy, stagedAt: copy))
        try store.setSavedCopy(receipt, of: item)

        // An editor's record is from before the save; the edit and a favorite keep where the copy is.
        try store.replaceImage(of: item, with: Data([2]), pixelWidth: 1, pixelHeight: 1, annotations: Data([3]))
        #expect(throws: HistoryImageBatch.Failure.changed) { try store.setSavedCopy(nil, of: item) }
        try store.setFavorite(true, of: item)
        let kept = try #require(store.item(id: item.id)?.savedCopy)
        #expect(kept.unchangedURL(in: directory)?.path(percentEncoded: false) == copy.path(percentEncoded: false))

        try Data([1, 2, 3]).write(to: copy)
        #expect(kept.unchangedURL(in: directory) == nil)
        try FileManager.default.removeItem(at: copy)
        #expect(kept.unchangedURL(in: directory) == nil)
    }

    /// Show in Finder opens the copy only while it is of the picture as it is now.
    @Test func theCurrentCopyIsOfThePictureAsItIs() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory.appending(path: "History"))
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let copy = directory.appending(path: "copy.png")
        try Data([1]).write(to: copy)
        try store.setSavedCopy(HistoryItem.SavedCopy(destination: copy, stagedAt: copy), of: item)
        try store.setFavorite(true, of: item)
        let saved = try #require(store.item(id: item.id))
        #expect(saved.currentSavedURL(in: directory)?.lastPathComponent == "copy.png")
        #expect(saved.currentSavedURL(in: store.directory) == nil)
        // A record from before the revision was kept still loads, but cannot vouch for this export.
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        fields.removeValue(forKey: "savedRevision")
        let legacy = try JSONDecoder().decode(HistoryItem.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(legacy.savedCopy != nil && legacy.currentSavedURL(in: directory) == nil)

        let edited = try store.replaceImage(of: item, with: Data([2]), pixelWidth: 1, pixelHeight: 1, annotations: Data([3]))
        #expect(edited.savedCopy != nil && edited.currentSavedURL(in: directory) == nil)
        try Data([2]).write(to: copy)
        try store.setSavedCopy(HistoryItem.SavedCopy(destination: copy, stagedAt: copy), of: edited)
        let refreshed = try #require(store.item(id: item.id))
        #expect(refreshed.currentSavedURL(in: directory) == copy)
        try store.setSavedCopy(nil, of: refreshed)
        #expect(store.item(id: item.id)?.currentSavedURL(in: directory) == nil)
    }

    @Test(arguments: [false, true])
    func restoringSizeAndTimeDoesNotAuthorizeAnExternalEdit(replaced: Bool) throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "edited.png")
        try Data([1, 2]).write(to: file)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let receipt = try #require(HistoryItem.SavedCopy(destination: file, stagedAt: file))
        try Data([2, 1]).write(to: file, options: replaced ? .atomic : [])
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        #expect(receipt.unchangedURL(in: directory) == nil)
    }

    private func withExport(_ use: (URL, HistoryItem.SavedCopy) async throws -> Void) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "export.png")
        try Data([1, 2]).write(to: file)
        let receipt = try #require(HistoryItem.SavedCopy(destination: file, stagedAt: file))
        try await use(file, receipt)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["export.png"])
    }

    /// The validation hook runs just before the atomic exchange. An unrelated writer
    /// can still change the destination after every preflight check has succeeded.
    @Test(arguments: [false, true])
    func anInterveningEditSurvivesPublication(replacing: Bool) async throws {
        try await withExport { file, receipt in
            let foreign = Data([2, 1])
            let next = try await receipt.replace(at: file, with: Data([3])) {
                try foreign.write(to: file, options: replacing ? .atomic : [])
            }
            #expect(next == nil)
            #expect(try Data(contentsOf: file) == foreign)
        }
    }

    @Test func aCancelledOrStaleRenderDoesNotPublish() async throws {
        try await withExport { file, receipt in
            await #expect(throws: CancellationError.self) {
                try await receipt.replace(at: file, with: Data([3])) { throw CancellationError() }
            }
            await #expect(throws: HistoryImageBatch.Failure.changed) {
                try await receipt.replace(at: file, with: Data([3])) { throw HistoryImageBatch.Failure.changed }
            }
            let remaining = try Data(contentsOf: file)
            #expect(remaining == Data([1, 2]))
        }
    }

    @Test func newContentsRetainPrivateModeAndAccessList() async throws {
        try await withExport { file, receipt in
            let path = file.path(percentEncoded: false)
            try #require(chmod(path, 0o600) == 0)
            let text = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:execute\n"
            let acl = try #require(acl_from_text(text))
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            try #require(acl_set_file(path, ACL_TYPE_EXTENDED, acl) == 0)
            let key = "com.apple.metadata:_kMDItemUserTags"
            let tags = try PropertyListSerialization.data(fromPropertyList: ["Test\n6"], format: .binary, options: 0)
            let added = tags.withUnsafeBytes { setxattr(path, key, $0.baseAddress, $0.count, 0, 0) }
            try #require(added == 0)
            let next = try await receipt.replace(at: file, with: Data([8, 9, 10])) {}
            var after = Data(count: tags.count)
            _ = after.withUnsafeMutableBytes { getxattr(path, key, $0.baseAddress, $0.count, 0, 0) }
            #expect(after == tags)
            #expect(next?.unchangedURL(in: file.deletingLastPathComponent()) == file)
            #expect(try Data(contentsOf: file) == Data([8, 9, 10]))
            #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
            let actual = try #require(acl_get_file(path, ACL_TYPE_EXTENDED))
            defer { acl_free(UnsafeMutableRawPointer(actual)) }
            let raw = try #require(acl_to_text(actual, nil))
            defer { acl_free(raw) }
            #expect(String(cString: raw).contains(":deny:execute"))
        }
    }

    @Test func aReceiptCannotAdoptAnEditAfterPublicationOrEscapeTheFolder() async throws {
        try await withExport { file, receipt in
            let directory = file.deletingLastPathComponent()
            let next = try await receipt.replace(at: file, with: Data([8, 9])) {}
            let output = try #require(next)
            let json = try JSONEncoder().encode(output)
            #expect(!String(decoding: json, as: UTF8.self).contains(directory.path))
            let object = try JSONSerialization.jsonObject(with: json)
            var values = try #require(object as? [String: Any])
            values["name"] = "../export.png"
            let altered = try JSONDecoder().decode(HistoryItem.SavedCopy.self, from: JSONSerialization.data(withJSONObject: values))
            #expect(altered.unchangedURL(in: directory.appending(path: "other")) == nil)
            try Data([4, 5]).write(to: file)
            #expect(output.unchangedURL(in: directory) == nil)
        }
    }
}
