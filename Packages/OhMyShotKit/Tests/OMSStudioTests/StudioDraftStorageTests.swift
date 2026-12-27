import CoreGraphics
import Foundation
@testable import OMSCore
import Testing
@_spi(StudioUI) @testable import OMSStudio
@testable import OMSRecording

struct StudioDraftStorageTests {
    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "StudioDraftStorageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func linkedDraft(
        in root: URL, output: RecordingOutput = .studio, project: StudioProject? = nil
    ) throws -> (HistoryStore, HistoryItem, RecordingDrafts, RecordingDrafts.Draft) {
        let history = HistoryStore(directory: root.appending(path: "History", directoryHint: .isDirectory))
        let entry = try history.add(
            data: Data("recording".utf8), name: "Movie", fileExtension: "mp4", kind: .recording,
            pixelWidth: 100, pixelHeight: 50, appName: nil, duration: 6
        )
        let drafts = RecordingDrafts(directory: root.appending(path: "Drafts", directoryHint: .isDirectory))
        let draft = try drafts.create(.init(startedAt: .now, appName: nil, output: output))
        let telemetry = StudioTelemetry(width: 100, height: 50, pixelsPerPoint: 1)
        try JSONEncoder().encode(StudioDraftTelemetry(telemetry: telemetry, isRetimed: true)).write(to: draft.telemetryURL)
        try drafts.markKeptInHistory(
            draft, historyID: entry.id, keptMovie: .measure(at: history.fileURL(for: entry)),
            project: project, originalDuration: entry.duration
        )
        return (history, entry, drafts, try #require(drafts.leftovers().first))
    }

    @Test func unreadableRedactedProjectStaysIntactAndBlockedUntilAnIntactRetry() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (history, entry, drafts, draft) = try linkedDraft(in: root, project: StudioProject())
        let folder = history.studioURL(for: entry)
        let projectURL = folder.appending(path: StudioFiles.project)
        let redacted = StudioProject(redactions: [.init(start: 1, end: 3, rect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))])
        let intact = try JSONEncoder().encode(redacted)
        var fields = try #require(JSONSerialization.jsonObject(with: intact) as? [String: Any])
        fields["padding"] = "damaged"
        let damaged = try JSONSerialization.data(withJSONObject: fields)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try damaged.write(to: projectURL)
        #expect(!StudioProject.canDeliverMovie(in: folder))

        let saved = StudioProjectStorage.save(
            telemetry: StudioTelemetry(width: 100, height: 50, pixelsPerPoint: 1), project: StudioProject(),
            cameraURL: nil, to: folder, preservingExisting: true
        )
        #expect(saved.savedTelemetry && !saved.savedProject && !saved.isComplete)
        func recover() async -> StudioRecoveryOutcome {
            await StudioProjectStorage.recoverMissingAssets(
                forHistoryID: entry.id, telemetryURL: draft.telemetryURL, cameraURL: draft.cameraURL, in: history,
                draftInfo: draft.info, hasReadableVideo: { _ in false }
            )
        }
        guard case .incomplete = await recover() else { Issue.record("Unreadable project was treated as recoverable"); return }
        #expect(try Data(contentsOf: projectURL) == damaged)
        #expect(!StudioProject.canDeliverMovie(in: folder))
        #expect(drafts.leftovers().first?.info?.keptHistoryID == entry.id)

        try intact.write(to: projectURL)
        guard case .completed = await recover() else { Issue.record("Restored edits could not be reopened"); return }
        #expect(try Data(contentsOf: projectURL) == intact)
        #expect(!StudioProject.canDeliverMovie(in: folder))
    }

    @Test func uncertainHistoryReadsKeepTheLinkedDraftForRetry() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (history, entry, drafts, draft) = try linkedDraft(in: root)
        let movie = history.fileURL(for: entry)
        let record = movie.appendingPathExtension("json")
        let bytes = try Data(contentsOf: record)
        let folder = history.studioURL(for: entry)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let userFile = folder.appending(path: StudioFiles.systemAudio)
        try Data([1]).write(to: userFile)
        func recover(in store: HistoryStore) async -> StudioRecoveryOutcome {
            await StudioProjectStorage.recoverMissingAssets(
                forHistoryID: entry.id, telemetryURL: draft.telemetryURL, cameraURL: draft.cameraURL, in: store,
                draftInfo: draft.info, hasReadableVideo: { _ in false }
            )
        }
        let failing = HistoryStore(directory: history.directory, listingDirectory: { _ in throw CocoaError(.fileReadNoPermission) }) {
            try $0.write(to: $1)
        }
        guard case .incomplete = await recover(in: failing) else { Issue.record("Listing failure discarded a draft"); return }
        try Data("{".utf8).write(to: record)
        guard case .incomplete = await recover(in: history) else { Issue.record("Damaged record discarded a draft"); return }
        try bytes.write(to: record)
        let source = history.studioSourceURL(for: entry)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        guard case .incomplete = await recover(in: history) else { Issue.record("Invalid source metadata discarded a draft"); return }
        #expect(try Data(contentsOf: userFile) == Data([1]))
        #expect(drafts.leftovers().first?.info?.keptHistoryID == entry.id)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: StudioFiles.project).path(percentEncoded: false)))
        try FileManager.default.removeItem(at: source)
        guard case .completed = await recover(in: history) else { Issue.record("Restored History could not be recovered"); return }
    }

    @Test func recoveryPreservesTheOnlyExportedEditsWhenProjectRepairFails() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (history, entry, _, draft) = try linkedDraft(in: root, project: StudioProject())
        let redacted = StudioProject(redactions: [.init(start: 1, end: 2, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))])
        let edits = try JSONEncoder().encode(redacted)
        let export = root.appending(path: "edited.mp4")
        try Data([1]).write(to: export)
        let edited = try history.replaceStudioMovie(of: entry, withFileAt: export, pixelWidth: 100, pixelHeight: 50, duration: 2, project: edits)
        let folder = history.studioURL(for: edited)
        func recover(failing: Bool) async -> StudioRecoveryOutcome {
            await StudioProjectStorage.recoverMissingAssets(
                forHistoryID: entry.id, telemetryURL: draft.telemetryURL, cameraURL: draft.cameraURL, in: history,
                draftInfo: draft.info, hasReadableVideo: { _ in false }, writeData: { data, url in
                    if failing, url.lastPathComponent == StudioFiles.project { throw CocoaError(.fileWriteOutOfSpace) }
                    try data.write(to: url, options: .atomic)
                }
            )
        }
        guard case .incomplete = await recover(failing: true) else { Issue.record("Ignored project repair failure"); return }
        #expect(history.studioMovieProject(of: edited) == edits)
        #expect(!StudioProject.canDeliverMovie(in: folder))
        guard case .completed = await recover(failing: false) else { Issue.record("Export settings could not be recovered"); return }
        #expect(try Data(contentsOf: folder.appending(path: StudioFiles.project)) == edits)
        #expect(history.studioMovieProject(of: edited) == nil)
        #expect(!StudioProject.canDeliverMovie(in: folder))
    }

    enum Change: CaseIterable { case delete, reuseName, trim, replaceBytes }

    @Test(arguments: Change.allCases) func historyChangesDuringProbePreventStalePublication(change: Change) async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (history, entry, _, draft) = try linkedDraft(in: root)
        let movie = history.fileURL(for: entry)
        let replacement = Data("new recording".utf8)
        var writes = 0
        let result = await StudioProjectStorage.recoverMissingAssets(
            forHistoryID: entry.id, telemetryURL: draft.telemetryURL, cameraURL: draft.cameraURL, in: history,
            draftInfo: draft.info, hasReadableVideo: { _ in
                do {
                    switch change {
                    case .delete, .reuseName:
                        history.delete(entry)
                        if change == .reuseName {
                            let other = try history.add(
                                data: replacement, name: "Movie", fileExtension: "mp4", kind: .recording,
                                pixelWidth: 100, pixelHeight: 50, appName: nil, duration: 6
                            )
                            #expect(other.fileName == entry.fileName && other.id != entry.id)
                        }
                    case .trim:
                        let edit = root.appending(path: "trimmed.mp4")
                        try replacement.write(to: edit)
                        try history.replaceRecording(of: entry, withFileAt: edit, pixelWidth: 100, pixelHeight: 50, duration: 2)
                    case .replaceBytes:
                        try replacement.write(to: movie, options: .atomic)
                    }
                } catch { Issue.record(error) }
                return false
            }, writeData: { _, _ in writes += 1 }
        )
        if case .completed = result { Issue.record("Published assets to a changed movie") }
        #expect(writes == 0)
        #expect(!history.hasStudioProject(entry))
        if change != .delete { #expect(try Data(contentsOf: movie) == replacement) }
    }

    @Test func followMouseVideoRecoversTheOriginalFullBleedProjectAfterAWriteFailure() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        var video = StudioProject(
            background: .color(red: 0, green: 0, blue: 0), padding: 0, cornerRadius: 0, shadow: 0,
            showsKeys: false, automaticZooms: false, showsCursor: false,
            clickZoomScale: 3, zoomsOnSingleClick: false, followMouse: true, followZoomScale: 2.4, sharpTextZoom: false
        )
        video.cursor.showsClicks = false
        let (history, entry, _, draft) = try linkedDraft(in: root, output: .video, project: video)
        let folder = history.studioURL(for: entry)
        let partial = StudioProjectStorage.save(
            telemetry: StudioTelemetry(width: 100, height: 50, pixelsPerPoint: 1), project: video,
            cameraURL: nil, to: folder, writeData: { data, url in
                if url.lastPathComponent == StudioFiles.project { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: url)
            }
        )
        #expect(partial.savedTelemetry && !partial.savedProject)
        let result = await StudioProjectStorage.recoverMissingAssets(
            forHistoryID: entry.id, telemetryURL: draft.telemetryURL, cameraURL: draft.cameraURL, in: history,
            draftInfo: draft.info, hasReadableVideo: { _ in false }
        )
        guard case .completed(let saved) = result else { Issue.record("Video settings were not restored"); return }
        #expect(!saved.addedMedia)
        #expect(try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project))) == video)
    }

    @Test func cameraCopyFailureKeepsExistingMovieUntilSuccessfulReplacement() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let camera = root.appending(path: StudioFiles.camera)
        let source = root.appending(path: "draft.camera.mov")
        try Data([1]).write(to: camera)
        let telemetry = StudioTelemetry(width: 100, height: 50, pixelsPerPoint: 1, camera: .init(start: 0, fills: [], bubble: .init()))
        func save() -> StudioProjectSaveResult {
            StudioProjectStorage.save(
                telemetry: telemetry, project: StudioProject(), cameraURL: source, to: root,
                preservingExisting: true, existingCameraReady: false
            )
        }
        let failed = save()
        #expect(!failed.isComplete && !failed.wroteCamera)
        #expect(try Data(contentsOf: camera) == Data([1]))
        try Data([2]).write(to: source)
        let retried = save()
        #expect(retried.isComplete && retried.wroteCamera)
        #expect(try Data(contentsOf: camera) == Data([2]))
        #expect(try Data(contentsOf: source) == Data([2]))
    }

    @Test func timelineHandoffCanRetryAfterPartialOrUnreadableWritesWithoutLosingTheSource() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let history = HistoryStore(directory: root)
        let bytes = Data("original screen recording".utf8)
        let entry = try history.add(
            data: bytes, name: "Recording", fileExtension: "mp4", kind: .recording, pixelWidth: 100, pixelHeight: 50,
            appName: nil, duration: 10
        )
        let telemetry = StudioTelemetry(width: 100, height: 50, pixelsPerPoint: 1)
        var project = StudioProject(cuts: [0...2, 6...10])
        project.audio.master.volume = 0.3
        project.audio.master.isMuted = true
        for missing in [StudioFiles.telemetry, StudioFiles.project, "corrupt"] {
            await #expect(throws: (any Error).self) {
                try await StudioProjectStorage.createTimeline(for: entry, in: history, telemetry: telemetry, project: project) { data, url in
                    if url.lastPathComponent == missing { throw CocoaError(.fileWriteOutOfSpace) }
                    try (missing == "corrupt" ? Data() : data).write(to: url)
                }
            }
            #expect(!history.hasStudioProject(entry))
            #expect(try Data(contentsOf: history.fileURL(for: entry)) == bytes)
        }
        try await StudioProjectStorage.createTimeline(for: entry, in: history, telemetry: telemetry, project: project)
        let folder = history.studioURL(for: entry)
        #expect(try Data(contentsOf: history.studioSourceURL(for: entry)) == bytes)
        let reopened = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
        #expect(reopened.cuts == project.cuts && reopened.audio == project.audio)
        await #expect(throws: CocoaError.self) {
            try await StudioProjectStorage.createTimeline(for: entry, in: history, telemetry: telemetry, project: .init())
        }
        #expect(try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project))) == project)
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func timelineHandoffBuildsTheTrimmedPreviewWithSoundWhileHistoryIsOff() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let history = HistoryStore(directory: root)
        let movie = try await StudioSoundTests.movie(seconds: 2, sounds: [(2, 0.1)])
        defer { try? FileManager.default.removeItem(at: movie) }
        let entry = try history.add(
            movingFileAt: movie, name: "Movie", kind: .recording, pixelWidth: 320, pixelHeight: 200,
            appName: nil, duration: 2, pixelsPerPoint: 2
        )
        let original = try Data(contentsOf: history.fileURL(for: entry))
        let telemetry = StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 2)
        var project = StudioProject(cuts: [0...0.5, 1.5...2])
        project.audio.master.volume = 0.3
        try await StudioProjectStorage.createTimeline(for: entry, in: history, telemetry: telemetry, project: project)
        #expect(history.removeExpired(retention: .never, keeping: [entry.id]) == 0)
        let document = StudioDocument(
            source: history.studioSourceURL(for: entry), telemetry: telemetry, project: project, duration: 2,
            recordingSize: CGSize(width: 320, height: 200), folder: history.studioURL(for: entry),
            hasBeenExported: false, background: { _, _ in nil }
        )
        await document.makeComposition()
        let composition = try #require(document.composition)
        #expect(!document.compositionFailed && abs(composition.duration - 1) < 0.02)
        #expect(!composition.sounds.isEmpty && document.project.audio.master.volume == 0.3)
        #expect(try Data(contentsOf: history.studioSourceURL(for: entry)) == original)
        #expect(try Data(contentsOf: history.fileURL(for: entry)) == original)
        #expect(history.removeExpired(retention: .never) == 1)
        #expect(history.item(id: entry.id) == nil && !history.hasStudioProject(entry))
    }

    @Test func incrementalTelemetryCheckpointRetimesWithMovieStartPausesAndCamera() async throws {
        let root = temporaryFolder()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let checkpointURL = root.appending(path: "draft.telemetry.json")

        let origin = 1_000.0
        let raw = StudioTelemetry(
            width: 1600, height: 1000, pixelsPerPoint: 2,
            samples: [
                .init(time: origin - 0.1, x: 100, y: 100, cursor: 0),
                .init(time: origin + 1.0, x: 400, y: 300, cursor: 0),
                .init(time: origin + 3.0, x: 900, y: 500, cursor: 0), // inside completed pause [1002, 1004]
                .init(time: origin + 5.0, x: 420, y: 310, cursor: 0), // movie time 3.0
                .init(time: origin + 8.5, x: 1200, y: 700, cursor: 0), // inside open pause [1008, ...]
            ],
            clicks: [
                .init(time: origin + 1.0, x: 400, y: 300, button: .primary),
                .init(time: origin + 1.4, x: 410, y: 305, button: .primary),
                .init(time: origin + 5.0, x: 420, y: 310, button: .primary),
                .init(time: origin + 8.6, x: 1200, y: 700, button: .primary),
            ]
        )
        let draft = StudioDraftTelemetry(
            telemetry: raw, isRetimed: false, movieStart: origin,
            pauses: [.init(start: origin + 2.0, end: origin + 4.0), .init(start: origin + 8.0, end: nil)],
            cameraStart: origin - 0.1,
            cameraFills: [.init(time: origin + 1.0, fills: true), .init(time: origin + 5.0, fills: false)],
            cameraBubble: StudioProject.Camera(shape: .roundedSquare, size: 220, corner: .bottomLeft, mirrored: true),
            cameraWanted: true, showsClicks: true, showsKeystrokes: false
        )

        let checkpointer = StudioDraftCheckpointer()
        await checkpointer.checkpoint(draft, to: checkpointURL)
        let firstModified = try checkpointURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        // Identical snapshot skips redundant disk write.
        await checkpointer.checkpoint(draft, to: checkpointURL)
        let secondModified = try checkpointURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(firstModified == secondModified)

        let reloaded = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: checkpointURL))
        let resolved = reloaded.resolvedTelemetry(movieDuration: 6.0, hasCameraFile: true)
        // Pause [1002, 1004] cut out and open pause [1008, ...] dropped.
        try #require(resolved.clicks.count == 3)
        #expect(abs(resolved.clicks[0].time - 1.0) < 1e-9)
        #expect(abs(resolved.clicks[1].time - 1.4) < 1e-9)
        #expect(abs(resolved.clicks[2].time - 3.0) < 1e-9)
        #expect(resolved.samples.allSatisfy { $0.time < 6.0 })
        // Recovered telemetry generates Studio auto-zooms.
        #expect(!AutoZoom.zooms(for: resolved, duration: 6.0).isEmpty)
        // Camera offset and fill ranges are aligned to the movie timeline.
        #expect(abs((resolved.camera?.start ?? 0) - (-0.1)) < 1e-9)
        #expect(resolved.camera?.fills == [1.0...3.0])
        #expect(resolved.camera?.bubble.corner == .bottomLeft)
    }

    @Test func finalCheckpointOrdersRawSamplesAndStopsPeriodicWritesEvenOnFailure() async throws {
        let root = temporaryFolder()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "checkpoint.json")
        let raw = StudioDraftTelemetry(
            telemetry: StudioTelemetry(width: 100, height: 50, pixelsPerPoint: 1, samples: [
                .init(time: 3, x: 10, y: 5, cursor: 0), .init(time: 2, x: 20, y: 5, cursor: 0),
            ]), isRetimed: false
        )
        let checkpoint = StudioDraftCheckpointer()
        try await checkpoint.saveFinal(raw, to: url)
        var stale = raw
        stale.telemetry.samples.removeAll()
        await checkpoint.checkpoint(stale, to: url)
        let saved = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url))
        #expect(saved.telemetry.samples.map(\.time) == [2, 3])

        let failed = StudioDraftCheckpointer()
        await #expect(throws: (any Error).self) { try await failed.saveFinal(raw, to: root.appending(path: "missing/checkpoint.json")) }
        await failed.checkpoint(stale, to: url)
        #expect(try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url)) == saved)
    }

    @Test func cameraFillsIgnoreDuplicateStartsAndCloseAtTheSuppliedClock() {
        let changes: [StudioDraftTelemetry.CameraFillChange] = [
            .init(time: 1, fills: true), .init(time: 1, fills: false), .init(time: 2, fills: true),
            .init(time: 3, fills: true), .init(time: 4, fills: false), .init(time: 6, fills: true),
        ]
        #expect(StudioDraftTelemetry.cameraFillIntervals(changes, endingAt: 8) == [2...4, 6...8])
    }

    @Test func aCheckpointThatOnlyAddsReadingsWaitsWhileAPauseIsWrittenAtOnce() async throws {
        let root = temporaryFolder()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "draft.telemetry.json")
        var draft = StudioDraftTelemetry(
            telemetry: StudioTelemetry(width: 1600, height: 1000, pixelsPerPoint: 2, samples: [.init(time: 1, x: 10, y: 10, cursor: 0)], clicks: []),
            isRetimed: false, movieStart: 1
        )
        let checkpointer = StudioDraftCheckpointer(minimumInterval: .seconds(3600))
        await checkpointer.checkpoint(draft, to: url)
        draft.telemetry.samples.append(.init(time: 2, x: 20, y: 20, cursor: 0))
        await checkpointer.checkpoint(draft, to: url)
        var written = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url))
        #expect(written.telemetry.samples.count == 1)

        draft.pauses.append(.init(start: 3))
        await checkpointer.checkpoint(draft, to: url)
        written = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url))
        #expect(written.telemetry.samples.count == 2)
        #expect(written.pauses.count == 1)
    }

    @Test func dragReleaseWithoutNewSamplesOrClicksIsCheckpointedAfterInterval() async throws {
        let root = temporaryFolder()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "draft.telemetry.json")

        nonisolated final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var current = ContinuousClock.now
            func now() -> ContinuousClock.Instant { lock.withLock { current } }
            func advance(by duration: Duration) { lock.withLock { current += duration } }
        }
        let clock = Clock()
        let checkpointer = StudioDraftCheckpointer(minimumInterval: .seconds(10), now: { clock.now() })

        var draft = StudioDraftTelemetry(
            telemetry: StudioTelemetry(
                width: 1600, height: 1000, pixelsPerPoint: 2,
                samples: [.init(time: 10, x: 200, y: 200, cursor: 0), .init(time: 11, x: 500, y: 300, cursor: 0)],
                clicks: [.init(time: 10, x: 200, y: 200, button: .primary)]
            ),
            isRetimed: false, movieStart: 10
        )
        await checkpointer.checkpoint(draft, to: url)
        var written = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url))
        try #require(written.telemetry.clicks.count == 1)
        #expect(written.telemetry.clicks[0].releaseTime == nil)

        // Mutate the drag release in place: neither click count nor sample count changes.
        draft.telemetry.clicks[0].releaseTime = 11.2
        draft.telemetry.clicks[0].releaseX = 500
        draft.telemetry.clicks[0].releaseY = 300

        // Within the 10 s readings-only throttle, the checkpoint waits.
        clock.advance(by: .seconds(1))
        await checkpointer.checkpoint(draft, to: url)
        written = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url))
        try #require(written.telemetry.clicks.count == 1)
        #expect(written.telemetry.clicks[0].releaseTime == nil)

        // Once the throttle passes, the release is written to disk.
        clock.advance(by: .seconds(60))
        await checkpointer.checkpoint(draft, to: url)
        written = try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: url))
        try #require(written.telemetry.clicks.count == 1)
        #expect(written.telemetry.clicks[0].releaseTime == 11.2)
        #expect(written.telemetry.clicks[0].releaseX == 500)
        #expect(written.telemetry.clicks[0].releaseY == 300)
        #expect(written.telemetry.clicks[0].isDrag)
    }

    @Test func studioProjectStorageCopiesCameraAndReportsPartialFailuresWithoutLosingDraft() throws {
        let root = temporaryFolder()
        let draftDir = root.appending(path: "Draft", directoryHint: .isDirectory)
        let projectDir = root.appending(path: "Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: draftDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let draftCamera = draftDir.appending(path: "clip.camera.mov")
        try Data("camera-bytes".utf8).write(to: draftCamera)
        let telemetry = StudioTelemetry(
            width: 1600, height: 1000, pixelsPerPoint: 2,
            samples: [.init(time: 0, x: 400, y: 300, cursor: 0)],
            camera: .init(start: 0, fills: [], bubble: StudioProject.Camera())
        )
        let project = StudioProject(zooms: [.init(start: 1, end: 3, scale: 2, isAutomatic: true)])

        // Full success: all sidecars written and draft camera stays on disk until caller removes the draft.
        let ok = StudioProjectStorage.save(telemetry: telemetry, project: project, cameraURL: draftCamera, to: projectDir)
        #expect(ok.isComplete)
        #expect(ok.savedCamera && ok.savedTelemetry && ok.savedProject)
        #expect(FileManager.default.fileExists(atPath: draftCamera.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.camera).path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.telemetry).path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.project).path(percentEncoded: false)))

        // Camera copy failure: reports partial save, keeps draft camera intact, marks written telemetry cameraFailed.
        let cameraFailDir = root.appending(path: "CameraFail", directoryHint: .isDirectory)
        let cameraFail = StudioProjectStorage.save(
            telemetry: telemetry, project: project, cameraURL: draftCamera, to: cameraFailDir,
            copyCamera: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        #expect(!cameraFail.isComplete)
        #expect(cameraFail.expectedCamera && !cameraFail.savedCamera)
        #expect(cameraFail.savedTelemetry && cameraFail.savedProject)
        #expect(cameraFail.errorDescription != nil)
        #expect(FileManager.default.fileExists(atPath: draftCamera.path(percentEncoded: false)))
        let fallbackTelemetry = try JSONDecoder().decode(
            StudioTelemetry.self, from: Data(contentsOf: cameraFailDir.appending(path: StudioFiles.telemetry))
        )
        #expect(fallbackTelemetry.camera == nil)
        #expect(fallbackTelemetry.cameraFailed == true)

        for (failedFile, savesTelemetry, savesProject) in [
            (StudioFiles.telemetry, false, true), (StudioFiles.project, true, false),
        ] {
            let destination = root.appending(path: "Fail-\(failedFile)", directoryHint: .isDirectory)
            let partial = StudioProjectStorage.save(
                telemetry: telemetry, project: project, cameraURL: draftCamera, to: destination,
                writeData: { data, url in
                    if url.lastPathComponent == failedFile { throw CocoaError(.fileWriteOutOfSpace) }
                    try data.write(to: url, options: .atomic)
                }
            )
            #expect(!partial.isComplete && partial.savedCamera)
            #expect(partial.savedTelemetry == savesTelemetry && partial.savedProject == savesProject)
            #expect(try Data(contentsOf: draftCamera) == Data("camera-bytes".utf8))
        }
    }

    private struct InterruptedSave {
        let history: HistoryStore
        let entry: HistoryItem
        let camera: URL
        let telemetryURL: URL

        init(in root: URL, name: String = "recording.mp4", bytes: String = "mp4-bytes") throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let movie = root.appending(path: name)
            try Data(bytes.utf8).write(to: movie)
            try self.init(in: root, movie: movie)
        }

        init(in root: URL, movie: URL) throws {
            let draft = root.appending(path: "Draft", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
            history = HistoryStore(directory: root.appending(path: "History", directoryHint: .isDirectory))
            entry = try history.add(
                movingFileAt: movie, name: "Studio Clip", kind: .recording,
                pixelWidth: 1600, pixelHeight: 1000, appName: "Xcode", duration: 6.0, pixelsPerPoint: 2
            )
            camera = draft.appending(path: "clip.camera.mov")
            telemetryURL = draft.appending(path: "clip.telemetry.json")
            try Data("camera-bytes".utf8).write(to: camera)
        }

        func fingerprint() throws -> RecordingDrafts.Info.KeptMovie {
            let values = try history.fileURL(for: entry).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return RecordingDrafts.Info.KeptMovie(
                byteCount: Int64(try #require(values.fileSize)),
                modifiedAt: try #require(values.contentModificationDate).timeIntervalSince1970
            )
        }

        func writeCameraDraft(clicks: [StudioTelemetry.Click]) throws -> StudioTelemetry {
            let telemetry = StudioTelemetry(
                width: 1600, height: 1000, pixelsPerPoint: 2,
                samples: [.init(time: 0, x: 400, y: 300, cursor: 0)], clicks: clicks,
                camera: .init(start: 0, fills: [], bubble: StudioProject.Camera(corner: .bottomLeft))
            )
            let draft = StudioDraftTelemetry(
                telemetry: telemetry, isRetimed: true, movieStart: 100,
                cameraStart: 100, cameraBubble: StudioProject.Camera(corner: .bottomLeft),
                cameraWanted: true, showsClicks: true, showsKeystrokes: false
            )
            try JSONEncoder().encode(draft).write(to: telemetryURL, options: .atomic)
            return telemetry
        }

        func recover(matching movie: RecordingDrafts.Info.KeptMovie? = nil) async -> StudioRecoveryOutcome {
            await StudioProjectStorage.recoverMissingAssets(
                forHistoryID: entry.id, telemetryURL: telemetryURL, cameraURL: camera, in: history,
                expectedMovieByteCount: movie?.byteCount, expectedMovieModifiedAt: movie?.modifiedAt,
                hasReadableVideo: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
            )
        }
    }

    @Test func partialStudioSaveRecoversMissingAssetsIntoExistingHistoryEntryWithoutDuplicating() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try InterruptedSave(in: root)
        let history = draft.history, entry = draft.entry

        let telemetry = try draft.writeCameraDraft(clicks: [
            .init(time: 1.0, x: 400, y: 300, button: .primary), .init(time: 1.5, x: 410, y: 305, button: .primary),
        ])

        // Simulate initial partial save: camera copy failed (disk full), telemetry saved with cameraFailed,
        // project saved, and the user subsequently edited the saved project's zooms.
        let projectDir = history.studioURL(for: entry)
        let initialProject = StudioProject(zooms: [.init(start: 1, end: 3, scale: 2, isAutomatic: true)])
        let partial = StudioProjectStorage.save(
            telemetry: telemetry, project: initialProject, cameraURL: draft.camera, to: projectDir,
            copyCamera: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        #expect(!partial.isComplete)
        #expect(!partial.savedCamera && partial.savedTelemetry && partial.savedProject)

        var userEditedProject = initialProject
        userEditedProject.zooms = [.init(start: 2, end: 5, scale: 1.75, isAutomatic: false)]
        try JSONEncoder().encode(userEditedProject).write(to: projectDir.appending(path: StudioFiles.project), options: .atomic)

        // Recovery retries into the existing History entry: copies camera, updates telemetry with camera
        // restored, preserves user-edited project.json, and adds no duplicate History item.
        var copyCount = 0
        var writtenFiles: [String] = []
        func recoverCountingWrites() async -> StudioRecoveryOutcome {
            await StudioProjectStorage.recoverMissingAssets(
                forHistoryID: entry.id,
                telemetryURL: draft.telemetryURL,
                cameraURL: draft.camera,
                in: history,
                hasReadableVideo: { url in FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) },
                copyCamera: { source, destination in
                    copyCount += 1
                    try FileManager.default.copyItem(at: source, to: destination)
                },
                writeData: { data, destination in
                    writtenFiles.append(destination.lastPathComponent)
                    try data.write(to: destination, options: .atomic)
                }
            )
        }
        let outcome = await recoverCountingWrites()

        #expect(history.items().count == 1)
        #expect(history.items().first?.id == entry.id)
        guard case .completed(let result) = outcome else {
            Issue.record("Expected completed recovery, got \(outcome)")
            return
        }
        #expect(result.isComplete)
        #expect(copyCount == 1)
        #expect(writtenFiles == [StudioFiles.telemetry])
        #expect(FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.camera).path(percentEncoded: false)))

        let recoveredTelemetry = try JSONDecoder().decode(
            StudioTelemetry.self, from: Data(contentsOf: projectDir.appending(path: StudioFiles.telemetry))
        )
        #expect(recoveredTelemetry.camera != nil)
        #expect(recoveredTelemetry.cameraFailed != true)

        let preservedProject = try JSONDecoder().decode(
            StudioProject.self, from: Data(contentsOf: projectDir.appending(path: StudioFiles.project))
        )
        #expect(preservedProject.zooms == userEditedProject.zooms)

        // Second scenario: only project.json failed originally; recovery writes only project.json and
        // does not re-copy camera.mov or overwrite telemetry.json.
        try FileManager.default.removeItem(at: projectDir.appending(path: StudioFiles.project))
        copyCount = 0
        writtenFiles = []
        let projectOnlyOutcome = await recoverCountingWrites()
        guard case .completed(let projectOnlyResult) = projectOnlyOutcome else {
            Issue.record("Expected completed project-only recovery, got \(projectOnlyOutcome)")
            return
        }
        #expect(projectOnlyResult.isComplete)
        #expect(copyCount == 0)
        #expect(writtenFiles == [StudioFiles.project])
        #expect(history.items().count == 1)

        // Third scenario: if the user deleted the history entry before next launch, recovery discards
        // the orphaned draft cleanly without creating any History entry.
        history.delete(entry)
        let deletedOutcome = await draft.recover()
        #expect(deletedOutcome == .discarded)
        #expect(history.items().isEmpty)
    }

    @Test func recoveryDropsDraftWhenHistoryMovieWasReplacedByEdit() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try InterruptedSave(in: root, name: "original.mp4", bytes: "original-untrimmed-movie-bytes")
        let history = draft.history, entry = draft.entry
        let kept = try draft.fingerprint()
        let telemetry = StudioTelemetry(
            width: 1600, height: 1000, pixelsPerPoint: 2,
            samples: [.init(time: 0, x: 400, y: 300, cursor: 0)],
            camera: .init(start: 0, fills: [], bubble: StudioProject.Camera())
        )
        let draftTelemetry = StudioDraftTelemetry(telemetry: telemetry, isRetimed: true, cameraWanted: true)
        try JSONEncoder().encode(draftTelemetry).write(to: draft.telemetryURL, options: .atomic)

        // Scenario A: telemetry originally failed while project.json saved (leaving an incomplete .studio folder),
        // openStudio fell back to the regular recording editor, and keepEdit trimmed the movie via replaceRecording.
        let projectDir = history.studioURL(for: entry)
        let partial = StudioProjectStorage.save(
            telemetry: telemetry, project: StudioProject(), cameraURL: draft.camera, to: projectDir,
            writeData: { data, url in
                if url.lastPathComponent == StudioFiles.telemetry { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: url, options: .atomic)
            }
        )
        #expect(!partial.savedTelemetry && partial.savedProject && partial.savedCamera)
        #expect(history.hasStudioProject(entry))

        let trimmedMovie = root.appending(path: "trimmed.mp4")
        try Data("trimmed-movie".utf8).write(to: trimmedMovie)
        _ = try history.replaceRecording(of: entry, withFileAt: trimmedMovie, pixelWidth: 1600, pixelHeight: 1000, duration: 3.0)
        #expect(history.hasOriginal(entry))

        let editedOutcome = await draft.recover(matching: kept)
        #expect(editedOutcome == .movieReplaced)
        #expect(!history.hasStudioProject(entry))
        #expect(!FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.telemetry).path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.camera).path(percentEncoded: false)))

        // Even without a stored fingerprint (older draft), history.hasOriginal alone blocks attaching telemetry.
        let editedWithoutFingerprint = await draft.recover()
        #expect(editedWithoutFingerprint == .movieReplaced)

        // Scenario B: the movie file was replaced without keeping `.original` (e.g., flattened or externally
        // replaced); comparing the recorded movie size / modification time still detects the replacement.
        try FileManager.default.removeItem(at: history.originalURL(for: entry))
        #expect(!history.hasOriginal(entry))
        let flattenedOutcome = await draft.recover(matching: kept)
        #expect(flattenedOutcome == .movieReplaced)
        #expect(!FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.telemetry).path(percentEncoded: false)))
    }

    @Test func recoveryInvalidatesPreviousStudioExportWhenAddingMedia() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let originalMovie = try await StudioSoundTests.movie(seconds: 6, sounds: [])
        defer { try? FileManager.default.removeItem(at: originalMovie) }
        let draft = try InterruptedSave(in: root, movie: originalMovie)
        let history = draft.history, entry = draft.entry
        let kept = try draft.fingerprint()

        let telemetry = try draft.writeCameraDraft(clicks: [
            .init(time: 1, x: 400, y: 300, button: .primary), .init(time: 5, x: 410, y: 305, button: .primary),
        ])

        // Initial save: camera copy failed, telemetry saved with cameraFailed, project saved.
        let projectDir = history.studioURL(for: entry)
        var project = StudioProject(zooms: [.init(start: 1, end: 3, scale: 2, isAutomatic: true)])
        project.camera = StudioProject.Camera(corner: .bottomLeft)
        let partial = StudioProjectStorage.save(
            telemetry: telemetry, project: project, cameraURL: draft.camera, to: projectDir,
            copyCamera: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        #expect(!partial.isComplete && !partial.savedCamera)

        // User opens Studio before relaunch and exports a shorter, camera-less movie.
        let cameraLessExport = root.appending(path: "exported-no-camera.mp4")
        try Data("camera-less-export".utf8).write(to: cameraLessExport)
        let exportedEntry = try history.replaceStudioMovie(
            of: entry, withFileAt: cameraLessExport, pixelWidth: 1600, pixelHeight: 1000, duration: 2.0,
            project: try JSONEncoder().encode(project)
        )
        #expect(history.hasStudioMovie(exportedEntry))
        #expect(history.studioMovieProject(of: exportedEntry) != nil)

        // Simulate an unavailable duration without changing the original's recorded size or timestamp.
        let source = history.studioSourceURL(for: entry)
        let original = try Data(contentsOf: source)
        func restoreMetadata() throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: kept.modifiedAt)], ofItemAtPath: source.path(percentEncoded: false)
            )
        }
        try Data(count: original.count).write(to: source, options: .atomic)
        try restoreMetadata()
        let deferred = await draft.recover(matching: kept)
        guard case .incomplete = deferred else { Issue.record("Used the export duration for the original movie"); return }
        #expect(history.studioMovieProject(of: exportedEntry) != nil)
        #expect(!FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.camera).path(percentEncoded: false)))
        try original.write(to: source, options: .atomic)
        try restoreMetadata()

        // Relaunch recovery adds camera.mov and updates telemetry.json. Because source.mp4 matches the kept
        // recording, recovery succeeds (does not treat the Studio export as an external edit) and invalidates
        // the previous camera-less export so Studio will re-export with the camera.
        let outcome = await draft.recover(matching: kept)
        guard case .completed(let result) = outcome else {
            Issue.record("Expected completed recovery after Studio export, got \(outcome)")
            return
        }
        #expect(result.isComplete)
        #expect(result.addedMedia)
        #expect(history.hasStudioMovie(exportedEntry))
        #expect(history.studioMovieProject(of: exportedEntry) == nil)
        #expect(try history.studioSource(for: exportedEntry) == history.studioSourceURL(for: exportedEntry))

        // Verify the exact openStudio check now marks the document as needing a fresh export.
        let recoveredTelemetry = try JSONDecoder().decode(
            StudioTelemetry.self, from: Data(contentsOf: projectDir.appending(path: StudioFiles.telemetry))
        )
        #expect(recoveredTelemetry.clicks.map(\.time) == [1, 5])
        let made = history.studioMovieProject(of: exportedEntry).flatMap { try? JSONDecoder().decode(StudioProject.self, from: $0) }
        let hasBeenExported = made?.opened(for: recoveredTelemetry, duration: 6.0) == project.opened(for: recoveredTelemetry, duration: 6.0)
        #expect(!hasBeenExported)
        let document = StudioDocument(
            source: try history.studioSource(for: exportedEntry), telemetry: recoveredTelemetry, project: project,
            duration: 6.0, recordingSize: CGSize(width: 1600, height: 1000), folder: projectDir,
            hasBeenExported: hasBeenExported, background: { _, _ in nil }
        )
        defer { document.releasePreview() }
        #expect(document.hasUnexportedChanges)

        // If Studio later re-exports WITH camera and a subsequent recovery only restores missing project.json
        // (no media added), the fresh export marker stays valid.
        let cameraExport = root.appending(path: "exported-with-camera.mp4")
        try Data("export-with-camera".utf8).write(to: cameraExport)
        let reexported = try history.replaceStudioMovie(
            of: exportedEntry, withFileAt: cameraExport, pixelWidth: 1600, pixelHeight: 1000, duration: 6.0,
            project: try JSONEncoder().encode(project)
        )
        try FileManager.default.removeItem(at: projectDir.appending(path: StudioFiles.project))
        let projectOnlyOutcome = await draft.recover(matching: kept)
        guard case .completed(let projectOnlyResult) = projectOnlyOutcome else {
            Issue.record("Expected completed project-only recovery, got \(projectOnlyOutcome)")
            return
        }
        #expect(!projectOnlyResult.addedMedia)
        #expect(history.studioMovieProject(of: reexported) != nil)
        #expect(try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: projectDir.appending(path: StudioFiles.project))) == project)
    }

    @Test func recoveryStaysIncompleteWhenDraftTelemetryCannotBeReadAndHistoryExists() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try InterruptedSave(in: root)
        let history = draft.history, entry = draft.entry
        try Data("not-valid-json".utf8).write(to: draft.telemetryURL)

        // Corrupt/unreadable telemetry while History entry exists must stay incomplete (never discarded)
        // so the draft and its camera copy are preserved for a later launch.
        let corruptOutcome = await draft.recover()
        guard case .incomplete(let corruptResult) = corruptOutcome else {
            Issue.record("Expected .incomplete when telemetry cannot be decoded and History entry exists, got \(corruptOutcome)")
            return
        }
        #expect(!corruptResult.isComplete)
        #expect(!corruptResult.savedTelemetry)
        #expect(corruptResult.expectedCamera)
        #expect(corruptResult.errorDescription != nil)

        // Missing telemetry file while History entry exists also stays incomplete rather than discarding the camera.
        try FileManager.default.removeItem(at: draft.telemetryURL)
        let missingOutcome = await draft.recover()
        guard case .incomplete(let missingResult) = missingOutcome else {
            Issue.record("Expected .incomplete when telemetry is unreadable and History entry exists, got \(missingOutcome)")
            return
        }
        #expect(!missingResult.isComplete)
        #expect(missingResult.expectedCamera)

        // Only once the History entry itself is gone does recovery return .discarded.
        history.delete(entry)
        let goneOutcome = await draft.recover()
        #expect(goneOutcome == .discarded)
    }

    @Test func recoveryStaysIncompleteWhenDraftCameraFileExistsButProbeFails() async throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try InterruptedSave(in: root)
        let history = draft.history, entry = draft.entry
        let telemetry = StudioTelemetry(
            width: 1600, height: 1000, pixelsPerPoint: 2,
            samples: [.init(time: 0, x: 400, y: 300, cursor: 0)],
            camera: .init(start: 0, fills: [], bubble: StudioProject.Camera(corner: .bottomLeft))
        )
        let draftTelemetry = StudioDraftTelemetry(
            telemetry: telemetry, isRetimed: true, cameraWanted: true,
            showsClicks: true, showsKeystrokes: false
        )
        try JSONEncoder().encode(draftTelemetry).write(to: draft.telemetryURL, options: .atomic)

        // A draft camera file is present on disk, but the readability probe fails right now:
        // recovery must stay incomplete so the draft camera is kept for a later launch.
        let unreadableOutcome = await StudioProjectStorage.recoverMissingAssets(
            forHistoryID: entry.id,
            telemetryURL: draft.telemetryURL,
            cameraURL: draft.camera,
            in: history,
            hasReadableVideo: { _ in false }
        )
        guard case .incomplete(let unreadableResult) = unreadableOutcome else {
            Issue.record("Expected .incomplete when draft camera exists on disk but probe fails, got \(unreadableOutcome)")
            return
        }
        #expect(!unreadableResult.isComplete)
        #expect(unreadableResult.expectedCamera)
        #expect(!unreadableResult.savedCamera)
        #expect(unreadableResult.errorDescription != nil)

        // On a later launch when the camera file becomes readable, recovery completes and restores camera.mov + telemetry.
        let recoveredOutcome = await draft.recover()
        guard case .completed(let recoveredResult) = recoveredOutcome else {
            Issue.record("Expected .completed once draft camera is readable, got \(recoveredOutcome)")
            return
        }
        #expect(recoveredResult.isComplete && recoveredResult.savedCamera)
        let projectDir = history.studioURL(for: entry)
        #expect(FileManager.default.fileExists(atPath: projectDir.appending(path: StudioFiles.camera).path(percentEncoded: false)))
        let updatedTelemetry = try JSONDecoder().decode(
            StudioTelemetry.self, from: Data(contentsOf: projectDir.appending(path: StudioFiles.telemetry))
        )
        #expect(updatedTelemetry.camera != nil)
        let savedProject = try JSONDecoder().decode(
            StudioProject.self, from: Data(contentsOf: projectDir.appending(path: StudioFiles.project))
        )
        #expect(savedProject.camera.corner == .bottomLeft)

        // Contrast: when no camera file was recorded (absent on disk), recovery completes without a camera.
        let noCamMovie = root.appending(path: "nocam.mp4")
        try Data("mp4-bytes".utf8).write(to: noCamMovie)
        let noCamEntry = try history.add(
            movingFileAt: noCamMovie, name: "Screen Only", kind: .recording,
            pixelWidth: 1600, pixelHeight: 1000, appName: "Xcode", duration: 6.0, pixelsPerPoint: 2
        )
        let draftDir = draft.camera.deletingLastPathComponent()
        let missingCameraURL = draftDir.appending(path: "missing.camera.mov")
        let screenOnlyTelemetry = StudioDraftTelemetry(
            telemetry: StudioTelemetry(width: 1600, height: 1000, pixelsPerPoint: 2, samples: [.init(time: 0, x: 400, y: 300, cursor: 0)]),
            isRetimed: true, cameraWanted: false
        )
        let screenOnlyTelemetryURL = draftDir.appending(path: "nocam.telemetry.json")
        try JSONEncoder().encode(screenOnlyTelemetry).write(to: screenOnlyTelemetryURL, options: .atomic)
        let noCamOutcome = await StudioProjectStorage.recoverMissingAssets(
            forHistoryID: noCamEntry.id,
            telemetryURL: screenOnlyTelemetryURL,
            cameraURL: missingCameraURL,
            in: history,
            hasReadableVideo: { _ in false }
        )
        guard case .completed(let noCamResult) = noCamOutcome else {
            Issue.record("Expected .completed when no camera file was recorded, got \(noCamOutcome)")
            return
        }
        #expect(noCamResult.isComplete && !noCamResult.expectedCamera)
    }
}
