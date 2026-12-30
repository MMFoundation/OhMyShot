import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import OMSAnnotate
import OMSCore
import OMSDesign
import OMSRecording
import OMSStudio
import OMSStudioUI
import OMSUI
import OSLog

extension RecordingCoordinator {
    /// A card, History and Replay can outlive Studio. Check both the latest edits and the
    /// actual movie marker before handing out the history file, even after relaunch.
    func canDeliverRecording(id: UUID, at url: URL, notify: Bool = true) -> Bool {
        let folder = HistoryStore.studioURL(forFileAt: url)
        if StudioProject.canDeliverMovie(in: folder, liveProject: studioWindows[id]?.studio.project) { return true }
        if notify {
            notice.show(StudioProject.redactionDeliveryMessage, near: NSEvent.mouseLocation)
        }
        return false
    }

    /// Hands a kept recording on as a capture is: copied, saved, uploaded, and given a card as the choices Settings has
    /// for recordings say.
    @discardableResult
    func present(
        _ entry: HistoryItem, displayID: CGDirectDisplayID, delivery: Delivery = .ordinary,
        sizeReport: RecordingSizeReport? = nil, draft: RecordingDrafts.Draft? = nil, fallbackOriginal: RegularFileStamp? = nil,
        uploadPermit: RecordingUploadPermit? = nil, preparedThumbnail: CGImage? = nil, clipboard: Int? = nil,
        stillCurrent: () -> Bool = { true }
    ) async -> Bool {
        let url = history.fileURL(for: entry)
        let clipboard = clipboard ?? files.pasteboard.changeCount
        guard let stamp = RegularFileStamp(url), fallbackOriginal == nil || stamp == fallbackOriginal else { return false }
        func canPresent() -> Bool {
            guard stillCurrent(), RegularFileStamp(url) == stamp, studioDeliveries[entry.id]?.isCancelled != true,
                  let current = history.item(forFileAt: url), current.id == entry.id,
                  current.effectiveContentRevision == entry.effectiveContentRevision else { return false }
            return canDeliverRecording(id: entry.id, at: url)
        }
        guard canPresent() else { return false }
        let after = settings.afterCapture(for: .recording)
        let wantsCopy = delivery != .quiet && after.copies
        let thumbnail: CGImage
        if let preparedThumbnail { thumbnail = preparedThumbnail }
        else { thumbnail = await HistoryStore.thumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels) ?? Self.blankThumbnail }
        guard canPresent() else { return false }
        let copied = wantsCopy && files.pasteboard.changeCount == clipboard && files.copyRecording(fileAt: url)
        let copyVersion = copied ? files.pasteboard.changeCount : clipboard
        var item = QuickAccessItem(entry, fileURL: url, thumbnail: thumbnail, displayID: displayID, recordingSizeReport: sizeReport)
        let saved = after.saves ? files.saveRecording(fileAt: url, of: entry) : nil
        item.savedURL = saved?.url
        item.ownSavedURL = saved?.url
        // An unresolved draft can be recovered again on every launch. An automatic upload
        // would send it each time and could put the returned link on the clipboard.
        let normal = delivery == .ordinary && fallbackOriginal == nil
        let generation = uploadPermit?.consume()
        var requestsUpload = false
        if normal {
            rememberOrdinarySource(entry, stamp: stamp)
            if let generation, after.uploads, let uploadKept {
                let authorized = uploadAuthorization(generation, entry: entry, stamp: stamp)
                if authorized() {
                    requestsUpload = true
                    uploadKept(entry, copyVersion, authorized)
                }
            }
        }
        // A request is not a receipt. Keep the original draft and the exact
        // delivered revision while a hidden upload is its only destination.
        let uploading = requestsUpload && (files.uploadStarted?(entry.id) ?? true)
        let unsaved = settings.historyRetention == .never && item.validatedSavedURL == nil
        let waitingForUpload = unsaved && uploading && !after.showsQuickAccess && saved == nil && (!wantsCopy || copied)
        let outputFailed = (wantsCopy && !copied) || saved != nil ||
            ((uploadPermit != nil || after.uploads) && !uploading)
        let needsRecovery = unsaved && !waitingForUpload && (!normal || after.showsQuickAccess || outputFailed)
        if (needsRecovery || waitingForUpload), onRecordingSaveRecovery == nil { return false }
        if let draft {
            pendingRecoveries[entry.id] = draft
            if (needsRecovery || waitingForUpload), draft.info?.keptHistoryID == nil, let stamp = RegularFileStamp(draft.movieURL) {
                recoveryVersions[entry.id] = (entry.effectiveContentRevision, stamp)
            }
        }
        if waitingForUpload {
            let release = acquireDeliveryLease?(entry.id)
            files.watchRecordingUpload(entry, hasRecoverableDraft: { [weak self] in
                self?.hasRecoveryDraft(entry.id) == true
            }) { [weak self, item] recover in
                defer { release?() }
                guard let self else { return }
                if recover {
                    // Hand off to a card before releasing the lease. Never offer
                    // a replacement file under the recording's original name.
                    guard RegularFileStamp(url) == stamp else { return }
                    onRecordingSaveRecovery?(item)
                } else {
                    recoveryFinished(entry.id)
                }
            }
        }
        let show = needsRecovery ? onRecordingSaveRecovery : onRecorded
        show?(item)
        if !needsRecovery, !waitingForUpload, draft != nil { recoveryFinished(entry.id) }
        if let fallbackOriginal { offerOriginal(entry, stamp: fallbackOriginal, saved: item.validatedSavedURL) }
        if let failure = saved?.failure { saveFailed?(failure, entry.id) }
        return true
    }

    /// A file reference on the clipboard is not a restorable recording. Only
    /// an untouched, independently recoverable draft can stand in for this copy.
    func hasRecoveryDraft(_ id: UUID) -> Bool {
        guard let expected = recoveryVersions[id], let draft = pendingRecoveries[id],
              draft.info?.keptHistoryID == nil, history.item(id: id)?.effectiveContentRevision == expected.revision
        else { return false }
        return RegularFileStamp(draft.movieURL) == expected.movie
    }

    func recoveryFinished(_ id: UUID) {
        recoveryVersions.removeValue(forKey: id)
        effectNotices.dismiss(id)
        if let draft = pendingRecoveries.removeValue(forKey: id) { drafts.remove(draft) }
        recoveryLeases.removeValue(forKey: id)?()
    }

    /// Saves a copy of a recording from its window or Studio, which beep when it is not saved; why is said by the pointer.
    private func saveCopy(of url: URL) -> URL? {
        let saved = files.saveRecording(fileAt: url, of: history.item(forFileAt: url))
        if let failure = saved.failure { saveFailed?(failure, nil) }
        return saved.url
    }

    /// Stops a recording before the app quits, and keeps the edits in open recording windows; `done` runs
    /// once every recording is kept. Returns false when there was nothing to wait for.
    func finishBeforeQuitting(_ done: @escaping (Bool) -> Void) -> Bool {
        switch phase {
        case .countingDown: cancelCountdown()
        case .starting, .recording: stop()
        case .idle: break
        }
        guard finishing > 0 || !openCaptureIDs.isEmpty || !playerWindows.isEmpty else { return false }
        Task {
            await waitForFinishing()
            let recordingWindows = Array(windows.values) + Array(playerWindows.values)
            guard await closeSavedWindows(recordingWindows, close: { $0.closeIfSaved(then: $1) }) else { return done(false) }
            guard await closeSavedWindows(Array(studioWindows.values), close: { $0.closeIfSaved(then: $1) }) else { return done(false) }
            await waitForFinishing()
            done(openCaptureIDs.isEmpty && playerWindows.isEmpty && !isRecording && !isCountingDown)
        }
        return true
    }

    private func closeSavedWindows<Window>(_ windows: [Window], close: (Window, @escaping (Bool) -> Void) -> Void) async -> Bool {
        for window in windows {
            let saved: Bool = await withCheckedContinuation { continuation in
                close(window) { continuation.resume(returning: $0) }
            }
            guard saved else { return false }
        }
        return true
    }

    func releaseWindowIfClosed(_ id: UUID) {
        if !openCaptureIDs.contains(id) { windowClosed?(id) }
    }

    /// Opens a kept recording: sound alone, which has nothing to show, in QuickTime Player; any other in its window.
    func open(_ entry: HistoryItem) {
        guard entry.media != .audio else { return play(soundAt: history.fileURL(for: entry)) }
        openInWindow(entry)
    }

    /// Opens a kept recording in the recording window: to play, trim, leave the sound out, make smaller, or
    /// make a GIF of; a GIF only plays.
    private func openInWindow(_ entry: HistoryItem) {
        if let window = windows[entry.id] { return window.show() }
        if let window = studioWindows[entry.id] { return window.show() }
        if preparingStudio.contains(entry.id) { return }
        if openingStudio[entry.id] != nil || history.hasStudioProject(entry) {
            _ = beginOpeningStudio(entry, shows: true)
            return
        }
        makeWindow(for: entry).show()
    }

    /// Plays a recording of sound alone in QuickTime Player, asked for by name as the recording window asks for it: the
    /// app that opens M4As, often Music, would take it into its library.
    private func play(soundAt url: URL) {
        Task {
            do {
                if let player = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX") {
                    _ = try await NSWorkspace.shared.open([url], withApplicationAt: player, configuration: NSWorkspace.OpenConfiguration())
                } else if !NSWorkspace.shared.open(url) {
                    NSSound.beep()
                }
            } catch {
                Log.recording.error("Playing a recording of sound failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                NSSound.beep()
            }
        }
    }

    /// Opens an external video or animated GIF directly in standalone video-player mode without copying it into
    /// Capture History or modifying the file on close. Returns false when the file cannot be read as a video.
    func openExternalVideo(at url: URL) async -> Bool {
        let key = url.standardizedFileURL
        if let existing = playerWindows[key] {
            existing.show()
            return true
        }
        guard let dimensions = await Self.externalVideoDimensions(at: key) else { return false }
        if let existing = playerWindows[key] {
            existing.show()
            return true
        }
        let path = key.path(percentEncoded: false)
        let title = FileManager.default.displayName(atPath: path)
        let controller = RecordingWindowController(
            fileURL: key,
            title: title.isEmpty ? key.lastPathComponent : title,
            pixelWidth: dimensions.pixelWidth,
            pixelHeight: dimensions.pixelHeight,
            pixelsPerPoint: nil,
            hasOriginal: false,
            defaultGIFFrameRate: settings.recordingGIFFrameRate,
            sourcePath: path,
            appName: nil,
            mode: .player,
            actions: playerActions(for: key)
        )
        controller.writeRecordingToClipboard = { [weak self] in self?.files.copyRecording(fileAt: $0) ?? false }
        controller.onClose = MemoryRelief.unlinkOnClose(controller) { [weak self] closing in
            guard let self, playerWindows[key] === closing else { return }
            playerWindows[key] = nil
        }
        playerWindows[key] = controller
        controller.show()
        return true
    }

    private func playerActions(for url: URL) -> RecordingWindowController.Actions {
        .init(
            keep: { _, _ in url },
            revert: { url },
            makeGIF: { _, _ in },
            save: { [weak self] fileURL in self?.saveCopy(of: fileURL) },
            copy: { [weak self] fileURL in self?.files.copy(fileAt: fileURL) },
            exportCopy: { edit, destination, progress in
                let ext = destination.pathExtension.isEmpty ? (url.pathExtension.isEmpty ? "mp4" : url.pathExtension) : destination.pathExtension
                let temporary = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
                defer { try? FileManager.default.removeItem(at: temporary) }
                let movie = try await RecordingFinisher.export(url, to: temporary, edits: Self.edits(edit), progress: progress)
                try Task.checkCancellation()
                try AtomicFileCopy.refuseSaving(over: url, at: destination)
                let outcome = await AtomicFileCopy.save(movie.url, as: destination)
                switch outcome {
                case .failed(let failure): throw failure
                case .cancelled: throw CancellationError()
                case .saved: break
                }
            },
            openInTimelineEditor: { [weak self] fileURL, edit in
                guard let self else { return }
                Task { await self.openExternalVideoInTimelineEditor(at: fileURL, initialEdit: edit) }
            }
        )
    }

    /// Upgrades a regular recording or Instant Replay clip in Capture History into a non-destructive Studio
    /// project and opens it in the full Studio timeline editor (preserving any active quick-trim/audio/color edits).
    func openRecordingInTimelineEditor(id: UUID, initialEdit: RecordingEdit = RecordingEdit()) async {
        if let studio = studioWindows[id] { return studio.show() }
        guard !preparingStudio.contains(id), let entry = history.item(id: id) else { return }
        let quick = windows[id]
        if quick == nil, history.hasStudioProject(entry) {
            return await openStudio(entry, shows: true)
        }
        let liveEdit = quick?.beginTimelineHandoff()
        guard quick == nil || liveEdit != nil else { return }
        do {
            try await installTimeline(for: entry, edit: liveEdit ?? initialEdit)
            quick?.finishTimelineHandoff(opened: true)
        } catch {
            quick?.finishTimelineHandoff(opened: false)
            timelineHandoffFailed(error)
        }
    }

    /// Imports an external video opened in `.player` mode into Capture History as a Studio project (leaving the
    /// original file on disk untouched) and opens it in the full Studio timeline editor.
    @discardableResult
    func openExternalVideoInTimelineEditor(at url: URL, initialEdit: RecordingEdit = RecordingEdit()) async -> UUID? {
        let key = url.standardizedFileURL
        let player = playerWindows[key]
        let liveEdit = player?.beginTimelineHandoff()
        guard player == nil || liveEdit != nil else { return nil }
        finishing += 1
        defer { finished() }
        let ext = key.pathExtension.isEmpty ? "mp4" : key.pathExtension
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
        do {
            try await AtomicFileCopy.copy(from: key, to: copy)
            guard let dimensions = await Self.externalVideoDimensions(at: copy) else { throw CocoaError(.fileReadCorruptFile) }
            let duration = try await AVURLAsset(url: copy).load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let baseName = key.deletingPathExtension().lastPathComponent
            let entry = try history.add(
                movingFileAt: copy,
                name: baseName.isEmpty ? "Video" : baseName,
                kind: .recording,
                pixelWidth: dimensions.pixelWidth,
                pixelHeight: dimensions.pixelHeight,
                appName: nil,
                duration: duration,
                pixelsPerPoint: 1
            )
            do {
                try await installTimeline(for: entry, edit: liveEdit ?? initialEdit)
            } catch {
                // This import has never been presented. Leave the user's original and player untouched.
                if let stillHere = history.item(id: entry.id), !openCaptureIDs.contains(entry.id) { history.delete(stillHere) }
                throw error
            }
            onKept?(entry)
            player?.finishTimelineHandoff(opened: true)
            return entry.id
        } catch {
            try? FileManager.default.removeItem(at: copy)
            player?.finishTimelineHandoff(opened: false)
            timelineHandoffFailed(error)
            return nil
        }
    }

    /// The source is held continuously, including with History off. Opening a regular recording window is a
    /// fallback in the normal Studio loader, but cannot count as a successful transfer of pending edits.
    private func installTimeline(for entry: HistoryItem, edit: RecordingEdit) async throws {
        let id = entry.id
        guard studioWindows[id] == nil, openingStudio[id] == nil, !history.hasStudioProject(entry),
              preparingStudio.insert(id).inserted else { throw CocoaError(.fileWriteFileExists) }
        let release = acquireDeliveryLease?(id)
        if windows[id] == nil { windowOpened?(id) }
        finishing += 1
        defer {
            preparingStudio.remove(id)
            releaseWindowIfClosed(id)
            release?()
            finished()
        }
        guard let (duration, size) = await studioMovieDimensions(at: history.fileURL(for: entry)) else { throw CocoaError(.fileReadCorruptFile) }
        let scale = max(entry.pixelsPerPoint ?? 1, 1)
        let telemetry = StudioTelemetry(width: size.width / scale, height: size.height / scale, pixelsPerPoint: scale)
        let project = Self.timelineProject(from: edit, duration: duration, size: size)
        try await StudioProjectStorage.createTimeline(for: entry, in: history, telemetry: telemetry, project: project)
        let folder = history.studioURL(for: entry)
        do {
            let document = studioDocument(
                source: history.studioSourceURL(for: entry), telemetry: telemetry, project: project, duration: duration,
                size: size, folder: folder
            )
            await document.makeComposition()
            try Task.checkCancellation()
            guard document.composition != nil, !document.compositionFailed else { throw CocoaError(.fileReadCorruptFile) }
            try await document.flushSave()
            guard history.item(id: id)?.effectiveContentRevision == entry.effectiveContentRevision,
                  studioWindows[id] == nil, openingStudio[id] == nil else { throw CocoaError(.fileReadUnknown) }
            installStudioWindow(for: entry, document: document, hasBeenExported: false).show()
        } catch {
            // Only this handoff's new folder can be discarded; a pre-existing project was refused before staging.
            if studioWindows[id] == nil, openingStudio[id] == nil, history.item(id: id) != nil {
                try? FileManager.default.removeItem(at: folder)
            }
            throw error
        }
    }

    private func timelineHandoffFailed(_ error: any Error) {
        Log.recording.error("Opening a recording in Studio failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
        let message = String(localized: "Studio couldn’t open the recording. Try again or save your edits in the recording window.")
        notice.show(message, near: NSEvent.mouseLocation)
        VoiceOver.announce(message)
    }

    /// Builds a clean full-bleed `StudioProject` carrying over any trim, audio, or color edits from the recording window.
    private static func timelineProject(from edit: RecordingEdit, duration: Double, size: CGSize) -> StudioProject {
        var cuts: [ClosedRange<Double>] = []
        if let range = edit.timeRange {
            let start = max(0, range.start.seconds)
            let end = min(duration, range.end.seconds)
            if start > 0 { cuts.append(0...start) }
            if end < duration { cuts.append(end...duration) }
        }
        var project = StudioProject(
            background: .color(red: 0, green: 0, blue: 0),
            padding: 0,
            cornerRadius: 0,
            shadow: 0,
            zooms: [],
            cuts: cuts,
            showsKeys: false,
            automaticZooms: false,
            showsCursor: false,
            colorAdjustments: edit.adjustments
        )
        project.audio.master.isMuted = !edit.keepsAudio
        project.audio.master.volume = edit.volume
        if edit.scale < 1 {
            project.outputMaxSide = max(2, Int((max(size.width, size.height) * edit.scale).rounded()))
        }
        project.quality = switch edit.quality {
        case .high: .best
        case .medium: .standard
        case .low: .smaller
        }
        return project
    }

    @concurrent
    private nonisolated static func externalVideoDimensions(at url: URL) async -> (pixelWidth: Int, pixelHeight: Int)? {
        if CaptureMedia(recordingAt: url) == .gif {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  width.intValue > 0, height.intValue > 0 else {
                return nil
            }
            return (width.intValue, height.intValue)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await StudioVideoGeometry.displaySize(of: track) else {
            return nil
        }
        return (Int(size.width.rounded()), Int(size.height.rounded()))
    }

    /// Opens a Studio recording in the Studio window: its telemetry and project from beside it, the recording
    /// as it was made (in the project once a movie has taken its place in the history). `shows` false makes
    /// the window without showing it, for scripted checks.
    func openStudio(_ entry: HistoryItem, shows: Bool = true) async {
        await beginOpeningStudio(entry, shows: shows)?.value
    }

    func beginOpeningStudio(_ entry: HistoryItem, shows: Bool, fallback: StudioProject? = nil) -> Task<Void, Never>? {
        let id = entry.id
        if showExistingWindow(id, shows: shows) { return nil }
        if let opening = openingStudio[id] {
            if shows { openingStudio[id]?.shows = true }
            return opening.task
        }
        finishing += 1
        let task = Task {
            defer {
                openingStudio[id] = nil
                releaseWindowIfClosed(id)
                finished()
            }
            await loadStudio(entry, fallback: fallback)
            if openingStudio[id]?.shows == true {
                _ = showExistingWindow(id, shows: true)
            }
        }
        openingStudio[id] = (task, shows)
        windowOpened?(id)
        return task
    }

    private func showExistingWindow(_ id: UUID, shows: Bool) -> Bool {
        if let window = studioWindows[id] {
            if shows { window.show() }
            return true
        }
        guard let window = windows[id] else { return false }
        if shows { window.show() }
        return true
    }

    private func loadStudio(_ entry: HistoryItem, fallback: StudioProject?) async {
        guard let (folder, telemetry, saved, source) = readStudioAssets(for: entry) else { return }
        guard let (duration, size) = await studioMovieDimensions(at: source) else { return }
        guard saved != nil || fallback != nil || !history.hasStudioMovie(entry) else {
            notice.show(StudioProject.redactionDeliveryMessage, near: NSEvent.mouseLocation)
            return
        }
        let project = saved ?? fallback ?? StudioProject(zooms: AutoZoom.zooms(for: telemetry, duration: duration))
        // The movie in the history is the project's own while it was made with the project as it is: a change
        // made while the last one was being made, then closed on, isn't in it.
        let made = history.studioMovieProject(of: entry).flatMap { try? JSONDecoder().decode(StudioProject.self, from: $0) }
        // Compared as Studio opens them: the times the camera filled what was recorded are stretches by then.
        let hasBeenExported = project.canDeliverMovie(exportedProject: made)
            && made?.opened(for: telemetry, duration: duration) == project.opened(for: telemetry, duration: duration)
        let document = studioDocument(
            source: source, telemetry: telemetry, project: project, duration: duration,
            size: size, folder: folder, hasBeenExported: hasBeenExported
        )
        installStudioWindow(for: entry, document: document, hasBeenExported: hasBeenExported)
    }

    private func studioDocument(
        source: URL, telemetry: StudioTelemetry, project: StudioProject, duration: Double,
        size: CGSize, folder: URL, hasBeenExported: Bool = false
    ) -> StudioDocument {
        StudioDocument(
            source: source, telemetry: telemetry, project: project, duration: duration, recordingSize: size, folder: folder,
            hasBeenExported: hasBeenExported,
            background: { name, size in BackdropGradient(rawValue: name)?.image(width: Int(size.width), height: Int(size.height)) }
        )
    }

    private func readStudioAssets(for entry: HistoryItem) -> (folder: URL, telemetry: StudioTelemetry, saved: StudioProject?, source: URL)? {
        let folder = history.studioURL(for: entry)
        guard
            let data = try? Data(contentsOf: folder.appending(path: StudioFiles.telemetry)),
            let telemetry = try? JSONDecoder().decode(StudioTelemetry.self, from: data)
        else {
            Log.recording.error("The Studio project has no telemetry")
            guard canDeliverRecording(id: entry.id, at: history.fileURL(for: entry)) else { return nil }
            _ = makeWindow(for: entry)
            return nil
        }
        let projectURL = folder.appending(path: StudioFiles.project)
        let saved: StudioProject?
        do {
            saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: projectURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A new recording can still have its project in memory.
            saved = nil
        } catch {
            // Never overwrite unreadable editing data with a new project without redactions.
            notice.show(String(localized: "The recording couldn’t be read. It may have been moved or damaged."), near: NSEvent.mouseLocation)
            return nil
        }
        do {
            return (folder, telemetry, saved, try history.studioSource(for: entry))
        } catch {
            Log.recording.error("The Studio project has lost the recording as it was made; opening the recording window: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            guard canDeliverRecording(id: entry.id, at: history.fileURL(for: entry)) else { return nil }
            _ = makeWindow(for: entry)
            return nil
        }
    }

    private func studioMovieDimensions(at source: URL) async -> (TimeInterval, CGSize)? {
        let asset = AVURLAsset(url: source)
        guard
            let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
            let track = try? await asset.loadTracks(withMediaType: .video).first,
            let size = try? await StudioVideoGeometry.displaySize(of: track)
        else {
            // Said by the pointer, as a recording that couldn't start is: a beep alone left Edit… looking dead.
            NSSound.beep()
            notice.show(String(localized: "The recording couldn’t be read. It may have been moved or damaged."), near: NSEvent.mouseLocation)
            return nil
        }
        return (duration, size)
    }

    @discardableResult
    private func installStudioWindow(for entry: HistoryItem, document: StudioDocument, hasBeenExported: Bool) -> StudioWindowController {
        let swatches = BackdropGradient.allCases.compactMap { gradient in
            gradient.image(width: 88, height: 60).map { StudioWindowController.Swatch(name: gradient.rawValue, title: gradient.title, picture: $0) }
        }
        let id = entry.id
        let controller = StudioWindowController(
            document: document, title: (entry.fileName as NSString).deletingPathExtension, swatches: swatches,
            movie: hasBeenExported ? history.fileURL(for: entry) : nil,
            sourcePath: entry.sourcePath, appName: entry.appName,
            actions: studioActions(for: id),
            retainsInHistory: settings.historyRetention != .never
        )
        controller.currentHistoryRetention = { [settings] in settings.historyRetention != .never }
        controller.copyRecording = { [weak self] in self?.files.copyRecording(fileAt: $0) ?? false }
        controller.onExportFailed = { [weak self] in self?.studioFirstDeliveries[id] = nil }
        controller.onDiscard = { [weak self] in
            guard let self else { return }
            studioDeliveries[id]?.cancel()
            studioDisplays[id] = nil
            recoveryFinished(id)
            if let entry = history.item(id: id) { history.delete(entry) }
            onStudioDiscarded?(id)
        }
        controller.onSaved = { [weak self] destination, isCurrent in self?.onSaved?(id, destination, isCurrent) }
        controller.onClose = { [weak self] in
            self?.studioFirstDeliveries[id] = nil
            self?.studioWindows[id] = nil
            self?.releaseWindowIfClosed(id)
            MemoryRelief.returnFreedPages()
        }
        studioWindows[id] = controller
        return controller
    }

    private func studioActions(for id: UUID) -> StudioWindowController.Actions {
        .init(
            keep: { [weak self] movie, project in
                guard let self else { throw CocoaError(.userCancelled) }
                return try keepStudioMovie(movie, madeWith: project, of: id)
            },
            copy: { [weak self] url in self?.files.copy(fileAt: url) },
            save: { [weak self] url in self?.saveCopy(of: url) },
            progress: { [weak self] fraction in self?.showStudioExport(fraction) },
            prepareGIF: { [weak self] in
                guard let self, let entry = history.item(id: id),
                      let stamp = RegularFileStamp(history.fileURL(for: entry)) else { return nil }
                let upload = makeUploadPermit()
                let clipboard = files.pasteboard.changeCount
                // As large as things were on screen, as a GIF recorded is: the movie is filmed at the recording's pixels.
                let options = GIFMaker.Options(framesPerSecond: settings.recordingGIFFrameRate, scale: 1 / max(entry.pixelsPerPoint ?? 1, 1))
                return { [weak self] movie, stillReviewed, progress in
                    guard let self, RegularFileStamp(history.fileURL(for: entry)) == stamp else { throw CancellationError() }
                    try await keepGIF(of: movie, as: options, madeFrom: entry, displayID: studioDisplays[id],
                                      uploadPermit: upload, clipboard: clipboard, stillReviewed: stillReviewed, progress: progress)
                }
            }
        )
    }

    /// Keeps a movie exported from Studio in the recording's place. The first one brings the recording's
    /// card and goes to the clipboard, as a stopped recording would; later ones refresh the card.
    private func keepStudioMovie(_ movie: StudioExporter.Movie, madeWith project: StudioProject, of id: UUID) throws -> URL {
        guard let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
        // A redaction could have changed while the previous export was running.
        if let current = studioWindows[id]?.studio.project, !current.canDeliverMovie(exportedProject: project) {
            throw CocoaError(.userCancelled)
        }
        guard !project.requiresRedactionReview else { throw CocoaError(.userCancelled) }
        let delivery = studioFirstDeliveries.removeValue(forKey: id)
        let authorized = delivery?.revision == entry.effectiveContentRevision
        var first = authorized && !history.hasStudioMovie(entry)
        #if DEBUG
        // The demo's movie brings no card, and so nothing on the clipboard and no saved copy.
        if id == debugStudioDemoID { first = false }
        #endif
        let updated = try history.replaceStudioMovie(
            of: entry, withFileAt: movie.url, pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight, duration: movie.duration,
            project: try JSONEncoder().encode(project)
        )
        let releaseDelivery = first ? acquireDeliveryLease?(id) : nil
        effectNotices.dismiss(id)
        Log.recording.notice("Kept a Studio movie: \(movie.duration, format: .fixed(precision: 2), privacy: .public) s, \(movie.pixelWidth, privacy: .public)x\(movie.pixelHeight, privacy: .public), \(movie.byteCount, privacy: .public) bytes")
        if first {
            let displayID = studioDisplays[id] ?? displays.layout.pointerDisplay?.id ?? 0
            let document = studioWindows[id]?.studio
            let stamp = RegularFileStamp(history.fileURL(for: updated))
            finishing += 1
            studioDeliveries[id] = Task {
                defer {
                    studioDeliveries[id] = nil
                    releaseWindowIfClosed(id)
                    releaseDelivery?()
                    finished()
                }
                await present(updated, displayID: displayID, uploadPermit: delivery?.upload, clipboard: delivery?.clipboard) {
                    document?.project == project && document?.hasUnexportedChanges == false
                        && stamp != nil && RegularFileStamp(history.fileURL(for: updated)) == stamp
                }
            }
        } else {
            onChanged?(updated)
        }
        return history.fileURL(for: updated)
    }

    /// Whether a Studio movie is being exported after its window closed.
    var isExportingStudio: Bool {
        studioWindows.values.contains { $0.isExportingAfterClosing }
    }

    /// Stops the Studio exports running after their windows closed: the history keeps the movies it had.
    func cancelStudioExports() {
        for window in studioWindows.values where window.isExportingAfterClosing {
            window.cancelExport()
        }
        VoiceOver.announce(String(localized: "Studio export cancelled."))
    }

    /// How far along a Studio export is while its window is gone, in the menu bar; nil when it is done.
    func showStudioExport(_ fraction: Double?) {
        guard case .idle = phase else { return }
        guard let fraction else { return showStatusAfterRecording() }
        report(.exportingStudio(progress: fraction))
    }

    /// Imports a standalone `.omsstudio` project package into Capture History and opens it in Studio.
    @discardableResult
    func importStudioPackage(at packageURL: URL) async -> UUID? {
        finishing += 1
        defer { finished() }
        let staging = FileManager.default.temporaryDirectory.appending(path: "omsstudio-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        let stagedMovie = staging.appending(path: "movie.mp4")
        let stagedStudio = staging.appending(path: "studio", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            let imported = try await Self.stageStudioPackageImport(from: packageURL, movieURL: stagedMovie, studioFolder: stagedStudio)
            let asset = AVURLAsset(url: stagedMovie)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0,
                  let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw StudioPackage.PackageError.missingMovie
            }
            let size = try await StudioVideoGeometry.displaySize(of: videoTrack)
            let pixelWidth = max(2, Int(size.width.rounded()))
            let pixelHeight = max(2, Int(size.height.rounded()))
            let name = packageURL.deletingPathExtension().lastPathComponent
            try Task.checkCancellation()
            let entry = try history.add(
                movingFileAt: stagedMovie, name: name.isEmpty ? "Studio Recording" : name, kind: .recording,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: nil, duration: duration,
                pixelsPerPoint: imported.telemetry.pixelsPerPoint, movingStudioAt: stagedStudio
            )
            let releaseDelivery = acquireDeliveryLease?(entry.id)
            defer { releaseDelivery?() }
            let source: URL
            do {
                source = try history.studioSource(for: entry)
            } catch {
                history.delete(entry)
                throw error
            }
            let document = studioDocument(
                source: source, telemetry: imported.telemetry, project: imported.project,
                duration: duration, size: size, folder: history.studioURL(for: entry)
            )
            let controller = installStudioWindow(for: entry, document: document, hasBeenExported: false)
            windowOpened?(entry.id)
            onKept?(entry)
            controller.show()
            return entry.id
        } catch is CancellationError {
            return nil
        } catch {
            Log.recording.error("Importing Studio package \(packageURL.lastPathComponent, privacy: .private) failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            NSSound.beep()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "The Studio project couldn’t be opened")
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return nil
        }
    }

    @concurrent
    private nonisolated static func stageStudioPackageImport(
        from packageURL: URL, movieURL: URL, studioFolder: URL
    ) async throws -> (telemetry: StudioTelemetry, project: StudioProject) {
        try StudioPackage.importPackage(at: packageURL, toMovieURL: movieURL, studioFolder: studioFolder)
    }

    func makeWindow(for entry: HistoryItem) -> RecordingWindowController {
        let id = entry.id
        if let window = windows[id] { return window }
        let controller = RecordingWindowController(
            fileURL: history.fileURL(for: entry), title: (entry.fileName as NSString).deletingPathExtension,
            pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight, pixelsPerPoint: entry.pixelsPerPoint,
            hasOriginal: history.hasOriginal(entry),
            defaultGIFFrameRate: settings.recordingGIFFrameRate,
            sourcePath: entry.sourcePath, appName: entry.appName,
            actions: recordingActions(for: id)
        )
        controller.writeRecordingToClipboard = { [weak self] in self?.files.copyRecording(fileAt: $0) ?? false }
        controller.onSaved = { [weak self] destination, isCurrent in self?.onSaved?(id, destination, isCurrent) }
        controller.onClose = MemoryRelief.unlinkOnClose(controller) { [weak self] closing in
            guard let self, windows[id] === closing else { return }
            windows[id] = nil
            releaseWindowIfClosed(id)
        }
        windows[id] = controller
        if openingStudio[id] == nil { windowOpened?(id) }
        return controller
    }

    private func recordingActions(for id: UUID) -> RecordingWindowController.Actions {
        .init(
            keep: { [weak self] edit, progress in
                guard let self else { throw CocoaError(.userCancelled) }
                return try await keepEdit(edit, of: id, progress: progress)
            },
            revert: { [weak self] in
                guard let self, let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
                let restored = try await history.restoreRecording(of: entry)
                onChanged?(restored)
                return history.fileURL(for: restored)
            },
            makeGIF: { [weak self] edit, progress in
                guard let self else { throw CocoaError(.userCancelled) }
                try await makeGIF(of: id, edit: edit, progress: progress)
            },
            save: { [weak self] url in self?.saveCopy(of: url) },
            copy: { [weak self] url in self?.files.copy(fileAt: url) },
            openInTimelineEditor: { [weak self] _, edit in
                guard let self else { return }
                Task { await self.openRecordingInTimelineEditor(id: id, initialEdit: edit) }
            }
        )
    }

    /// Makes the recording with `edit` and keeps it in place of the recording.
    private func keepEdit(_ edit: RecordingEdit, of id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
        let probe = LatencyProbe("recording.edit")
        // Written in the recording's own container: a MOV opened from Finder stays a QuickTime movie.
        let edited = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\((entry.fileName as NSString).pathExtension)")
        do {
            try Task.checkCancellation()
            let movie = try await RecordingFinisher.export(history.fileURL(for: entry), to: edited, edits: Self.edits(edit), progress: progress)
            try Task.checkCancellation()
            let updated = try history.replaceRecording(
                of: entry, withFileAt: movie.url, pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight, duration: movie.duration
            )
            probe.end()
            Log.recording.notice("Edited a recording: \(movie.duration, format: .fixed(precision: 2), privacy: .public) s, \(movie.pixelWidth, privacy: .public)x\(movie.pixelHeight, privacy: .public), audio \(movie.hasAudio, privacy: .public), \(movie.byteCount, privacy: .public) bytes")
            onChanged?(updated)
            return history.fileURL(for: updated)
        } catch {
            try? FileManager.default.removeItem(at: edited)
            if !(error is CancellationError), !Task.isCancelled {
                Log.recording.error("Editing the recording failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            }
            throw error
        }
    }

    /// Makes a GIF of the recording with `edit` (its part and size; a GIF has no sound) and keeps it as a
    /// recording of its own, with a card. The GIF is never larger than things were on screen.
    private func makeGIF(of id: UUID, edit: RecordingEdit, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
        let onScreen = 1 / max(entry.pixelsPerPoint ?? 1, 1)
        let gifFrameRate = edit.gifOptions?.framesPerSecond ?? settings.recordingGIFFrameRate
        let gifScale = min(edit.scale, onScreen) * (edit.gifOptions?.scale ?? 1.0)
        let options = GIFMaker.Options(
            framesPerSecond: gifFrameRate, scale: gifScale, timeRange: edit.timeRange, adjustments: edit.adjustments
        )
        try await keepGIF(of: history.fileURL(for: entry), as: options, madeFrom: entry, uploadPermit: makeUploadPermit(), progress: progress)
    }

    /// Makes a GIF of `movie` with `options` and keeps it as a recording of its own beside `entry`, the recording it was
    /// made from, with a card on `displayID` (the pointer's display when nil).
    func keepGIF(
        of movie: URL, as options: GIFMaker.Options, madeFrom entry: HistoryItem, displayID: CGDirectDisplayID? = nil,
        uploadPermit: RecordingUploadPermit?, clipboard: Int? = nil, stillReviewed: (@MainActor () -> Bool)? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let clipboard = clipboard ?? files.pasteboard.changeCount
        let original = history.fileURL(for: entry)
        let hadProject = history.hasStudioProject(entry)
        let temporary = movie.standardizedFileURL != original.standardizedFileURL
        guard let originalStamp = RegularFileStamp(original), let inputStamp = RegularFileStamp(movie) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        func currentDelivery() -> Delivery? {
            guard !Task.isCancelled, let active = history.item(forFileAt: original), active.id == entry.id,
                  active.effectiveContentRevision == entry.effectiveContentRevision,
                  RegularFileStamp(original) == originalStamp, RegularFileStamp(movie) == inputStamp,
                  history.hasStudioProject(active) == hadProject, stillReviewed?() ?? !temporary else { return nil }
            return derivativeDelivery(of: active, reviewedTemporary: temporary)
        }
        guard let delivery = currentDelivery() else { throw CancellationError() }
        let destination = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gif")
        do {
            let gif = try await renderGIF(movie, destination, options, progress)
            guard currentDelivery() == delivery else { throw CancellationError() }
            // Finish all asynchronous reads before publication. No clipboard,
            // History, Save, card or upload can start on a superseded review.
            let thumbnail = await HistoryStore.thumbnail(of: gif.url, maxPixels: QuickAccessItem.thumbnailPixels) ?? Self.blankThumbnail
            guard currentDelivery() == delivery else { throw CancellationError() }
            let displayID = displayID ?? displays.layout.pointerDisplay?.id ?? 0
            let file = KeptFile(url: gif.url, pixelWidth: gif.pixelWidth, pixelHeight: gif.pixelHeight, duration: gif.duration, byteCount: gif.byteCount)
            let made = try await deliver(
                file, startedAt: entry.createdAt, appName: entry.appName, pixelsPerPoint: entry.pixelsPerPoint, displayID: displayID,
                delivery: delivery,
                uploadPermit: uploadPermit, preparedThumbnail: thumbnail, clipboard: clipboard
            )
            Log.recording.notice("Made a GIF of a recording: \(gif.frameCount, privacy: .public) frames, \(gif.pixelWidth, privacy: .public)x\(gif.pixelHeight, privacy: .public), \(gif.byteCount, privacy: .public) bytes as \(made.fileName, privacy: .private)")
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func edits(_ edit: RecordingEdit) -> RecordingFinisher.Edits {
        RecordingFinisher.Edits(
            timeRange: edit.timeRange, keepsAudio: edit.keepsAudio, scale: edit.scale, volume: edit.volume,
            quality: edit.quality, adjustments: edit.adjustments
        )
    }

    #if DEBUG
    private func addDemoRecording(_ movie: URL, extension ext: String, name: String) async throws -> (HistoryItem, TimeInterval) {
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: movie, to: copy)
        let asset = AVURLAsset(url: copy)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let size = try await StudioVideoGeometry.displaySize(of: track)
        let entry = try history.add(
            movingFileAt: copy, name: name, kind: .recording, pixelWidth: Int(size.width.rounded()), pixelHeight: Int(size.height.rounded()),
            appName: "Demo", duration: duration, pixelsPerPoint: 2
        )
        return (entry, duration)
    }

    /// Puts a copy of `movie` in the history as a recording and opens it in the recording window behind the
    /// desktop picture, nothing shown. Returns the window.
    func debugOpenDemo(movie: URL, dark: Bool) async -> NSWindow? {
        debugRemoveDemo()
        do {
            let (entry, _) = try await addDemoRecording(movie, extension: movie.pathExtension, name: "Demo Recording")
            debugDemoID = entry.id
            let controller = makeWindow(for: entry)
            controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            controller.showBehindWallpaper()
            return controller.window
        } catch {
            Log.app.error("debug.record-window could not open the demo: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Opens the demo in the recording window again, behind the desktop picture.
    func debugReopenDemo() -> NSWindow? {
        guard let id = debugDemoID, let entry = history.item(id: id) else { return nil }
        let controller = windows[id] ?? makeWindow(for: entry)
        controller.showBehindWallpaper()
        return controller.window
    }

    /// The recording window on the demo, while it is open.
    var debugDemoWindow: RecordingWindowController? {
        debugDemoID.flatMap { windows[$0] }
    }

    /// The demo's record as the history has it now.
    var debugDemoState: String {
        guard let id = debugDemoID, let entry = history.item(id: id) else { return "no demo" }
        return "\(entry.pixelWidth)x\(entry.pixelHeight), \(String(format: "%.2f", entry.duration ?? 0)) s, original kept \(history.hasOriginal(entry)), window open \(windows[id] != nil)"
    }

    /// Puts a copy of `movie` in the history as a Studio recording with `telemetry` and opens it in the Studio
    /// window behind the desktop picture, nothing shown. Returns the window.
    func debugOpenStudioDemo(movie: URL, telemetry: StudioTelemetry, dark: Bool, camera: URL? = nil) async -> NSWindow? {
        debugRemoveStudioDemo()
        do {
            let (entry, duration) = try await addDemoRecording(movie, extension: "mp4", name: "Demo Studio Recording")
            debugStudioDemoID = entry.id
            var project = StudioProject(zooms: AutoZoom.zooms(for: telemetry, duration: duration), showsCursor: settings.recordingShowsCursor)
            project.camera = telemetry.camera?.bubble ?? StudioProject.Camera()
            let saved = saveStudioProject(telemetry, project: project, camera: camera, for: entry)
            guard saved.isComplete, camera == nil || saved.savedCamera else {
                debugRemoveStudioDemo()
                throw CocoaError(.fileWriteUnknown)
            }
            await openStudio(entry, shows: false)
            guard let controller = studioWindows[entry.id] else { return nil }
            controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            controller.showBehindWallpaper()
            return controller.window
        } catch {
            Log.app.error("debug.studio-window could not open the demo: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Closes the Studio demo's window without exporting and opens the demo again, as Edit… on its card
    /// would, behind the desktop picture. Returns the window.
    func debugReopenStudioDemo(dark: Bool) async -> NSWindow? {
        guard let id = debugStudioDemoID, let entry = history.item(id: id) else { return nil }
        studioWindows[id]?.debugCloseWithoutExporting()
        studioWindows[id] = nil
        await openStudio(entry, shows: false)
        guard let controller = studioWindows[id] else { return nil }
        controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        controller.showBehindWallpaper()
        return controller.window
    }

    var debugStudioDemoWindow: StudioWindowController? {
        debugStudioDemoID.flatMap { studioWindows[$0] }
    }

    var debugStudioDemoState: String {
        guard let id = debugStudioDemoID, let entry = history.item(id: id) else { return "no demo" }
        return "\(entry.pixelWidth)x\(entry.pixelHeight), \(String(format: "%.2f", entry.duration ?? 0)) s, movie kept \(history.hasStudioMovie(entry)), source kept \(FileManager.default.fileExists(atPath: history.studioSourceURL(for: entry).path(percentEncoded: false))), window open \(studioWindows[id] != nil), preview \(studioWindows[id]?.studio.composition.map { "\(Int($0.renderer.layout.canvas.width))x\(Int($0.renderer.layout.canvas.height))" } ?? "none"), player \(studioWindows[id]?.debugPlayerState ?? "none"), frames asked \(StudioComposition.debugCompositorCounts.asked) drawn \(StudioComposition.debugCompositorCounts.drawn)"
    }

    /// Closes the Studio demo's window and removes the demo, its project too, from the history.
    func debugRemoveStudioDemo() {
        guard let id = debugStudioDemoID else { return }
        debugStudioDemoID = nil
        studioWindows[id]?.debugCloseWithoutExporting()
        studioWindows[id] = nil
        if let entry = history.item(id: id) { history.delete(entry) }
    }

    /// Closes the demo's window without keeping edits and removes the demo from the history.
    func debugRemoveDemo() {
        guard let id = debugDemoID else { return }
        debugDemoID = nil
        windows[id]?.debugDiscardAndClose()
        if let entry = history.item(id: id) { history.delete(entry) }
    }
    #endif
}
