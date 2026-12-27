import AVFoundation
import CoreMedia
import Foundation
import OMSCore
import OMSStudio
import Testing
@testable import OMSRecording

@Suite(.serialized)
struct RecordingRecoveryTests {
    @Test func draftsLeftBehindAreFoundOldestFirst() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let newer = try drafts.create(.init(startedAt: .now, appName: "Safari"))
        let older = try drafts.create(.init(startedAt: .now.addingTimeInterval(-60), appName: nil))
        let running = try drafts.create(.init(startedAt: .now, appName: nil))
        let neverWritten = try drafts.create(.init(startedAt: .now, appName: nil))
        for draft in [newer, older, running] {
            try Data([0]).write(to: draft.movieURL)
        }
        // A Studio recording's camera, beside its draft.
        try Data([0]).write(to: newer.cameraURL)
        // A movie whose record is gone still holds a recording.
        let orphan = drafts.directory.appending(path: "\(UUID().uuidString).mov")
        try Data([0]).write(to: orphan)

        let found = drafts.leftovers(excluding: [running.id])
        #expect(found.map(\.movieURL) == [orphan, older.movieURL, newer.movieURL])
        #expect(found.last?.info?.appName == "Safari")
        // A record without a movie is cleaned up.
        #expect(!drafts.leftovers().contains { $0.id == neverWritten.id })
        drafts.remove(newer)
        #expect(!drafts.leftovers().contains { $0.id == newer.id })
        // The camera's movie is no recording of its own, and goes with its draft.
        #expect(newer.cameraURL.lastPathComponent == "\(newer.id.uuidString).camera.mov")
        #expect(!FileManager.default.fileExists(atPath: newer.cameraURL.path(percentEncoded: false)))
    }

    @Test func aMovieCutShortIsReadableUpToItsLastFragment() async throws {
        let url = TestMedia.temporaryMovie()
        let copy = url.deletingLastPathComponent().appending(path: "cut-\(url.lastPathComponent)")
        let finished = copy.deletingPathExtension().appendingPathExtension("mp4")
        defer { [url, copy, finished].forEach { try? FileManager.default.removeItem(at: $0) } }
        let writer = try TestMedia.writer(url: url, audio: RecordingAudio(system: true, microphone: nil))
        // Five seconds, a frame and its audio at a time: fragments are written every two seconds.
        var audioTime = 0.0
        for index in 0..<150 {
            let seconds = Double(index) / 30
            try await TestMedia.append(TestMedia.frame(at: seconds, gray: UInt8(index % 200 + 20)), to: writer)
            while audioTime < seconds {
                await writer.appendAudio(TestMedia.audio(at: audioTime), to: .systemAudio)
                audioTime += 0.02
            }
        }
        // What a crash would leave: the file as it is while the writer still has it open.
        try await Task.sleep(for: .milliseconds(300))
        try FileManager.default.copyItem(at: url, to: copy)
        await writer.cancel()

        let asset = AVURLAsset(url: copy)
        let duration = try await asset.load(.duration).seconds
        #expect(duration >= 2, "only \(duration) s readable")
        let orphan = RecordingDrafts.Draft(id: UUID(), movieURL: copy, info: nil)
        #expect(await orphan.resolvedOutput() == .video)
        let movie = try await RecordingFinisher.finish(copy, to: finished)
        #expect(movie.duration >= 2)
        #expect(movie.hasAudio)
        #expect(try await TestMedia.frameCount(of: finished) >= 60)
    }

    private func cameraDraft(in drafts: RecordingDrafts) async throws -> (RecordingDrafts.Draft, Data) {
        let draft = try drafts.create(.init(startedAt: .now, appName: nil, output: .studio))
        let screen = try await TestMedia.movie(of: TestMedia.frame(at: 0, gray: 32))
        defer { try? FileManager.default.removeItem(at: screen) }
        let camera = try await TestMedia.movie(of: TestMedia.frame(at: 0, gray: 192))
        defer { try? FileManager.default.removeItem(at: camera) }
        try FileManager.default.copyItem(at: screen, to: draft.movieURL)
        try FileManager.default.copyItem(at: camera, to: draft.cameraURL)
        return (draft, try Data(contentsOf: camera))
    }

    @Test func aSurvivingCameraRecoversAsStudioEvenWhenBothRecordsAreGone() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(directory: root)
        let (draft, cameraBytes) = try await cameraDraft(in: drafts)
        let record = draft.movieURL.deletingPathExtension().appendingPathExtension("json")
        try FileManager.default.removeItem(at: record)
        let orphan = try #require(drafts.leftovers().first)
        #expect(orphan.info == nil)
        let output = await orphan.resolvedOutput()
        try #require(output == .studio)
        let recovered = try #require(try await orphan.recoveredTelemetry(for: output, pixelWidth: 320, pixelHeight: 240, duration: 1))
        #expect(recovered.telemetry.camera?.start == 0)
        #expect(recovered.telemetry.width == 320 && recovered.telemetry.height == 240)
        #expect(!recovered.checkpoint.showsClicks && !recovered.checkpoint.showsKeystrokes && recovered.checkpoint.showsCursor == false)
        #expect(try JSONDecoder().decode(StudioDraftTelemetry.self, from: Data(contentsOf: draft.telemetryURL)) == recovered.checkpoint)

        let history = HistoryStore(directory: root.appending(path: "History"))
        let screen = root.appending(path: "screen.mov")
        try FileManager.default.copyItem(at: draft.movieURL, to: screen)
        let entry = try history.add(
            movingFileAt: screen, name: "Recovered", kind: .recording, pixelWidth: 320, pixelHeight: 240, appName: nil, duration: 1
        )
        let linked = try drafts.markKeptInHistory(orphan, historyID: entry.id, removingMovie: false)
        let folder = history.studioURL(for: entry)
        let omitted = StudioProjectStorage.save(
            telemetry: recovered.telemetry, project: StudioProject(), cameraURL: nil, to: folder
        )
        #expect(!omitted.isComplete && omitted.expectedCamera && !omitted.savedCamera)
        let partial = StudioProjectStorage.save(
            telemetry: recovered.telemetry, project: StudioProject(), cameraURL: linked.cameraURL, to: folder,
            copyCamera: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        #expect(!partial.isComplete && partial.expectedCamera && !partial.savedCamera)
        #expect(try Data(contentsOf: linked.cameraURL) == cameraBytes)
        let outcome = await StudioProjectStorage.recoverMissingAssets(
            forHistoryID: entry.id, telemetryURL: linked.telemetryURL, cameraURL: linked.cameraURL,
            in: history, draftInfo: linked.info, hasReadableVideo: RecordingDrafts.hasReadableVideo(at:)
        )
        guard case .completed(let result) = outcome, result.savedCamera else {
            Issue.record("Retry did not preserve both recordings")
            return
        }
        drafts.remove(linked)
        #expect(try Data(contentsOf: folder.appending(path: StudioFiles.camera)) == cameraBytes)
        #expect(try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: folder.appending(path: StudioFiles.telemetry))) == recovered.telemetry)
    }

    @Test func aDamagedRecordKeepsTheRetimedPointerAndRestoresCameraTiming() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(directory: root)
        let (draft, cameraBytes) = try await cameraDraft(in: drafts)
        try Data("{".utf8).write(to: draft.movieURL.deletingPathExtension().appendingPathExtension("json"))
        var telemetry = StudioTelemetry(width: 160, height: 120, pixelsPerPoint: 2, samples: [.init(time: 0.25, x: 30, y: 60, cursor: 0)])
        telemetry.cameraFailed = true
        let checkpoint = StudioDraftTelemetry(
            telemetry: telemetry, isRetimed: true, movieStart: 100, pauses: [.init(start: 100.25, end: 102.25)],
            cameraStart: 99.875, cameraFills: [.init(time: 102.5, fills: true)],
            cameraBubble: .init(corner: .bottomLeft), cameraWanted: true, showsKeystrokes: false
        )
        let bytes = try JSONEncoder().encode(checkpoint)
        try bytes.write(to: draft.telemetryURL)
        let orphan = try #require(drafts.leftovers().first)
        let output = await orphan.resolvedOutput()
        #expect(output == .studio)
        let recovered = try #require(try await orphan.recoveredTelemetry(for: output, pixelWidth: 320, pixelHeight: 240, duration: 1))
        #expect(recovered.telemetry.samples == telemetry.samples && recovered.telemetry.cameraFailed != true)
        #expect(recovered.telemetry.camera == .init(start: -0.125, fills: [0.5...1], bubble: .init(corner: .bottomLeft)))
        #expect(try Data(contentsOf: draft.telemetryURL) == bytes)

        let damaged = Data("{".utf8)
        try damaged.write(to: draft.telemetryURL)
        await #expect(throws: DecodingError.self) {
            try await orphan.recoveredTelemetry(for: output, pixelWidth: 320, pixelHeight: 240, duration: 1)
        }
        #expect(try Data(contentsOf: draft.telemetryURL) == damaged)
        #expect(try Data(contentsOf: draft.cameraURL) == cameraBytes)
        try FileManager.default.removeItem(at: draft.movieURL)
        #expect(drafts.leftovers().isEmpty)
        #expect(try Data(contentsOf: draft.cameraURL) == cameraBytes)
    }

    @Test func onlyAUsableCameraCanReplaceAMissingCheckpointAndLivePointerDataSurvives() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(directory: root)
        let draft = try drafts.create(.init(startedAt: .now, appName: nil, output: .studio, pixelsPerPoint: 2))
        let movie = try await TestMedia.movie(of: TestMedia.frame(at: 0))
        defer { try? FileManager.default.removeItem(at: movie) }
        try FileManager.default.copyItem(at: movie, to: draft.movieURL)
        let damaged = Data("unreadable camera".utf8)
        try damaged.write(to: draft.cameraURL)
        await #expect(throws: CocoaError.self) {
            try await draft.recoveredTelemetry(for: .studio, pixelWidth: 320, pixelHeight: 240, duration: 1)
        }
        #expect(!FileManager.default.fileExists(atPath: draft.telemetryURL.path))
        #expect(try Data(contentsOf: draft.cameraURL) == damaged)
        try FileManager.default.removeItem(at: draft.cameraURL)
        try FileManager.default.copyItem(at: movie, to: draft.cameraURL)
        var live = StudioTelemetry(width: 160, height: 120, pixelsPerPoint: 2, samples: [.init(time: 0.25, x: 5, y: 8, cursor: 0)])
        live.cameraFailed = true
        let recovery = try #require(try await draft.recoveredTelemetry(
            for: .studio, pixelWidth: 320, pixelHeight: 240, duration: 1, live: live
        ))
        #expect(recovery.telemetry.camera != nil && recovery.telemetry.cameraFailed != true)
        #expect(recovery.telemetry.samples == live.samples && recovery.checkpoint.telemetry.samples == live.samples)

        // A Video that only records cursor movement doesn't have a camera movie.
        let plain = try drafts.create(.init(startedAt: .now, appName: nil, output: .video))
        try Data().write(to: plain.cameraURL)
        let pointer = StudioDraftTelemetry(telemetry: .init(width: 160, height: 120, pixelsPerPoint: 2), isRetimed: true, showsKeystrokes: false)
        try JSONEncoder().encode(pointer).write(to: plain.telemetryURL)
        let video = try #require(try await plain.recoveredTelemetry(for: .video, pixelWidth: 320, pixelHeight: 240, duration: 1))
        #expect(video.telemetry == pointer.telemetry && video.checkpoint == pointer)
    }

    @Test func cameraRecoveryNeverChangesAnExplicitOutputOrPrunesTheOnlySurvivingMovie() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(directory: root)
        let movie = try await TestMedia.movie(of: TestMedia.frame(at: 0))
        defer { try? FileManager.default.removeItem(at: movie) }
        let old = Date.now.addingTimeInterval(-10 * 86_400)
        for output in RecordingOutput.allCases {
            let draft = try drafts.create(.init(startedAt: old, appName: nil, output: output))
            try FileManager.default.copyItem(at: movie, to: draft.cameraURL)
            try Data([0]).write(to: draft.movieURL)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: draft.movieURL.path)
            #expect(await draft.resolvedOutput() == output)
            #expect(!(await drafts.pruneIfExpiredAndUnreadable(draft, isReadable: { _ in false })))
            try FileManager.default.removeItem(at: draft.movieURL)
            if output == .video { try FileManager.default.removeItem(at: draft.movieURL.deletingPathExtension().appendingPathExtension("json")) }
            #expect(drafts.leftovers().isEmpty)
            #expect(try Data(contentsOf: draft.cameraURL) == Data(contentsOf: movie))
        }
    }

    /// The movie written again with its voice isolated is no recording of its own: it stays beside its draft, and one a
    /// crash left after its draft went is removed.
    @Test func aVoiceScratchStaysWithItsDraftAndGoesWithoutIt() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let draft = try drafts.create(.init(startedAt: .now, appName: nil, output: .audio, isolatesVoice: true))
        try Data([0]).write(to: draft.movieURL)
        try Data([0]).write(to: draft.voiceURL)
        let stray = drafts.directory.appending(path: "\(UUID().uuidString).voice.mov")
        try Data([0]).write(to: stray)

        let found = drafts.leftovers()
        #expect(found.map(\.id) == [draft.id])
        #expect(found.first?.info?.isolatesVoice == true)
        #expect(draft.voiceURL.lastPathComponent == "\(draft.id.uuidString).voice.mov")
        #expect(FileManager.default.fileExists(atPath: draft.voiceURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: stray.path(percentEncoded: false)))

        drafts.remove(draft)
        #expect(!FileManager.default.fileExists(atPath: draft.voiceURL.path(percentEncoded: false)))
        #expect(RecordingDrafts.owner(ofFileBesideAMovie: "\(draft.id.uuidString).json") == nil)
        #expect(RecordingDrafts.owner(ofFileBesideAMovie: "\(draft.id.uuidString).mov") == nil)
    }

    @Test func telemetryCheckpointsStayWithTheirDraftAndAreRemovedTogether() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let draft = try drafts.create(.init(startedAt: .now, appName: "Xcode", output: .studio))
        try Data([0]).write(to: draft.movieURL)
        try Data([0]).write(to: draft.cameraURL)
        try Data("{\"telemetry\":true}".utf8).write(to: draft.telemetryURL)

        let found = drafts.leftovers()
        #expect(found.map(\.id) == [draft.id])
        #expect(draft.telemetryURL.lastPathComponent == "\(draft.id.uuidString).telemetry.json")

        drafts.remove(draft)
        #expect(!FileManager.default.fileExists(atPath: draft.movieURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: draft.cameraURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: draft.telemetryURL.path(percentEncoded: false)))
        #expect(drafts.leftovers().isEmpty)
    }

    @Test func diskSpaceChecksEnforceStartAndRecordingThresholds() throws {
        let nonExistent = FileManager.default.temporaryDirectory.appending(path: "Missing-\(UUID().uuidString)/Drafts")
        let drafts = RecordingDrafts(directory: nonExistent)
        var probedURL: URL?
        let lowToStart = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesToStart) { url in
            probedURL = url
            return RecordingDrafts.minimumFreeBytesToStart - 1
        }
        let probe = try #require(probedURL)
        #expect(FileManager.default.fileExists(atPath: probe.path(percentEncoded: false)))
        #expect(lowToStart == .insufficient(
            availableBytes: RecordingDrafts.minimumFreeBytesToStart - 1,
            requiredBytes: RecordingDrafts.minimumFreeBytesToStart
        ))

        let okToStart = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesToStart) { _ in
            RecordingDrafts.minimumFreeBytesToStart
        }
        #expect(okToStart == .sufficient(availableBytes: RecordingDrafts.minimumFreeBytesToStart))

        let lowWhileRecording = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesWhileRecording) { _ in
            RecordingDrafts.minimumFreeBytesWhileRecording - 1024
        }
        #expect(lowWhileRecording == .insufficient(
            availableBytes: RecordingDrafts.minimumFreeBytesWhileRecording - 1024,
            requiredBytes: RecordingDrafts.minimumFreeBytesWhileRecording
        ))

        let unreadable = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesToStart) { _ in nil }
        #expect(unreadable == .sufficient(availableBytes: nil))
    }

    @Test func keptHistoryDraftSurvivesWithoutMovieAndOlderThanSevenDaysIsNotDeleted() async throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }

        let oldDate = Date.now.addingTimeInterval(-10 * 86_400)
        let draft = try drafts.create(.init(startedAt: oldDate, appName: "Xcode", output: .studio))
        try Data("movie".utf8).write(to: draft.movieURL)
        try Data("camera".utf8).write(to: draft.cameraURL)
        try Data("{\"telemetry\":true}".utf8).write(to: draft.telemetryURL)

        let historyID = UUID()
        let kept = try drafts.markKeptInHistory(draft, historyID: historyID)

        // Draft movie is dropped once History holds it, while Studio sidecars stay for recovery.
        #expect(!FileManager.default.fileExists(atPath: kept.movieURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: kept.cameraURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: kept.telemetryURL.path(percentEncoded: false)))
        #expect(kept.info?.keptHistoryID == historyID)

        // Backdate every remaining file to 10 days ago.
        for file in [kept.cameraURL, kept.telemetryURL, drafts.directory.appending(path: "\(kept.id.uuidString).json")] {
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: file.path(percentEncoded: false))
        }

        // Launch discovery keeps the partial Studio draft even though its movie file is gone.
        let found = drafts.leftovers()
        #expect(found.count == 1)
        #expect(found.first?.id == kept.id)
        #expect(found.first?.info?.keptHistoryID == historyID)

        // The 7-day cleanup never deletes a partial Studio draft linked to a History entry.
        let pruned = await drafts.pruneIfExpiredAndUnreadable(kept)
        #expect(!pruned)
        #expect(drafts.leftovers().count == 1)
        #expect(FileManager.default.fileExists(atPath: kept.cameraURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: kept.telemetryURL.path(percentEncoded: false)))
    }

    @Test func sevenDayCleanupDeletesOnlyVerifiedUnreadableMovieDrafts() async throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }

        let oldDate = Date.now.addingTimeInterval(-10 * 86_400)
        let recentDate = Date.now.addingTimeInterval(-2 * 86_400)

        // 1. Readable 10-day-old movie draft: must NOT be deleted.
        let readableOld = try drafts.create(.init(startedAt: oldDate, appName: nil, output: .video))
        let writer = try TestMedia.writer(url: readableOld.movieURL)
        for index in 0..<15 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        _ = try await writer.finish(at: TestMedia.time(0.6))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: readableOld.movieURL.path(percentEncoded: false))

        // 2. Unreadable 10-day-old movie draft: MUST be deleted.
        let corruptOld = try drafts.create(.init(startedAt: oldDate, appName: nil, output: .video))
        try Data([0, 1, 2, 3, 4]).write(to: corruptOld.movieURL)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: corruptOld.movieURL.path(percentEncoded: false))

        // 3. Unreadable 2-day-old movie draft: too young, must NOT be deleted yet.
        let corruptRecent = try drafts.create(.init(startedAt: recentDate, appName: nil, output: .video))
        try Data([0, 1, 2, 3, 4]).write(to: corruptRecent.movieURL)
        try FileManager.default.setAttributes([.modificationDate: recentDate], ofItemAtPath: corruptRecent.movieURL.path(percentEncoded: false))

        #expect(!(await drafts.pruneIfExpiredAndUnreadable(readableOld)))
        #expect(FileManager.default.fileExists(atPath: readableOld.movieURL.path(percentEncoded: false)))

        #expect(!(await drafts.pruneIfExpiredAndUnreadable(corruptRecent)))
        #expect(FileManager.default.fileExists(atPath: corruptRecent.movieURL.path(percentEncoded: false)))

        #expect(await drafts.pruneIfExpiredAndUnreadable(corruptOld))
        #expect(!FileManager.default.fileExists(atPath: corruptOld.movieURL.path(percentEncoded: false)))
    }

    @Test func aStudioDraftKeepsItsMovieForItsSoundsOnceLinked() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let draft = try drafts.create(.init(startedAt: .now, appName: "Xcode", output: .studio))
        try Data("movie".utf8).write(to: draft.movieURL)

        let historyID = UUID()
        let kept = try drafts.markKeptInHistory(draft, historyID: historyID, removingMovie: false)

        // Linked, with the movie still there to read the sounds from, and found so by launch recovery.
        #expect(kept.info?.keptHistoryID == historyID)
        #expect(FileManager.default.fileExists(atPath: kept.movieURL.path(percentEncoded: false)))
        #expect(drafts.leftovers().first?.info?.keptHistoryID == historyID)
    }

    @Test func failedRemovalAndALinkWrittenDuringProbeBothKeepTheDraftRecord() async throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let old = Date.now.addingTimeInterval(-8 * 86_400)
        let draft = try drafts.create(.init(startedAt: old, appName: "Notes", output: .studio))
        try Data([1]).write(to: draft.movieURL)
        try Data([2]).write(to: draft.cameraURL)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: draft.movieURL.path(percentEncoded: false))
        var tried = false
        let pruned = await drafts.pruneIfExpiredAndUnreadable(draft, removeMovie: { url in
            #expect(url == draft.movieURL)
            tried = true
            throw CocoaError(.fileWriteNoPermission)
        }, isReadable: { _ in false })
        #expect(tried && !pruned)
        #expect(drafts.leftovers().first?.info?.appName == "Notes")
        #expect(try Data(contentsOf: draft.cameraURL) == Data([2]))

        let historyID = UUID()
        let linked = await drafts.pruneIfExpiredAndUnreadable(draft, isReadable: { _ in
            do { try drafts.markKeptInHistory(draft, historyID: historyID, removingMovie: false) }
            catch { Issue.record(error) }
            return false
        })
        #expect(!linked)
        #expect(drafts.leftovers().first?.info?.keptHistoryID == historyID)
        #expect(try Data(contentsOf: draft.movieURL) == Data([1]))
    }

    @Test func missingMovieWithUnreadableLinkDoesNotLoseCameraOrTelemetry() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let draft = try drafts.create(.init(startedAt: .now, appName: nil, output: .studio))
        try Data([1]).write(to: draft.cameraURL)
        try Data([2]).write(to: draft.telemetryURL)
        let historyID = UUID()
        try drafts.markKeptInHistory(draft, historyID: historyID)
        let record = draft.movieURL.deletingPathExtension().appendingPathExtension("json")
        let link = try Data(contentsOf: record)
        try Data("{".utf8).write(to: record)
        #expect(drafts.leftovers().isEmpty)
        #expect(try Data(contentsOf: draft.cameraURL) == Data([1]))
        #expect(try Data(contentsOf: draft.telemetryURL) == Data([2]))
        try link.write(to: record)
        #expect(drafts.leftovers().first?.info?.keptHistoryID == historyID)
    }

    @Test func explicitDiscardSurvivesInterruptedWriterShutdownAndRetriesCleanup() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }
        let draft = try drafts.create(.init(startedAt: .now, appName: nil))
        try Data([1]).write(to: draft.cameraURL)
        try drafts.markDiscarded(draft)
        // Unlink cannot remove a directory. The marker must survive this cleanup failure.
        try FileManager.default.createDirectory(at: draft.movieURL, withIntermediateDirectories: false)
        #expect(drafts.leftovers().isEmpty)
        try FileManager.default.removeItem(at: draft.movieURL)
        try Data([1]).write(to: draft.movieURL)
        #expect(drafts.leftovers().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: drafts.directory.path(percentEncoded: false)).isEmpty)
    }

    @Test func markKeptInHistoryKeepsDraftMovieWhenLinkWriteFails() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }

        let draft = try drafts.create(.init(startedAt: .now, appName: "Xcode", output: .studio))
        try Data("movie".utf8).write(to: draft.movieURL)
        try Data("camera".utf8).write(to: draft.cameraURL)
        try Data("{\"telemetry\":true}".utf8).write(to: draft.telemetryURL)

        #expect(throws: CocoaError.self) {
            try drafts.markKeptInHistory(draft, historyID: UUID()) { _, _ in
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }

        // The draft movie and Studio assets must remain on disk so launch recovery does not strand them.
        #expect(FileManager.default.fileExists(atPath: draft.movieURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: draft.cameraURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: draft.telemetryURL.path(percentEncoded: false)))
        let found = drafts.leftovers()
        #expect(found.count == 1)
        #expect(found.first?.id == draft.id)
        #expect(found.first?.info?.keptHistoryID == nil)
    }

    @Test func restartDecisionKeepsCurrentRecordingWhenFreeSpaceIsBelowStartMinimum() {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        let threeHundredMiB: Int64 = 300 * 1_024 * 1_024

        // Above the 250 MiB while-recording floor but below the 500 MiB start gate: keep the current recording.
        let refused = drafts.restartDecision { _ in threeHundredMiB }
        #expect(refused == .keepCurrent(
            availableBytes: threeHundredMiB,
            requiredBytes: RecordingDrafts.minimumFreeBytesToStart
        ))

        // At or above 500 MiB free (or when disk space can't be measured): allow restart.
        #expect(drafts.restartDecision { _ in RecordingDrafts.minimumFreeBytesToStart } == .restart)
        #expect(drafts.restartDecision { _ in nil } == .restart)
    }

    @Test func leftoversCleansOrphanedSidecarsWhoseMovieIsMissing() throws {
        let drafts = RecordingDrafts(directory: FileManager.default.temporaryDirectory.appending(path: "RecordingDrafts-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: drafts.directory) }

        // 1. Draft record without a movie and without keptHistoryID, plus orphaned camera & telemetry sidecars.
        let abandoned = try drafts.create(.init(startedAt: .now, appName: "Xcode", output: .studio))
        try Data("camera".utf8).write(to: abandoned.cameraURL)
        try Data("{\"telemetry\":true}".utf8).write(to: abandoned.telemetryURL)

        // 2. Completely orphaned sidecars (no .json and no .mov at all).
        let ghostID = UUID()
        let ghostCamera = drafts.directory.appending(path: "\(ghostID.uuidString).camera.mov")
        let ghostTelemetry = drafts.directory.appending(path: "\(ghostID.uuidString).telemetry.json")
        try Data("camera".utf8).write(to: ghostCamera)
        try Data("{\"telemetry\":true}".utf8).write(to: ghostTelemetry)

        // 3. Running recording (excluded) whose .mov hasn't landed yet: sidecars must NOT be deleted.
        let running = try drafts.create(.init(startedAt: .now, appName: "Safari", output: .studio))
        try Data("camera".utf8).write(to: running.cameraURL)
        try Data("{\"telemetry\":true}".utf8).write(to: running.telemetryURL)

        // 4. Kept-in-History Studio draft whose .mov was removed: sidecars MUST stay for recovery.
        let keptRaw = try drafts.create(.init(startedAt: .now, appName: "Notes", output: .studio))
        try Data("movie".utf8).write(to: keptRaw.movieURL)
        try Data("camera".utf8).write(to: keptRaw.cameraURL)
        try Data("{\"telemetry\":true}".utf8).write(to: keptRaw.telemetryURL)
        let kept = try drafts.markKeptInHistory(keptRaw, historyID: UUID())

        let found = drafts.leftovers(excluding: [running.id])
        #expect(found.map(\.id) == [kept.id])
        #expect(!FileManager.default.fileExists(atPath: abandoned.cameraURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: abandoned.telemetryURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: ghostCamera.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: ghostTelemetry.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: running.cameraURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: running.telemetryURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: kept.cameraURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: kept.telemetryURL.path(percentEncoded: false)))
    }
}
