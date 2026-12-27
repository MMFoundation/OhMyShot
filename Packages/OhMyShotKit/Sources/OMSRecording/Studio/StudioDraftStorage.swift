import AVFoundation
import Foundation
import OMSCore
import OMSMedia
import OMSStudio
import OSLog

/// What a Studio recording keeps beside its draft movie so a crash, forced quit, or partial save failure
/// can recover the recording into Studio with its cursor, clicks, keys, and camera aligned to the movie.
nonisolated public struct StudioDraftTelemetry: Codable, Equatable, Sendable {
    public struct Pause: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double?

        public init(start: Double, end: Double? = nil) {
            self.start = start
            self.end = end
        }
    }

    public struct CameraFillChange: Codable, Equatable, Sendable {
        public var time: Double
        public var fills: Bool

        public init(time: Double, fills: Bool) {
            self.time = time
            self.fills = fills
        }
    }

    /// Raw host-clock telemetry while recording (`isRetimed == false`), or movie-timeline telemetry once
    /// stopped (`isRetimed == true`).
    public var telemetry: StudioTelemetry
    public var isRetimed: Bool
    /// Host-clock seconds of the screen movie's first frame.
    public var movieStart: Double?
    /// Pause intervals in host-clock seconds (an open pause has `end == nil`).
    public var pauses: [Pause]
    /// Host-clock seconds of the camera movie's first frame, when a camera movie is recorded.
    public var cameraStart: Double?
    public var cameraFills: [CameraFillChange]
    public var cameraBubble: StudioProject.Camera?
    public var cameraWanted: Bool
    public var showsClicks: Bool
    public var showsKeystrokes: Bool
    public var showsCursor: Bool?

    public init(
        telemetry: StudioTelemetry,
        isRetimed: Bool,
        movieStart: Double? = nil,
        pauses: [Pause] = [],
        cameraStart: Double? = nil,
        cameraFills: [CameraFillChange] = [],
        cameraBubble: StudioProject.Camera? = nil,
        cameraWanted: Bool = false,
        showsClicks: Bool = true,
        showsKeystrokes: Bool = true,
        showsCursor: Bool = true
    ) {
        self.telemetry = telemetry
        self.isRetimed = isRetimed
        self.movieStart = movieStart
        self.pauses = pauses
        self.cameraStart = cameraStart
        self.cameraFills = cameraFills
        self.cameraBubble = cameraBubble
        self.cameraWanted = cameraWanted
        self.showsClicks = showsClicks
        self.showsKeystrokes = showsKeystrokes
        self.showsCursor = showsCursor
    }

    /// Resolves this draft telemetry onto the finished movie's timeline (`0...movieDuration`).
    public func resolvedTelemetry(movieDuration: Double, hasCameraFile: Bool) -> StudioTelemetry {
        if isRetimed, !hasCameraFile || telemetry.camera != nil {
            var resolved = telemetry.retimed(start: 0, pauses: [], movieDuration: movieDuration)
            if resolved.camera != nil, !hasCameraFile {
                resolved.camera = nil
                resolved.cameraFailed = true
            }
            return resolved
        }
        // A camera writer can fail to finalize yet leave readable fragments. Its checkpoint
        // still has host-clock timing, even when the pointer was already retimed.
        var raw = isRetimed
            ? StudioTelemetry(width: telemetry.width, height: telemetry.height, pixelsPerPoint: telemetry.pixelsPerPoint)
            : TelemetryRecorder.ordered(telemetry)
        let start = movieStart ?? Self.earliestHostTime(in: raw) ?? cameraStart ?? 0
        var ranges: [ClosedRange<Double>] = pauses.compactMap { pause in
            guard let end = pause.end, end > pause.start else { return nil }
            return pause.start...end
        }
        let completedPaused = ranges.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        let openPauseStart = pauses.last.flatMap { $0.end == nil ? $0.start : nil }
        if let openPauseStart {
            ranges.append(openPauseStart...Double.greatestFiniteMagnitude)
        }
        let endHost = openPauseStart ?? (start + max(0, movieDuration) + completedPaused)
        if hasCameraFile {
            raw.cameraFailed = nil
            raw.camera = StudioTelemetry.Camera(
                start: cameraStart ?? start, fills: Self.cameraFillIntervals(cameraFills, endingAt: endHost),
                bubble: cameraBubble ?? StudioProject.Camera()
            )
        } else if cameraWanted {
            raw.cameraFailed = true
        }
        let moved = raw.retimed(start: start, pauses: ranges, movieDuration: movieDuration)
        guard isRetimed else { return moved }
        var resolved = telemetry.retimed(start: 0, pauses: [], movieDuration: movieDuration)
        resolved.camera = moved.camera
        resolved.cameraFailed = nil
        return resolved
    }

    /// Closes an unfinished camera fill at the recording's last host-clock timestamp.
    public static func cameraFillIntervals(_ changes: [CameraFillChange], endingAt end: Double) -> [ClosedRange<Double>] {
        var fills: [ClosedRange<Double>] = []
        var since: Double?
        for change in changes {
            if change.fills, since == nil { since = change.time }
            if !change.fills, let began = since {
                if change.time > began { fills.append(began...change.time) }
                since = nil
            }
        }
        if let began = since, end > began { fills.append(began...end) }
        return fills
    }

    private static func earliestHostTime(in telemetry: StudioTelemetry) -> Double? {
        [telemetry.samples.first?.time, telemetry.clicks.first?.time, telemetry.keys.first?.time]
            .compactMap(\.self)
            .min()
    }
}

extension RecordingDrafts.Draft {
    /// Recover an unlinked recording before handing its movie to History. A missing checkpoint
    /// can be rebuilt for a camera recording. An unreadable one may still contain the only
    /// copy of its timing, so leave the draft intact for a later retry.
    @concurrent public func recoveredTelemetry(
        for output: RecordingOutput, pixelWidth: Int, pixelHeight: Int, duration: Double, live: StudioTelemetry? = nil
    ) async throws -> (telemetry: StudioTelemetry, checkpoint: StudioDraftTelemetry)? {
        guard output == .studio || output == .video else { return nil }
        let camera = try cameraSnapshot
        let checkpoint: StudioDraftTelemetry
        if let camera {
            guard output == .studio, await RecordingDrafts.hasReadableVideo(at: cameraURL),
                  try RecordingDrafts.FileSnapshot(at: cameraURL) == camera else { throw CocoaError(.fileReadUnknown) }
            try Task.checkCancellation()
            if try RecordingDrafts.FileSnapshot(at: telemetryURL) != nil {
                checkpoint = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: telemetryURL))
            } else {
                // With no surviving timing record, align the two beginnings. Don't invent cursor,
                // click or keyboard activity. Keep this checkpoint for a partial History save.
                let scale = info?.pixelsPerPoint.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
                let bubble = try info?.intendedProject()?.camera ?? StudioProject.Camera()
                var telemetry = live ?? StudioTelemetry(
                    width: Double(pixelWidth) / scale, height: Double(pixelHeight) / scale, pixelsPerPoint: scale
                )
                telemetry.camera = .init(start: 0, bubble: bubble)
                telemetry.cameraFailed = nil
                checkpoint = StudioDraftTelemetry(
                    telemetry: telemetry, isRetimed: true, cameraWanted: true, showsClicks: false,
                    showsKeystrokes: false, showsCursor: false
                )
                try JSONEncoder().encode(checkpoint).write(to: telemetryURL, options: .atomic)
            }
        } else {
            guard let data = try? Data(contentsOf: telemetryURL),
                  let saved = try? JSONDecoder().decode(StudioDraftTelemetry.self, from: data) else { return nil }
            checkpoint = saved
        }
        return (checkpoint.resolvedTelemetry(movieDuration: duration, hasCameraFile: camera != nil), checkpoint)
    }
}

/// Serializes incremental Studio telemetry checkpoints off the main actor so recording stays responsive
/// and a crash or forced quit still leaves usable pointer/zoom/camera metadata in the drafts folder.
public actor StudioDraftCheckpointer {
    private struct Version: Equatable {
        let samples: Int
        let clicks: Int
        let releasedClicks: Int
        let keys: Int
        let cursors: Int
        let windowGeometries: Int
        let movieStart: Double?
        let pauses: Int
        let openPause: Bool
        let cameraStart: Double?
        let cameraFills: Int
        let cameraBubble: StudioProject.Camera?

        /// Whether the movie's timeline (its start, pauses, and camera) is as in `other`, so only new pointer
        /// readings, clicks, or keys are left to write.
        func hasTimeline(of other: Version) -> Bool {
            movieStart == other.movieStart && pauses == other.pauses && openPause == other.openPause
                && cameraStart == other.cameraStart && cameraFills == other.cameraFills
                && cameraBubble == other.cameraBubble
        }
    }

    private var lastVersion: Version?
    private var isStopped = false
    private let minimumInterval: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private var nextWrite: ContinuousClock.Instant?

    /// Each checkpoint writes everything recorded so far, so one that only adds readings waits at least
    /// `minimumInterval`, and fifty times as long as the last write took, keeping a long recording's
    /// checkpoints to a small share of a core.
    public init(minimumInterval: Duration = .seconds(10)) {
        self.init(minimumInterval: minimumInterval, now: { ContinuousClock.now })
    }

    init(minimumInterval: Duration = .seconds(10), now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.minimumInterval = minimumInterval
        self.now = now
    }

    /// Writes an incremental checkpoint atomically to `url` when the recording's telemetry state changed.
    public func checkpoint(_ draft: StudioDraftTelemetry, to url: URL) {
        guard !isStopped else { return }
        let releasedClicks = draft.telemetry.clicks.reduce(into: 0) { count, click in
            if click.releaseTime != nil { count += 1 }
        }
        let version = Version(
            samples: draft.telemetry.samples.count,
            clicks: draft.telemetry.clicks.count,
            releasedClicks: releasedClicks,
            keys: draft.telemetry.keys.count,
            cursors: draft.telemetry.cursors.count,
            windowGeometries: draft.telemetry.windowGeometry?.count ?? 0,
            movieStart: draft.movieStart,
            pauses: draft.pauses.count,
            openPause: draft.pauses.last?.end == nil && !draft.pauses.isEmpty,
            cameraStart: draft.cameraStart,
            cameraFills: draft.cameraFills.count,
            cameraBubble: draft.cameraBubble
        )
        guard version != lastVersion else { return }
        let current = now()
        if let lastVersion, version.hasTimeline(of: lastVersion), let nextWrite, current < nextWrite { return }
        let began = ContinuousClock.now
        do {
            try write(draft, to: url)
            lastVersion = version
            let elapsed = began.duration(to: ContinuousClock.now)
            nextWrite = now() + max(minimumInterval, elapsed * 50)
        } catch {
            Log.studio.error("Writing Studio telemetry checkpoint failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
        }
    }

    /// Writes the finalized draft telemetry and suppresses any further periodic checkpoints.
    public func saveFinal(_ draft: StudioDraftTelemetry, to url: URL) throws {
        isStopped = true
        try write(draft, to: url)
    }

    private func write(_ draft: StudioDraftTelemetry, to url: URL) throws {
        var normalized = draft
        if !normalized.isRetimed {
            normalized.telemetry = TelemetryRecorder.ordered(normalized.telemetry)
        }
        try JSONEncoder().encode(normalized).write(to: url, options: .atomic)
    }

    /// Stops any queued checkpoints from writing after a recording is discarded.
    public func cancel() {
        isStopped = true
    }
}

/// Outcome of persisting a Studio project's sidecar assets beside the kept screen recording.
nonisolated public struct StudioProjectSaveResult: Equatable, Sendable {
    public var savedTelemetry: Bool
    public var savedProject: Bool
    public var expectedCamera: Bool
    public var savedCamera: Bool
    /// Whether this call actually copied `camera.mov` onto disk (as opposed to finding it already present).
    public var wroteCamera: Bool
    /// Whether this call actually wrote or updated `telemetry.json` on disk.
    public var wroteTelemetry: Bool
    public var errorDescription: String?

    public var isComplete: Bool {
        savedTelemetry && savedProject && (!expectedCamera || savedCamera)
    }

    /// Whether this save added or updated Studio media (`camera.mov` or `telemetry.json`).
    public var addedMedia: Bool {
        wroteCamera || wroteTelemetry
    }

    public init(
        savedTelemetry: Bool,
        savedProject: Bool,
        expectedCamera: Bool,
        savedCamera: Bool,
        wroteCamera: Bool = false,
        wroteTelemetry: Bool = false,
        errorDescription: String? = nil
    ) {
        self.savedTelemetry = savedTelemetry
        self.savedProject = savedProject
        self.expectedCamera = expectedCamera
        self.savedCamera = savedCamera
        self.wroteCamera = wroteCamera
        self.wroteTelemetry = wroteTelemetry
        self.errorDescription = errorDescription
    }
}

/// Outcome of retrying missing Studio sidecar assets for a draft whose movie is already in History.
nonisolated public enum StudioRecoveryOutcome: Equatable, Sendable {
    /// Every expected Studio asset is now present in the history entry's Studio folder; the draft can be removed.
    case completed(StudioProjectSaveResult)
    /// At least one Studio asset still could not be saved; keep the draft for a later retry.
    case incomplete(StudioProjectSaveResult)
    /// The linked history entry's movie was replaced after it was kept (e.g. trimmed in the recording editor),
    /// so recovered telemetry and camera no longer match it and the draft should be discarded.
    case movieReplaced
    /// The linked history entry is gone; safe to discard the draft.
    case discarded
}

/// Persists Studio sidecar assets (`camera.mov`, `telemetry.json`, `project.json`) non-destructively so
/// the caller only deletes the source draft when every expected asset landed cleanly.
nonisolated public enum StudioProjectStorage {
    /// A newly upgraded quick edit must be complete on first appearance. An incomplete project folder would
    /// make a retry skip the quick edits and leave a future launch opening an empty timeline.
    @concurrent public static func createTimeline(
        for item: HistoryItem, in history: HistoryStore, telemetry: StudioTelemetry, project: StudioProject,
        writeData: @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) async throws {
        let manager = FileManager.default, destination = history.studioURL(for: item)
        guard !history.hasStudioProject(item) else { throw CocoaError(.fileWriteFileExists) }
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: staging) }
        let folder = staging.appending(path: "Timeline", directoryHint: .isDirectory)
        let result = save(telemetry: telemetry, project: project, cameraURL: nil, to: folder, writeData: writeData)
        guard result.isComplete else { throw CocoaError(.fileWriteUnknown) }
        let decoder = JSONDecoder()
        guard try decoder.decode(StudioTelemetry.self, from: Data(contentsOf: folder.appending(path: StudioFiles.telemetry))) == telemetry,
              try decoder.decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project))) == project
        else { throw CocoaError(.fileReadCorruptFile) }
        let source = history.fileURL(for: item)
        let copy = folder.appending(path: history.studioSourceURL(for: item).lastPathComponent)
        try manager.copyItem(at: source, to: copy)
        try Task.checkCancellation()
        guard let current = history.item(forFileAt: source), current.id == item.id,
              current.effectiveContentRevision == item.effectiveContentRevision,
              let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0,
              try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize == bytes else { throw CocoaError(.fileReadCorruptFile) }
        try manager.moveItem(at: folder, to: destination)
    }

    @usableFromInline
    static func copyCamera(_ source: URL, _ destination: URL) throws {
        try AtomicFileCopy.perform(from: source, to: destination, copy: FileManager.default.copyItem(at:to:))
    }

    public static func save(
        telemetry: StudioTelemetry,
        project: StudioProject,
        cameraURL: URL?,
        to folder: URL,
        preservingExisting: Bool = false,
        existingCameraReady: Bool? = nil,
        copyCamera: (URL, URL) throws -> Void = StudioProjectStorage.copyCamera,
        writeData: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) -> StudioProjectSaveResult {
        let cameraDestination = folder.appending(path: StudioFiles.camera)
        let cameraAlreadyPresent: Bool = {
            guard preservingExisting else { return false }
            if let existingCameraReady { return existingCameraReady }
            let size = (try? cameraDestination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return size > 0
        }()
        let expectsCamera = telemetry.camera != nil
        var result = StudioProjectSaveResult(
            savedTelemetry: false, savedProject: false, expectedCamera: expectsCamera, savedCamera: false
        )
        var errors: [String] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            result.errorDescription = error.localizedDescription
            return result
        }

        var writtenTelemetry = telemetry
        if expectsCamera {
            if cameraAlreadyPresent {
                result.savedCamera = true
            } else {
                do {
                    guard let cameraURL else { throw CocoaError(.fileNoSuchFile) }
                    try copyCamera(cameraURL, cameraDestination)
                    result.savedCamera = true
                    result.wroteCamera = true
                } catch {
                    errors.append(error.localizedDescription)
                    writtenTelemetry.camera = nil
                    writtenTelemetry.cameraFailed = true
                }
            }
        }

        func persist<Value: Codable>(
            _ value: Value, as name: String, repairCorrupt: Bool, reuse: (Value) -> Bool
        ) -> (saved: Bool, written: Bool) {
            let destination = folder.appending(path: name)
            do {
                if preservingExisting, try RecordingDrafts.FileSnapshot(at: destination) != nil {
                    let data = try Data(contentsOf: destination)
                    do {
                        let existing = try JSONDecoder().decode(Value.self, from: data)
                        if reuse(existing) { return (true, false) }
                    } catch is DecodingError where repairCorrupt {
                        // Telemetry can be rebuilt from the checkpoint. A project may contain user edits.
                    }
                }
                try writeData(JSONEncoder().encode(value), destination)
                return (true, true)
            } catch {
                errors.append(error.localizedDescription)
                return (false, false)
            }
        }

        let needsCamera = expectsCamera && result.savedCamera
        (result.savedTelemetry, result.wroteTelemetry) = persist(writtenTelemetry, as: StudioFiles.telemetry, repairCorrupt: true) {
            !needsCamera || $0.camera != nil
        }
        result.savedProject = persist(project, as: StudioFiles.project, repairCorrupt: false) { _ in true }.saved

        if !errors.isEmpty {
            result.errorDescription = errors.joined(separator: "; ")
        }
        return result
    }

    private struct RecoveryFiles: Equatable {
        let movie: RecordingDrafts.FileSnapshot
        let source: RecordingDrafts.FileSnapshot?
        let export: RecordingDrafts.FileSnapshot?
        let original: RecordingDrafts.FileSnapshot?
        let camera: RecordingDrafts.FileSnapshot?

        init(_ item: HistoryItem, in history: HistoryStore) throws {
            guard item.kind == .recording, let movie = try RecordingDrafts.FileSnapshot(at: history.fileURL(for: item)) else {
                throw CocoaError(.fileReadUnknown)
            }
            self.movie = movie
            source = try RecordingDrafts.FileSnapshot(at: history.studioSourceURL(for: item))
            export = try RecordingDrafts.FileSnapshot(at: history.studioMovieMarkerURL(for: item))
            original = try RecordingDrafts.FileSnapshot(at: history.originalURL(for: item))
            guard original == nil || history.hasOriginal(item) else { throw CocoaError(.fileReadUnknown) }
            camera = try RecordingDrafts.FileSnapshot(at: history.studioURL(for: item).appending(path: StudioFiles.camera))
        }

        func wasReplaced(byteCount: Int64?, modifiedAt: TimeInterval?) -> Bool {
            if original != nil || (export != nil && source == nil) { return true }
            let kept = (source ?? movie).fingerprint
            if let byteCount, kept.byteCount != byteCount { return true }
            if let modifiedAt, abs(kept.modifiedAt - modifiedAt) > 0.001 { return true }
            return false
        }

        /// An incomplete folder left by a trim may have just the initial project and camera. Never
        /// remove an unreadable or edited project, sound tracks, or other assets with it.
        func removeAbandonedFolder(_ folder: URL, draftInfo: RecordingDrafts.Info?) throws {
            guard source == nil, export == nil else { return }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return
            }
            guard names.allSatisfy({ $0 == StudioFiles.camera || $0 == StudioFiles.project }) else { return }
            if names.contains(StudioFiles.project) {
                let project = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
                guard project.canDeliverMovie(exportedProject: nil), project == (try draftInfo?.intendedProject() ?? StudioProject()) else { return }
            }
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Retries only missing Studio assets. A read failure is inconclusive and keeps the link for a retry.
    public static func recoverMissingAssets(
        forHistoryID historyID: UUID,
        telemetryURL: URL,
        cameraURL: URL,
        in history: HistoryStore,
        expectedMovieByteCount: Int64? = nil,
        expectedMovieModifiedAt: TimeInterval? = nil,
        draftInfo: RecordingDrafts.Info? = nil,
        hasReadableVideo: (URL) async -> Bool,
        copyCamera: (URL, URL) throws -> Void = StudioProjectStorage.copyCamera,
        writeData: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) async -> StudioRecoveryOutcome {
        var failure = StudioProjectSaveResult(savedTelemetry: false, savedProject: false, expectedCamera: false, savedCamera: false)
        do {
            if let linked = draftInfo?.keptHistoryID, linked != historyID { throw CocoaError(.fileReadCorruptFile) }
            let initial = try history.withRecoveryItem(id: historyID) { item -> (HistoryItem, RecoveryFiles)? in
                guard let item else { return nil }
                let files = try RecoveryFiles(item, in: history)
                if files.wasReplaced(
                    byteCount: expectedMovieByteCount ?? draftInfo?.keptMovie?.byteCount,
                    modifiedAt: expectedMovieModifiedAt ?? draftInfo?.keptMovie?.modifiedAt
                ) {
                    try files.removeAbandonedFolder(history.studioURL(for: item), draftInfo: draftInfo)
                    throw MovieReplaced()
                }
                return (item, files)
            }
            guard let (entry, files) = initial else { return .discarded }
            let folder = history.studioURL(for: entry)
            let draftCamera = try RecordingDrafts.FileSnapshot(at: cameraURL)
            failure.expectedCamera = draftCamera != nil || files.camera != nil
            let savedDraft = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: telemetryURL))
            let hasExistingCamera = await hasReadableVideo(folder.appending(path: StudioFiles.camera))
            failure.savedCamera = hasExistingCamera
            let hasDraftCamera = draftCamera != nil && !hasExistingCamera ? await hasReadableVideo(cameraURL) : false
            let hasCamera = hasExistingCamera || hasDraftCamera
            if !hasCamera, failure.expectedCamera || savedDraft.telemetry.camera != nil {
                failure.expectedCamera = true
                throw CocoaError(.fileReadUnknown)
            }

            let duration: Double
            if let recorded = draftInfo?.originalDuration {
                duration = recorded
            } else if files.source != nil {
                // After a Studio export, entry.duration belongs to the edited timeline.
                duration = try await AVURLAsset(url: history.studioSourceURL(for: entry)).load(.duration).seconds
            } else if let recorded = entry.duration {
                duration = recorded
            } else {
                duration = try await AVURLAsset(url: history.fileURL(for: entry)).load(.duration).seconds
            }
            guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let telemetry = savedDraft.resolvedTelemetry(movieDuration: duration, hasCameraFile: hasCamera)

            // A trim, deletion, or filename reuse can race any of the media probes above. Validate
            // ownership and publish together under History's mutation lock without suspending.
            return try history.withRecoveryItem(id: historyID) { current in
                try Task.checkCancellation()
                guard let current else { return .discarded }
                guard current.fileName == entry.fileName, current.effectiveContentRevision == entry.effectiveContentRevision,
                      try RecoveryFiles(current, in: history) == files,
                      try RecordingDrafts.FileSnapshot(at: cameraURL) == draftCamera
                else { throw CocoaError(.fileReadUnknown) }
                let project = try prepareRecoveryProject(
                    for: entry, in: history, files: files, draft: savedDraft, info: draftInfo, telemetry: telemetry, duration: duration,
                    writeData: writeData
                )
                let result = save(
                    telemetry: telemetry, project: project, cameraURL: hasDraftCamera ? cameraURL : nil,
                    to: folder, preservingExisting: true, existingCameraReady: hasExistingCamera,
                    copyCamera: copyCamera, writeData: writeData
                )
                if result.addedMedia { history.invalidateStudioMovieExport(of: entry) }
                return result.isComplete ? .completed(result) : .incomplete(result)
            }
        } catch is MovieReplaced {
            return .movieReplaced
        } catch {
            failure.errorDescription = error.localizedDescription
            return .incomplete(failure)
        }
    }

    private struct MovieReplaced: Error {}

    private static func prepareRecoveryProject(
        for entry: HistoryItem, in history: HistoryStore, files: RecoveryFiles, draft: StudioDraftTelemetry,
        info: RecordingDrafts.Info?, telemetry: StudioTelemetry, duration: Double, writeData: (Data, URL) throws -> Void
    ) throws -> StudioProject {
        let destination = history.studioURL(for: entry).appending(path: StudioFiles.project)
        if try RecordingDrafts.FileSnapshot(at: destination) != nil {
            // Check for unreadable edits before changing any media or invalidating an export.
            return try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: destination))
        }
        if files.export != nil {
            let data = try Data(contentsOf: history.studioMovieMarkerURL(for: entry))
            let project = try JSONDecoder().decode(StudioProject.self, from: data)
            // Adding media invalidates the marker. First preserve the only surviving copy of these edits.
            try writeData(data, destination)
            return project
        }
        if let intended = try info?.intendedProject() { return intended }
        if info?.output == .video {
            // Older plain video drafts lack zoom settings. Keep the original full-bleed framing.
            var project = StudioProject(
                background: .color(red: 0, green: 0, blue: 0), padding: 0, cornerRadius: 0, shadow: 0,
                showsKeys: false, automaticZooms: false, showsCursor: draft.showsCursor ?? true, zoomsOnSingleClick: false
            )
            project.cursor.showsClicks = draft.showsClicks
            return project
        }
        var project = StudioProject(zooms: AutoZoom.zooms(for: telemetry, duration: duration), showsCursor: draft.showsCursor ?? true)
        project.cursor.showsClicks = draft.showsClicks
        project.showsKeys = draft.showsKeystrokes
        project.keystrokeMode = telemetry.keystrokeMode ?? .all
        project.camera = telemetry.camera?.bubble ?? draft.telemetry.camera?.bubble ?? draft.cameraBubble ?? StudioProject.Camera()
        return project
    }
}
