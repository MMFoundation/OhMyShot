import AVFoundation
import Darwin
import Foundation
import OMSCore
import OMSStudio

/// Where recordings are written while they run, and what a crash left there.
///
/// Each recording in progress is a movie written in fragments plus a small record of when it began and what
/// was in front. A finished recording leaves nothing here; anything found at launch was cut short, and is
/// readable up to its last fragment, so it can still be finished and kept.
public struct RecordingDrafts: Sendable {
    /// What is known about a recording before it is finished.
    public struct Info: Codable, Equatable, Sendable {
        /// Size and modification time of the History movie when it was kept, so recovery can detect if
        /// the movie was replaced (for example, trimmed in the recording editor) before relaunching.
        public struct KeptMovie: Codable, Equatable, Sendable {
            public var byteCount: Int64
            /// `Date.timeIntervalSince1970` of the kept movie's modification date, preserving sub-second precision.
            public var modifiedAt: TimeInterval

            public init(byteCount: Int64, modifiedAt: TimeInterval) {
                self.byteCount = byteCount
                self.modifiedAt = modifiedAt
            }

            public static func measure(at url: URL) -> KeptMovie? {
                try? FileSnapshot(at: url)?.fingerprint
            }
        }

        public var startedAt: Date
        /// The app that was in front when recording began, for the file's name.
        public var appName: String?
        /// What it is kept as. For an older or missing record, inspect the tracks before assuming video.
        public var output: RecordingOutput?
        /// The recorded display's pixels per point, which sizes a GIF as things were on screen.
        public var pixelsPerPoint: Double?
        /// The history entry already created for this draft's movie while Studio sidecar assets still
        /// remain to be copied or written into it.
        public var keptHistoryID: UUID?
        /// Fingerprint of the History movie at the time `keptHistoryID` was recorded.
        public var keptMovie: KeptMovie?
        /// A later Studio export may have a shorter timeline than this draft.
        private(set) var originalDuration: TimeInterval?
        /// Keep the project independently decodable so an incompatible project never hides the History link.
        private var projectV1: Data?
        /// Whether the voice is still to be isolated in the microphone's track (`VoiceIsolation`) before the recording
        /// is kept: Voice Isolation was on when it began. Nil once it has been, or when it wasn't wanted.
        public var isolatesVoice: Bool?

        public init(
            startedAt: Date, appName: String?, output: RecordingOutput = .video,
            pixelsPerPoint: Double? = nil, keptHistoryID: UUID? = nil, keptMovie: KeptMovie? = nil, isolatesVoice: Bool? = nil
        ) {
            self.startedAt = startedAt
            self.appName = appName
            self.output = output
            self.pixelsPerPoint = pixelsPerPoint
            self.keptHistoryID = keptHistoryID
            self.keptMovie = keptMovie
            self.isolatesVoice = isolatesVoice
        }

        public func recordingProject(_ project: StudioProject, originalDuration: TimeInterval?) throws -> Self {
            var info = self
            info.projectV1 = try JSONEncoder().encode(project)
            info.originalDuration = originalDuration
            return info
        }

        public func intendedProject() throws -> StudioProject? {
            try projectV1.map { try JSONDecoder().decode(StudioProject.self, from: $0) }
        }
    }

    /// Fresh file identity across async probes. Only a confirmed missing path is reported as absent.
    struct FileSnapshot: Equatable {
        let device: dev_t
        let inode: ino_t
        let fingerprint: Info.KeptMovie

        init?(at url: URL) throws {
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0 else {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadUnknown) }
            device = info.st_dev
            inode = info.st_ino
            fingerprint = Info.KeptMovie(
                byteCount: info.st_size,
                modifiedAt: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
            )
        }
    }

    /// Minimum free space required on the draft volume before starting a recording (500 MiB).
    public static let minimumFreeBytesToStart: Int64 = 500 * 1_024 * 1_024
    /// Minimum free space kept while recording; dropping below this stops early so finishing still has room (250 MiB).
    public static let minimumFreeBytesWhileRecording: Int64 = 250 * 1_024 * 1_024
    /// How long an unreadable leftover movie draft stays on disk before launch recovery discards it (7 days).
    public static let unreadableDraftRetention: TimeInterval = 7 * 86_400

    public enum DiskSpaceStatus: Equatable, Sendable {
        case sufficient(availableBytes: Int64?)
        case insufficient(availableBytes: Int64, requiredBytes: Int64)
    }

    public enum RestartDecision: Equatable, Sendable {
        /// Enough free space exists to start a replacement recording: discard the current session and restart.
        case restart
        /// Free space is below `minimumFreeBytesToStart`: keep the current session recording so it can be stopped and kept.
        case keepCurrent(availableBytes: Int64, requiredBytes: Int64)
    }

    /// One recording in progress, or left behind.
    public struct Draft: Equatable, Sendable {
        public let id: UUID
        public let movieURL: URL
        public let info: Info?

        /// Only Studio writes a separate camera movie. With the record gone, treating such a
        /// draft as plain Video would discard its camera as soon as the screen movie was kept.
        public func resolvedOutput() async -> RecordingOutput {
            if let output = info?.output { return output }
            if mayHaveCameraMovie { return .studio }
            // Never drop a picture track just because a video probe failed temporarily.
            if let tracks = try? await AVURLAsset(url: movieURL).loadTracks(withMediaType: .video),
               tracks.isEmpty, await RecordingDrafts.hasReadableAudio(at: movieURL) { return .audio }
            return .video
        }

        /// Where a Studio recording's camera is written beside it, in a movie of its own.
        public var cameraURL: URL {
            movieURL.deletingPathExtension().appendingPathExtension("camera.mov")
        }

        /// A missing screen movie does not make its camera disposable. Even a fragmented
        /// QuickTime file may be recoverable. Only discard a stub too short for a single
        /// atom header (32-bit size and type), never a recording we could not inspect.
        var cameraSnapshot: FileSnapshot? {
            get throws {
                guard let camera = try FileSnapshot(at: cameraURL), camera.fingerprint.byteCount >= 8 else { return nil }
                return camera
            }
        }

        fileprivate var mayHaveCameraMovie: Bool {
            do { return try cameraSnapshot != nil } catch { return true }
        }

        /// Where a Studio recording's telemetry checkpoint is written beside it.
        public var telemetryURL: URL {
            movieURL.deletingPathExtension().appendingPathExtension("telemetry.json")
        }

        /// Where the movie is written again with the voice isolated, before it takes the movie's place.
        public var voiceURL: URL {
            movieURL.deletingPathExtension().appendingPathExtension("voice.mov")
        }
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The standard location: Application Support, under this build's bundle identifier.
    public static func standard() -> RecordingDrafts {
        RecordingDrafts(directory: AppFolders.support.appending(path: "Recordings in Progress", directoryHint: .isDirectory))
    }

    /// Checks free space on the volume hosting the drafts folder. Uses the nearest existing ancestor when
    /// the drafts folder has not been created yet.
    public func checkDiskSpace(
        requiring minimumBytes: Int64,
        measure: (URL) -> Int64? = Self.volumeAvailableBytes(at:)
    ) -> DiskSpaceStatus {
        let probe = Self.existingAncestor(of: directory)
        guard let available = measure(probe) else { return .sufficient(availableBytes: nil) }
        if available < minimumBytes {
            return .insufficient(availableBytes: available, requiredBytes: minimumBytes)
        }
        return .sufficient(availableBytes: available)
    }

    /// Decides whether a running recording can safely restart without discarding the current recording only
    /// to have its replacement refused by the startup disk-space gate.
    public func restartDecision(
        measure: (URL) -> Int64? = Self.volumeAvailableBytes(at:)
    ) -> RestartDecision {
        switch checkDiskSpace(requiring: Self.minimumFreeBytesToStart, measure: measure) {
        case .sufficient:
            return .restart
        case .insufficient(let available, let required):
            return .keepCurrent(availableBytes: available, requiredBytes: required)
        }
    }

    public static func volumeAvailableBytes(at url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage { return important }
        return values.volumeAvailableCapacity.map { Int64($0) }
    }

    private static func existingAncestor(of url: URL) -> URL {
        var current = url
        while !FileManager.default.fileExists(atPath: current.path(percentEncoded: false)) {
            let parent = current.deletingLastPathComponent()
            if parent.path(percentEncoded: false) == current.path(percentEncoded: false) { break }
            current = parent
        }
        return current
    }

    /// Makes room for a new recording and notes when it began. The movie is written at the draft's URL.
    public func create(_ info: Info, id: UUID = UUID()) throws -> Draft {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let draft = Draft(id: id, movieURL: directory.appending(path: "\(id.uuidString).mov"), info: info)
        try JSONEncoder.drafts.encode(info).write(to: infoURL(for: id), options: .atomic)
        return draft
    }

    /// Records that this draft's movie is already in History as `historyID` (plus its file fingerprint when
    /// provided) and removes the draft's screen movie only after that link is safely on disk, unless
    /// `removingMovie` is false: a Studio recording's sounds are still to be read from it. If writing the
    /// link fails, the draft movie stays on disk so launch recovery does not strand the draft's Studio assets.
    @discardableResult
    public func markKeptInHistory(
        _ draft: Draft,
        historyID: UUID,
        keptMovie: Info.KeptMovie? = nil,
        removingMovie: Bool = true,
        project: StudioProject? = nil,
        originalDuration: TimeInterval? = nil,
        writeInfo: (Data, URL) throws -> Void = { data, url in
            try data.write(to: url, options: .atomic)
        }
    ) throws -> Draft {
        var info = draft.info ?? Info(startedAt: .now, appName: nil, output: .studio)
        if let project { info = try info.recordingProject(project, originalDuration: originalDuration) }
        info.keptHistoryID = historyID
        info.keptMovie = keptMovie
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder.drafts.encode(info)
        try writeInfo(data, infoURL(for: draft.id))
        if removingMovie { try? FileManager.default.removeItem(at: draft.movieURL) }
        return Draft(id: draft.id, movieURL: draft.movieURL, info: info)
    }

    /// Notes `info` as what is known about `draft` now, as the draft it returns has it.
    public func record(_ info: Info, for draft: Draft) throws -> Draft {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder.drafts.encode(info).write(to: infoURL(for: draft.id), options: .atomic)
        return Draft(id: draft.id, movieURL: draft.movieURL, info: info)
    }

    /// Whether `url` holds a video track with positive duration that AVFoundation can open for reading.
    public static func hasReadableVideo(at url: URL) async -> Bool {
        await hasReadableTrack(of: .video, at: url)
    }

    /// Whether `url` holds an audio track with positive duration that AVFoundation can open for reading: a recording of
    /// sound alone has no other.
    public static func hasReadableAudio(at url: URL) async -> Bool {
        await hasReadableTrack(of: .audio, at: url)
    }

    private static func hasReadableTrack(of type: AVMediaType, at url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return false }
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: type), !tracks.isEmpty,
              let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0
        else { return false }
        for track in tracks {
            guard let reader = try? AVAssetReader(asset: asset) else { continue }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            guard reader.startReading() else { continue }
            reader.cancelReading()
            return true
        }
        return false
    }

    /// Removes `draft` only when it is not a partial Studio draft linked to a History entry, its movie file
    /// is older than `unreadableDraftRetention`, neither picture nor sound is readable, and no camera movie remains.
    @discardableResult
    public func pruneIfExpiredAndUnreadable(
        _ draft: Draft,
        now: Date = .now,
        removeMovie: (URL) throws -> Void = { url in
            guard unlink(url.path(percentEncoded: false)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        },
        isReadable: ((URL) async -> Bool)? = nil
    ) async -> Bool {
        guard draft.info?.keptHistoryID == nil, let movie = try? FileSnapshot(at: draft.movieURL),
              movie.fingerprint.modifiedAt < now.timeIntervalSince1970 - Self.unreadableDraftRetention,
              FileManager.default.isReadableFile(atPath: draft.movieURL.path(percentEncoded: false))
        else { return false }
        if let isReadable {
            if await isReadable(draft.movieURL) { return false }
        } else {
            if await Self.hasReadableVideo(at: draft.movieURL) { return false }
            if await Self.hasReadableAudio(at: draft.movieURL) { return false }
        }
        do {
            guard !Task.isCancelled, !draft.mayHaveCameraMovie, try FileSnapshot(at: draft.movieURL) == movie else { return false }
            let record = infoURL(for: draft.id)
            if try FileSnapshot(at: record) != nil {
                let latest = try JSONDecoder.records.decode(Info.self, from: Data(contentsOf: record))
                guard latest.keptHistoryID == nil else { return false }
            }
            try removeMovie(draft.movieURL)
            guard try FileSnapshot(at: draft.movieURL) == nil else { return false }
        } catch {
            return false
        }
        _ = removeSidecars(of: draft)
        return true
    }

    /// Record an explicit discard before waiting for the screen and camera writers to stop.
    public func markDiscarded(_ draft: Draft) throws {
        try Data().write(to: discardURL(for: draft.id), options: .atomic)
    }

    /// Removes a draft, its movies, its telemetry checkpoint, and its record.
    public func remove(_ draft: Draft) {
        if Self.removeFile(draft.movieURL), removeSidecars(of: draft) {
            _ = Self.removeFile(discardURL(for: draft.id))
        }
    }

    private static func removeFile(_ url: URL) -> Bool {
        unlink(url.path(percentEncoded: false)) == 0 || errno == ENOENT
    }

    private func removeSidecars(of draft: Draft) -> Bool {
        var removed = true
        for url in [draft.cameraURL, draft.voiceURL, draft.telemetryURL, infoURL(for: draft.id)] {
            if !Self.removeFile(url) { removed = false }
        }
        return removed
    }

    /// The drafts on disk except `excluding` (those still recording), oldest first. A record whose movie never
    /// got written is removed on the way, unless it points to a kept History entry whose Studio assets
    /// still need recovery or the camera survives without its screen movie.
    public func leftovers(excluding: Set<UUID> = []) -> [Draft] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return [] }
        var drafts: [Draft] = []
        var protected = excluding
        for name in names where name.hasSuffix(".discarded") {
            guard let id = UUID(uuidString: String(name.dropLast(".discarded".count))), protected.insert(id).inserted else { continue }
            remove(Draft(id: id, movieURL: directory.appending(path: "\(id.uuidString).mov"), info: nil))
        }
        for name in names where name.hasSuffix(".json") {
            guard let id = UUID(uuidString: String(name.dropLast(5))), !protected.contains(id) else { continue }
            let movie = directory.appending(path: "\(id.uuidString).mov")
            let info = FileManager.default.contents(atPath: infoURL(for: id).path(percentEncoded: false))
                .flatMap { try? JSONDecoder.records.decode(Info.self, from: $0) }
            guard FileManager.default.fileExists(atPath: movie.path(percentEncoded: false)) || info?.keptHistoryID != nil else {
                // A damaged link may be all that remains beside a kept camera and telemetry.
                let draft = Draft(id: id, movieURL: movie, info: info)
                if info == nil || names.contains(movie.lastPathComponent) || draft.mayHaveCameraMovie {
                    protected.insert(id)
                } else {
                    _ = removeSidecars(of: draft)
                }
                continue
            }
            drafts.append(Draft(id: id, movieURL: movie, info: info))
        }
        for name in names where name.hasSuffix(".mov") {
            // A movie without its record still holds a recording.
            guard let id = UUID(uuidString: String(name.dropLast(4))), !protected.contains(id), !drafts.contains(where: { $0.id == id }) else { continue }
            drafts.append(Draft(id: id, movieURL: directory.appending(path: name), info: nil))
        }
        let keptIDs = Set(drafts.map(\.id))
        for name in names {
            guard let id = Self.owner(ofFileBesideAMovie: name), !protected.contains(id), !keptIDs.contains(id) else { continue }
            let orphan = Draft(id: id, movieURL: directory.appending(path: "\(id.uuidString).mov"), info: nil)
            if orphan.mayHaveCameraMovie {
                protected.insert(id)
                continue
            }
            _ = Self.removeFile(directory.appending(path: name))
        }
        return drafts.sorted { ($0.info?.startedAt ?? .distantPast) < ($1.info?.startedAt ?? .distantPast) }
    }

    /// What a draft keeps beside its movie: the pointer's telemetry, the camera's movie, and the movie written again with
    /// the voice isolated.
    private static let besideAMovie = [".telemetry.json", ".camera.mov", ".voice.mov"]

    /// The draft a file kept beside its movie belongs to, by the file's name; nil for any other file.
    static func owner(ofFileBesideAMovie name: String) -> UUID? {
        guard let suffix = besideAMovie.first(where: { name.hasSuffix($0) }) else { return nil }
        return UUID(uuidString: String(name.dropLast(suffix.count)))
    }

    private func infoURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }

    private func discardURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).discarded")
    }
}

/// A draft's notes are written compact, without the pretty printing of the records `JSONEncoder.records` writes; they
/// are read back as those are (`JSONDecoder.records`).
private extension JSONEncoder {
    static var drafts: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
