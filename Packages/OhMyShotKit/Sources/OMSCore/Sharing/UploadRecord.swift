import Foundation
import Observation
import OSLog

/// The source at the time an upload is requested. A legacy record has no version at all.
public enum UploadSourceVersion: Codable, Equatable, Sendable {
    /// The revision of the screenshot stored in History, including any marks.
    case screenshot(UUID)
    /// An exported recording, including a movie rendered by Studio.
    case recording(UUID)
    /// Standalone files and external projects.
    case untracked
    /// The current picture cannot be shared, e.g. it has edits not yet in its file.
    case unavailable

    public func matches(_ other: Self?) -> Bool {
        self != .unavailable && self == other
    }

    public var isVersioned: Bool {
        switch self {
        case .screenshot, .recording: true
        case .untracked, .unavailable: false
        }
    }
}

/// One finished upload, kept so its link can be copied again and the file removed from the storage later.
///
/// Records hold no secrets: a link is as private as the file's name in it (random by default), and a ShareX
/// deletion address or a custom server's deletion credential is the key to that one file, which the person
/// already has on their Mac.
public struct UploadRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The capture the file came from, while it is in the history; nil for a file uploaded from elsewhere.
    public var captureID: UUID?
    public let sourceVersion: UploadSourceVersion?
    /// A Finder edit can replace the primary without touching its History
    /// metadata. Old records without this field keep their revision check.
    public let sourceFile: RegularFileStamp?
    public var date: Date
    /// The name the file was uploaded under.
    public var fileName: String
    public var destinationID: UUID
    public var destinationName: String
    /// `S3`, `WebDAV` or `Custom HTTP`.
    public var destinationKind: String
    public let storageIdentity: UploadStorageIdentity?
    public var link: URL
    public var deletionURL: URL?
    /// When a presigned link stops working; nil for a link that does not expire.
    public var expiresAt: Date?
    /// Where the file is in the storage (an S3 key, or a path below the WebDAV folder), for the kinds that can
    /// be deleted with a signed request.
    public var remoteKey: String?
    /// What a custom server gave for deleting the file with the destination's deletion request; nil when the
    /// destination sent none when the file was uploaded.
    public var deletionCredential: DeletionCredential?

    public init(
        id: UUID = UUID(),
        captureID: UUID?,
        date: Date,
        fileName: String,
        destination: UploadDestination,
        result: UploadResult,
        sourceVersion: UploadSourceVersion? = nil, sourceFile: RegularFileStamp? = nil
    ) {
        self.id = id
        self.captureID = captureID
        self.sourceVersion = sourceVersion
        self.sourceFile = sourceFile
        self.date = date
        self.fileName = fileName
        destinationID = destination.id
        destinationName = destination.name
        destinationKind = destination.kindName
        storageIdentity = destination.storageIdentity
        link = result.link
        deletionURL = result.deletionURL
        expiresAt = result.expiresAt
        remoteKey = result.remoteKey
        deletionCredential = result.deletionCredential
    }

    public func isExpired(at now: Date = .now) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }

    /// How the file can be removed from the storage.
    public enum Removal: Equatable, Sendable {
        /// A request sent to the destination, which has to still exist: a signed DELETE (S3, WebDAV), or a custom
        /// server's deletion request with the credential its answer gave.
        case request
        /// The address the server gave for deleting, opened in the browser as ShareX does.
        case openAddress(URL)
    }

    public var removal: Removal? {
        if remoteKey != nil, storageIdentity != nil { return .request }
        if deletionCredential?.key != nil { return .request }
        if let deletionURL { return .openAddress(deletionURL) }
        return nil
    }

    /// Whether `other` is an upload of this one's file: one sent again under the same name to the same storage replaced
    /// it there, and one a custom server gave the same deletion credential is the same file.
    func isSameFile(as other: UploadRecord) -> Bool {
        guard other.destinationID == destinationID else { return false }
        let sameStoredFile = remoteKey != nil && storageIdentity != nil && other.storageIdentity == storageIdentity && other.remoteKey == remoteKey
        let sameCredential = deletionCredential?.key != nil && other.deletionCredential == deletionCredential
        return sameStoredFile || sameCredential
    }
}

/// What a custom server's answer gave for deleting the file it stored, kept with the upload so the destination's
/// deletion request can be sent for it later.
///
/// Kept in the record, not the Keychain: like a ShareX deletion address it can remove that one file and nothing
/// else, and the Keychain holds a destination's own secrets. A value the upload's request carried, such as a token
/// the server echoed back, is never kept here.
public struct DeletionCredential: Codable, Equatable, Sendable {
    /// What goes in the deletion address as `{key}`; nil when the answer had none where the destination looked.
    public var key: String?
    /// The scheme, host and port deletions went to when the file was uploaded. The credential is that server's: a
    /// destination changed to send deletions elsewhere is refused, as there it could name another file.
    public var origin: URL?

    public init(key: String?, origin: URL?) {
        self.key = key
        self.origin = origin
    }
}

extension DeletionCredential: CustomStringConvertible {
    /// Whether there is a key, never what it is, so a record written to a log doesn't give it away.
    public var description: String { key == nil ? "missing" : "kept" }
}

/// The finished uploads, newest first, saved as JSON beside the history.
///
/// The file is small (a few hundred records at most), read once when the store is made and written whole
/// after each change, so nothing here runs between uploads.
@MainActor
@Observable
public final class UploadRecordStore {
    public private(set) var records: [UploadRecord]
    @ObservationIgnored public var sourceVersion: @MainActor (UUID) -> UploadSourceVersion = { _ in .untracked }
    @ObservationIgnored public var sourceFile: @MainActor (UUID) -> RegularFileStamp? = { _ in nil }
    private var sourceChanges = 0

    @ObservationIgnored private let fileURL: URL?
    private enum LoadState {
        case ready
        case preserve(Data)
        case retryRead
    }
    @ObservationIgnored private var loadState: LoadState = .ready
    /// The most records kept; older ones are dropped as new ones arrive.
    public static let limit = 300

    /// - Parameter fileURL: nil keeps records in memory only, for tests.
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        records = []
        load()
    }

    private func load() {
        guard let fileURL else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let list = UploadList<UploadRecord>(data, decoder: .records)
            loadState = list.needsBackup ? .preserve(data) : .ready
            // A transient read failure can leave newer uploads waiting in memory.
            let pending = Set(records.map(\.id))
            records += list.items.filter { !pending.contains($0.id) }
            records.sort { $0.date > $1.date }
        } catch CocoaError.fileReadNoSuchFile {
            loadState = .ready
        } catch {
            loadState = .retryRead
            Log.upload.error("Reading the upload records failed: \(Log.kind(of: error), privacy: .public)")
        }
    }

    /// The standard location: Application Support, under this build's bundle identifier, beside the history.
    public static func standard() -> UploadRecordStore {
        UploadRecordStore(fileURL: AppFolders.support.appending(path: "Uploads.json"))
    }

    public func add(_ record: UploadRecord) {
        if case .retryRead = loadState { load() }
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        // Newest first by when the upload happened, whatever order they are added in.
        records.sort { $0.date > $1.date }
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
        save()
    }

    public func record(id: UUID) -> UploadRecord? {
        records.first { $0.id == id }
    }

    /// The newest record of a capture's uploads.
    public func latest(for captureID: UUID) -> UploadRecord? {
        records.first { $0.captureID == captureID }
    }

    /// Refresh the status of a row in Recent Uploads when its capture is edited.
    public func sourceDidChange() {
        sourceChanges &+= 1
    }

    /// Older or unversioned uploads stay in Recent Uploads, never on a different version's card.
    public func isCurrent(_ record: UploadRecord) -> Bool {
        _ = sourceChanges
        guard let id = record.captureID else { return record.sourceVersion == .untracked }
        return sourceVersion(id).matches(record.sourceVersion)
            && (record.sourceFile == nil || record.sourceFile == sourceFile(id))
    }

    /// The link of the newest unexpired upload of this version. An expired or forgotten link
    /// may reveal a previous upload of the same version, never one from before an edit.
    public func link(for captureID: UUID, at now: Date = .now) -> URL? {
        _ = sourceChanges
        guard records.contains(where: { $0.captureID == captureID }) else { return nil }
        let current = sourceVersion(captureID)
        let file = sourceFile(captureID)
        return records.first {
            $0.captureID == captureID && current.matches($0.sourceVersion)
                && ($0.sourceFile == nil || $0.sourceFile == file) && !$0.isExpired(at: now)
        }?.link
    }

    /// The newest upload of the capture that can be removed from its storage.
    public func removable(for captureID: UUID) -> UploadRecord? {
        records.first { $0.captureID == captureID && $0.removal != nil }
    }

    public func forget(id: UUID) {
        guard records.contains(where: { $0.id == id }) else { return }
        records.removeAll { $0.id == id }
        save()
    }

    /// Forgets `record` once its file was deleted from the storage, with every other upload of that same file, whose
    /// link went too. The records forgotten.
    @discardableResult
    public func forgetDeleted(_ record: UploadRecord) -> [UploadRecord] {
        let gone = records.filter { $0.id == record.id || record.isSameFile(as: $0) }
        guard !gone.isEmpty else { return [] }
        records.removeAll { item in gone.contains { $0.id == item.id } }
        save()
        return gone
    }

    public func forgetAll() {
        guard !records.isEmpty else { return }
        records = []
        save()
    }

    private func save() {
        guard let fileURL else { return }
        if case .retryRead = loadState { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if case .preserve(let original) = loadState {
                let backup = fileURL.deletingPathExtension().appendingPathExtension("recovery-\(UUID()).json")
                try original.write(to: backup, options: .withoutOverwriting)
                loadState = .ready
            }
            try JSONEncoder.records.encode(records).write(to: fileURL, options: .atomic)
        } catch {
            Log.upload.error("Saving the upload records failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
        }
    }
}
