import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSStudio
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// What becomes of a capture once it is kept (its card, its upload, its text read for the search), and what Quick Access
/// cards and Capture History do with it.
extension CompositionRoot {
    private func mayDeliver(_ item: QuickAccessItem, notify: Bool = true) -> Bool {
        item.kind != .recording || recordings.canDeliverRecording(id: item.id, at: item.fileURL, notify: notify)
    }

    private func mayDeliver(_ entry: HistoryItem, notify: Bool = true) -> Bool {
        entry.kind != .recording || recordings.canDeliverRecording(id: entry.id, at: history.fileURL(for: entry), notify: notify)
    }

    // MARK: Kept captures

    func outputProfile(for entry: HistoryItem) -> ScreenshotFiles.OutputProfile? {
        if let live = captureOutputProfiles[entry.id] { return live }
        guard let output = entry.output else { return nil }
        return .init(output: output, clipboardFormat: entry.clipboardFormat ?? settings.clipboardFormat)
    }

    func outputProfile(forID id: UUID) -> ScreenshotFiles.OutputProfile? {
        captureOutputProfiles[id] ?? history.item(id: id).flatMap { outputProfile(for: $0) }
    }

    /// Acquire before dispatching the task. A closed pin or History window
    /// must not let retention or Quit overtake a save the user already chose.
    func beginCaptureWrite(_ id: UUID? = nil) -> () -> Void {
        let done = captures.beginManualDelivery()
        let release = id.map { retention.acquireDeliveryLease($0) }
        return { release?(); done() }
    }

    func keepOutputProfile(_ profile: ScreenshotFiles.OutputProfile, for entry: HistoryItem) {
        captureOutputProfiles[entry.id] = profile
        do {
            _ = try history.setOutputProfile(profile.output, clipboardFormat: profile.clipboardFormat, of: entry)
        } catch {
            Log.history.error("Keeping a shortcut's output settings failed: \(Log.kind(of: error), privacy: .public)")
            failureNotice.show(String(localized: "The capture’s export settings couldn’t be saved for the next launch."), near: NSEvent.mouseLocation)
        }
    }

    func didCapture(_ item: QuickAccessItem, forceQuickAccess: Bool? = nil) {
        let showsCard = forceQuickAccess ?? settings.afterCapture(for: item.kind).showsQuickAccess
        if showsCard {
            if item.kind == .recording { files.prepareHandOver(item.fileURL, scale: nil) }
            quickAccess.add(item)
        } else {
            // With history off and no card, nothing else may hold on to it: a screenshot already went to the clipboard
            // as a picture, and a copy was saved to the export folder. A recording's Studio window, for one, holds it.
            retention.releaseIfUnheld(item.id)
        }
    }

    /// Settings' Upload after a capture: to the default destination, when there is one.
    func uploadKept(
        _ entry: HistoryItem, output: ScreenshotOutput? = nil, clipboardVersion: Int, whileAuthorized: @escaping @MainActor () -> Bool
    ) {
        guard uploads.canUpload, history.item(id: entry.id)?.effectiveContentRevision == entry.effectiveContentRevision else { return }
        upload(captureID: entry.id, fileURL: history.fileURL(for: entry), output: output, clipboardVersion: clipboardVersion,
               whileAuthorized: whileAuthorized)
    }

    /// Uploads a capture's picture as Settings write it: the capture itself when they leave it as it is, else a copy in
    /// the chosen format. The upload holds the capture during preparation. When a copy cannot be made nothing is sent,
    /// and the card, or the reading by the pointer, says
    /// why: the capture itself would leave without the watermark, format, or border Settings promise. `scale` is the picture's
    /// pixels per point where the history has no record of it (a project's).
    func upload(
        captureID: UUID, fileURL: URL, to destination: UUID? = nil, scale: Double? = nil,
        output overrideOutput: ScreenshotOutput? = nil, clipboardVersion: Int? = nil,
        whileAuthorized: @escaping @MainActor () -> Bool = { true }
    ) {
        guard whileAuthorized() else { return }
        let entry = history.item(forFileAt: fileURL)
        if fileURL.deletingLastPathComponent().standardizedFileURL == history.directory.standardizedFileURL,
           entry?.id != captureID {
            showSaveFailure(.converting(ImageExporter.ExportError.cannotRead), onCardOf: captureID)
            return
        }
        let original = entry ?? history.item(id: captureID)
        if let original, !mayDeliver(original) { return }
        // Even unchanged output can need a new extension. Edited imports keep their old path in history.
        guard ExportedFiles.isPicture(fileURL) else {
            uploads.upload(captureID: captureID, fileURL: fileURL, destinationID: destination,
                           clipboardVersion: clipboardVersion, whileAuthorized: whileAuthorized)
            return
        }
        let scale = original?.pixelsPerPoint ?? scale
        let effectiveOutput = overrideOutput ?? original.flatMap { outputProfile(for: $0) }?.output ?? files.output
        // The editor can hand us a separate, flattened render of a marked
        // History item. A retry must still belong to both original files.
        let primary = original.map { history.fileURL(for: $0) } ?? fileURL
        let primaryStamp = RegularFileStamp(primary)
        let inputStamp = primary == fileURL ? primaryStamp : RegularFileStamp(fileURL)
        let sourceIsCurrent: @MainActor () -> Bool = {
            guard let inputStamp, let primaryStamp, RegularFileStamp(fileURL) == inputStamp else { return false }
            return primary == fileURL || RegularFileStamp(primary) == primaryStamp
        }
        guard sourceIsCurrent() else {
            showSaveFailure(.converting(ImageExporter.ExportError.cannotRead), onCardOf: captureID)
            return
        }
        uploads.upload(captureID: captureID, destinationID: destination, clipboardVersion: clipboardVersion,
                       sourceIsCurrent: sourceIsCurrent, whileAuthorized: whileAuthorized) { [weak quickAccess] in
            try Task.checkCancellation()
            do {
                let file = try await ExportedFiles.fileOffMain(for: fileURL, pixelsPerPoint: scale, output: effectiveOutput)
                try Task.checkCancellation()
                quickAccess?.clearHandOverFailure(for: captureID)
                return file
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ExportFailure.converting(error)
            }
        }
    }

    /// An upload ended. With history off a capture lives as long as something shows it, and an upload was one
    /// of those things: let it go now unless a card (or, after a failure, the card that comes back with Retry),
    /// or the editor, still holds it.
    func uploadEnded(_ id: UUID, _ outcome: UploadCoordinator.Outcome) {
        switch outcome {
        case .finished: usageTelemetry?.record(.upload)
        case .failed: usageTelemetry?.record(.uploadFailure)
        case .cancelled: break
        }
        files.uploadEnded(id, failed: outcome == .failed, cancelled: outcome == .cancelled) {
            self.retention.acquireDeliveryLease(id)
        }
        retention.releaseIfUnheld(id)
    }

    /// Says why a copy could not be saved, or made to be dragged out, shared, or uploaded: on the capture's card when
    /// `captureID` has one on screen, which holds it from closing by itself, else in the reading by the pointer (from the
    /// editor, a pin, History, or after a capture with Quick Access off). Either way VoiceOver hears it.
    func showSaveFailure(_ failure: ExportFailure, onCardOf captureID: UUID?) {
        usageTelemetry?.record(.exportFailure)
        if let captureID, quickAccess.showFailure(failure, for: captureID) { return }
        failureNotice.show(failure.summary, near: NSEvent.mouseLocation)
    }

    /// A card's Save or Save As outcome, its failure counted in usage data as `showSaveFailure` counts the others; the card
    /// says why itself.
    private func countingFailure(_ outcome: SaveOutcome) -> SaveOutcome {
        if outcome.failure != nil { usageTelemetry?.record(.exportFailure) }
        return outcome
    }

    /// Where a copy saved from a window went, nil when it was not saved; a failure is said by the pointer first.
    func savedOrSaidWhy(_ outcome: SaveOutcome) -> URL? {
        if let failure = outcome.failure { showSaveFailure(failure, onCardOf: nil) }
        return outcome.url
    }

    /// What is to be handed over from a window or a pin, nil when it could not be made; then why is said by the pointer
    /// first, and nothing goes.
    func handedOverOrSaidWhy<Value>(_ result: Result<Value, ExportFailure>) -> Value? {
        switch result {
        case .success(let value): return value
        case .failure(let failure):
            showSaveFailure(failure, onCardOf: nil)
            return nil
        }
    }

    /// Whether Settings give the capture a card: the choice for screenshots, or for recordings.
    func showsQuickAccess(forCaptureWith id: UUID) -> Bool {
        settings.afterCapture(for: history.item(id: id)?.kind ?? .screenshot).showsQuickAccess
    }

    /// Has the text read in captures new to the history or with a new picture: now while the History window
    /// is open, else in a moment; not with history off, where they leave the history with their card.
    func readTextSoon(_ entry: HistoryItem) {
        guard settings.historyRetention != .never else { return }
        textReader.enqueue(entry, immediately: historyWindow != nil)
    }

    /// A capture's picture changed in the editor, or was turned, flipped, or scaled on its card: its card and
    /// its History thumbnail follow. `savedCopyIsStale`: the copy saved from the card is of the picture as it was,
    /// so the card offers Save again.
    func pictureChanged(_ entry: HistoryItem, data: Data, savedCopyIsStale: Bool = false) {
        uploads.captureChanged(entry.id)
        let previous = pictureUpdates
        let originatingPin = originatingPins[entry.id]
        let thumbnail = quickAccess.pictureChanged(entry, savedCopyIsStale: savedCopyIsStale) {
            await previous?.value
            guard !Task.isCancelled else { return nil }
            return await HistoryStore.cardThumbnail(of: data, maxPixels: QuickAccessItem.thumbnailPixels)
        }
        // One after another: a big picture's thumbnail takes longer than a small one's, and an earlier change's
        // must not come in over a later one's.
        pictureUpdates = Task {
            await previous?.value
            if quickAccess.item(entry.id) != nil {
                // Its card hands over the new picture when dragged: converted meanwhile, off the main actor.
                files.prepareHandOver(history.fileURL(for: entry), scale: entry.pixelsPerPoint, output: outputProfile(for: entry)?.output)
            }
            await thumbnail?.value
            if originatingPin != nil || pins.contains(captureID: entry.id) {
                let fallback = scale(of: entry, orElse: 2)
                if let loaded = await Self.loadImage(data, fallbackScale: fallback) {
                    pins.update(captureID: entry.id, image: loaded.image, scale: loaded.scale)
                    if let originatingPin { pins.update(pinID: originatingPin, image: loaded.image, scale: loaded.scale) }
                }
            }
            historyWindow?.reload(changed: [entry.id])
            readTextSoon(entry)
        }
    }

    /// Opens an exported handover copy in the default external app so edits in apps like Preview never modify
    /// or corrupt OhMyShot's lossless History original or its editable annotations.
    private func openInExternalApp(_ entry: HistoryItem, scale: Double?) {
        guard mayDeliver(entry) else { return }
        let release = retention.acquireDeliveryLease(entry.id)
        Task {
            defer { release() }
            do {
                try await files.openExternalCopy(of: entry, scale: scale) { copy in
                    guard self.mayDeliver(entry) else { throw CancellationError() }
                    guard NSWorkspace.shared.open(copy) else { throw CocoaError(.fileReadUnknown) }
                }
                quickAccess.clearHandOverFailure(for: entry.id)
            } catch is CancellationError {
                return
            } catch {
                Log.capture.error("Opening an external copy of \(entry.fileName, privacy: .private) failed: \(Log.kind(of: error), privacy: .public)")
                showSaveFailure(.converting(error), onCardOf: entry.id)
            }
        }
    }

    private func captureForCard(_ item: QuickAccessItem) -> HistoryItem? {
        guard let entry = history.item(forFileAt: item.fileURL), entry.id == item.id else { return nil }
        return entry
    }

    private func picturesForCards(_ items: [QuickAccessItem]) -> [HistoryItem]? {
        let pictures = items.filter { $0.kind == .screenshot }
        let entries = pictures.compactMap { captureForCard($0) }
        guard entries.count >= 2, entries.count == pictures.count else { return nil }
        return entries
    }

    // MARK: Card and History actions

    private func continueRecording(from item: QuickAccessItem) {
        // Do not route a card through the Record Screen toggle: a second click must never stop an unrelated take.
        guard !recordings.isRecording, !recordings.isCountingDown, !overlay.isActive,
              captures.preparingRequestID == nil, !scrolling.isCapturing, !captures.isSelfTimerRunning else {
            failureNotice.show(String(localized: "Finish the current capture before continuing this recording."), near: NSEvent.mouseLocation)
            return
        }
        guard let source = recordings.continuationSource(for: item) else { return }
        permissions.refresh([.screenRecording])
        guard permissions.status(of: .screenRecording) == .granted else { return showOnboarding() }
        statusItem?.dismissLauncher()
        recordings.recordScreen(continuing: source)
    }

    func makeQuickAccessActions() -> QuickAccessController.Actions {
        func removeCard(immediately: Bool) -> (QuickAccessItem) throws -> Void {
            { [weak self] item in
                guard let self else { throw CocoaError(.fileNoSuchFile) }
                try trashQuickAccessCard(item, immediately: immediately)
            }
        }
        var actions = QuickAccessController.Actions(
            copy: { [weak self] item in
                guard let self, mayDeliver(item) else { return false }
                return await files.copyToClipboard(fileAt: item.fileURL, expectedID: item.id)
            },
            save: { [weak self] item, asks in
                guard let self, mayDeliver(item) else { return .cancelled }
                guard let entry = captureForCard(item) else {
                    return countingFailure(.failed(.saving(CocoaError(.fileReadNoSuchFile), into: nil)))
                }
                return countingFailure(await files.saveCapture(entry, asks: asks))
            },
            saveAs: { [weak self] item in
                guard let self else { return .cancelled }
                guard let entry = captureForCard(item) else {
                    return countingFailure(.failed(.saving(CocoaError(.fileReadNoSuchFile), into: nil)))
                }
                return countingFailure(await files.saveCaptureAs(entry) { self.mayDeliver(entry) })
            },
            open: { [weak self] item in
                guard let self, let entry = captureForCard(item) else { return }
                let pixelScale = entry.pixelsPerPoint ?? displays.layout.display(id: item.displayID).map { Double($0.pixelsPerPoint) }
                openInExternalApp(entry, scale: pixelScale)
            },
            annotate: { [weak self] item in
                guard let self, let entry = history.item(id: item.id) else { return }
                // A recording opens in the recording window.
                guard item.kind == .screenshot else { return recordings.open(entry) }
                annotate(entry, displayID: item.displayID)
            },
            reveal: { [weak self] item in
                guard let self, mayDeliver(item) else { return }
                if let saved = item.validatedSavedURL {
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                } else if item.savedURL != nil {
                    // A stale Show in Finder request must not reveal the internal History file
                    // or write a new copy behind the user's back.
                    failureNotice.show(String(localized: "The saved copy moved or changed. Use Save As to choose a new location."), near: NSEvent.mouseLocation)
                } else if captureForCard(item) != nil {
                    NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                }
            },
            recognizeText: { [weak self] item in
                guard let self, item.kind == .screenshot else { return }
                let scale = scale(of: item, orElse: 1)
                Task { await self.textCapture.openPanel(forFileAt: item.fileURL, fallbackScale: scale) }
            },
            pin: { [weak self] item in
                guard let self, item.kind == .screenshot else { return false }
                guard let loaded = await Self.loadImage(item.fileURL, fallbackScale: scale(of: item, orElse: 2)) else {
                    failureNotice.show(String(localized: "Couldn’t read the picture to pin it."), near: NSEvent.mouseLocation)
                    return false
                }
                let profile = outputProfile(forID: item.id)
                pins.pin(loaded.image, scale: loaded.scale, origin: .capture(item.id), output: profile?.output, clipboardFormat: profile?.clipboardFormat)
                return true
            },
            moveToTrash: removeCard(immediately: false),
            // With history off, a capture lives only as long as something holds it: its card, its editor or window, an
            // upload, the clipboard. The card is already out of the stack when this is called.
            closed: { [weak self] item in self?.retention.releaseIfUnheld(item.id) }
        )
        actions.deleteImmediately = removeCard(immediately: true)
        actions.undo = captureUndo
        actions.didSave = { [weak self] url in self?.files.recovery.showSaved(url) }
        actions.didSaveBatch = { [weak self] urls, count in self?.files.recovery.showSaved(urls, attempted: count) }
        actions.hasRecordingDraft = { [weak self] in self?.recordings.hasRecoveryDraft($0) == true }
        actions.removeChecked = { [weak self] item, immediately, primary in
            guard let self else { throw CocoaError(.fileNoSuchFile) }
            try trashQuickAccessCard(item, immediately: immediately, expectedPrimary: primary)
        }
        actions.canPreview = { [weak self] item in self?.mayDeliver(item) ?? false }
        actions.continueRecording = { [weak self] item in self?.continueRecording(from: item) }
        configureQuickAccessExports(&actions)
        actions.preferences = { [weak self] in self?.settings.quickAccessPreferences ?? QuickAccessPreferences() }
        actions.keepsHistory = { [weak self] in (self?.settings.historyRetention ?? .never) != .never }
        actions.resizeCards = { [weak self] size in self?.settings.quickAccessSize = size }
        actions.placeCards = { [weak self] corner, offset in
            self?.settings.quickAccessCorner = corner
            self?.settings.quickAccessOffset = offset
        }
        actions.pictureChangeOffer = { [weak self] item in self?.pictureChanges.offer(for: item) ?? .unsupported }
        actions.changePicture = { [weak self] item, change in self?.pictureChanges.apply(change, to: item) }
        actions.isBeingEdited = { [weak self] item in self?.isBeingEdited(item.id) ?? false }
        actions.combineIntoCollage = { [weak self] items in
            guard let self, let entries = picturesForCards(items) else { return }
            combineIntoCollage(entries)
        }
        actions.exportAsPDF = { [weak self] items in
            guard let self, let entries = picturesForCards(items) else { return }
            exportPDF(entries)
        }
        actions.translate = { [weak self] item in
            guard let self, item.kind == .screenshot else { return }
            let scale = scale(of: item, orElse: 1)
            Task { await self.textCapture.openPanel(forFileAt: item.fileURL, fallbackScale: scale, source: item.fileURL.lastPathComponent, translating: true) }
        }
        actions.sharing = makeSharingActions()
        return actions
    }

    private func configureQuickAccessExports(_ actions: inout QuickAccessController.Actions) {
        actions.print = { [weak self] item in
            guard let self, item.kind == .screenshot else { return false }
            guard let loaded = await Self.loadImage(item.fileURL, fallbackScale: scale(of: item, orElse: 2)) else {
                failureNotice.show(String(localized: "Couldn’t read the picture to print it."), near: NSEvent.mouseLocation)
                return false
            }
            return await ImagePrinter.printAndWait(
                loaded.image, pixelsPerPoint: loaded.scale, title: item.fileURL.deletingPathExtension().lastPathComponent
            )
        }
        actions.copyText = { [weak self] item in
            guard let self, item.kind == .screenshot else { return .noText }
            return await textCopier.copyText(ofPictureAt: item.fileURL)
        }
        actions.fileToHandOver = { [weak self] item in self?.handOverFile(for: item) ?? .failure(.converting(CocoaError(.fileReadUnknown))) }
        actions.codes = { [weak self] item in
            guard let self, settings.showsCodesInSelection, item.kind == .screenshot,
                  let loaded = await Self.loadImage(item.fileURL) else { return [] }
            let codes = (try? await VisionPipeline.selectionCodes(in: loaded.image)) ?? []
            return codes.map { FoundCode(payload: $0.payload, isMatrix: $0.kind.isMatrix, box: $0.box) }
        }
    }

    private func trashQuickAccessCard(_ item: QuickAccessItem, immediately: Bool, expectedPrimary: RegularFileStamp? = nil) throws {
        guard let entry = captureForCard(item) else { throw CocoaError(.fileNoSuchFile) }
        guard entry.effectiveContentRevision == item.contentRevision else { throw CocoaError(.fileWriteFileExists) }
        try trashCapture(entry, immediately: immediately, expectedPrimary: expectedPrimary)
        // Only the card's own unchanged copy follows the capture. Copies saved elsewhere stay in place.
        if let saved = item.validatedOwnSavedURL {
            do {
                try removeCaptureFile(saved, immediately: immediately)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // The user already removed the copy.
            } catch {
                NSApp.presentError(error)
            }
        }
        historyWindow?.reload()
    }

    private func trashCapture(_ entry: HistoryItem, immediately: Bool, expectedPrimary: RegularFileStamp? = nil) throws {
        guard !isBeingEdited(entry.id) else { throw CocoaError(.userCancelled) }
        let url = history.fileURL(for: entry)
        guard let current = history.item(forFileAt: url), current.id == entry.id else { throw CocoaError(.fileNoSuchFile) }
        guard current.effectiveContentRevision == entry.effectiveContentRevision else { throw CocoaError(.fileWriteFileExists) }
        var partialFailure: (any Error)?
        var removedPrimary = false
        do {
            try history.moveToTrash(entry, expectedPrimary: expectedPrimary) { file in
                try removeCaptureFile(file, immediately: immediately)
                if file == url { removedPrimary = true }
            }
        } catch {
            // An absent primary may have been moved by the user during Undo. Only a removal we
            // actually performed can authorize discarding the card's own saved export as well.
            guard removedPrimary, !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw error }
            partialFailure = error
        }
        captureOutputProfiles[entry.id] = nil
        uploads.cancel(captureID: entry.id)
        uploads.captureRemoved(entry.id)
        retention.sweepWallpaperPictures()
        if let partialFailure { NSApp.presentError(partialFailure) }
    }

    /// The user can change Settings while deletion is waiting for Undo.
    private func removeCaptureFile(_ url: URL, immediately: Bool) throws {
        if immediately {
            try FileManager.default.removeItem(at: url)
        } else {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    private func isBeingEdited(_ id: UUID) -> Bool {
        annotations.openCaptureIDs.contains(id) || recordings.openCaptureIDs.contains(id)
    }

    private func handOverFile(for item: QuickAccessItem) -> Result<URL, ExportFailure> {
        guard let entry = captureForCard(item), entry.kind == item.kind else {
            return .failure(.converting(CocoaError(.fileReadUnknown)))
        }
        guard mayDeliver(entry, notify: false) else {
            let message = StudioProject.redactionDeliveryMessage
            return .failure(ExportFailure(step: .converting, cause: .other, summary: message, detail: message))
        }
        return files.fileToHandOver(item.fileURL, expected: entry)
    }

    /// What cards offer for uploading. Every closure asks the destinations when it is called, so a destination
    /// added or removed in Settings shows in the next menu that opens.
    private func makeSharingActions() -> QuickAccessController.Actions.Sharing {
        var sharing = QuickAccessController.Actions.Sharing()
        sharing.menu = { [weak self] in self?.uploads.destinations.menu ?? .hidden }
        sharing.upload = { [weak self] item, destination in self?.upload(captureID: item.id, fileURL: item.fileURL, to: destination) }
        sharing.cancel = { [weak self] item in self?.uploads.cancel(captureID: item.id) }
        sharing.retry = { [weak self] item in self?.uploads.retry(captureID: item.id) }
        sharing.copyLink = { [weak self] item in self?.uploads.copyLink(captureID: item.id) }
        sharing.hasLink = { [weak self] item in self?.uploads.hasLink(item.id) ?? false }
        sharing.offersCurrentVersion = { [weak self] item in self?.uploads.offersCurrentVersion(item.id) ?? false }
        sharing.canDeleteFromStorage = { [weak self] item in self?.uploads.canDeleteFromStorage(item.id) ?? false }
        sharing.deleteFromStorage = { [weak self] item in self?.uploads.deleteFromStorage(captureID: item.id) }
        sharing.current = { [weak self] item in self?.uploads.cardState(item.id) }
        sharing.canRetry = { [weak self] item in self?.uploads.canRetry(item.id) ?? false }
        return sharing
    }

    /// Shows the copy that was saved, where there is one, rather than Capture History's own file.
    private func showInFinder(_ entry: HistoryItem) {
        guard mayDeliver(entry) else { return }
        let saved = history.item(id: entry.id)?.currentSavedURL(in: settings.exportDirectory)
        NSWorkspace.shared.activateFileViewerSelecting([saved ?? history.fileURL(for: entry)])
    }

    func makeHistoryWindow() -> HistoryWindowController {
        func removeEntry(immediately: Bool) -> (HistoryItem) throws -> Void {
            { [weak self] entry in
                guard let self else { throw CocoaError(.fileNoSuchFile) }
                try trashCapture(entry, immediately: immediately)
                quickAccess.remove(entry.id)
            }
        }
        let saveBatch = HistorySaveBatch()
        var historyActions = HistoryActions(
            restore: { [weak self] entry in Task { await self?.restore(entry) } },
            copy: { [weak self] entry in
                guard let self, mayDeliver(entry) else { return }
                files.copy(fileAt: history.fileURL(for: entry))
            },
            save: { [weak self] entry in
                guard let self else { return }
                saveBatch.enqueue(entry, in: history, release: beginCaptureWrite(entry.id)) { [weak self] batch in
                    guard let self, batch.allSatisfy({ mayDeliver($0.entry) }) else { return }
                    let asks = batch.count == 1
                    var exports = [HistorySaveBatch.Export]()
                    for input in batch {
                        let item = input.entry
                        guard input.isCurrent(in: history) else {
                            showSaveFailure(.converting(HistoryImageBatch.Failure.changed), onCardOf: item.id)
                            continue
                        }
                        guard mayDeliver(item) else { break }
                        if let url = savedOrSaidWhy(await files.saveCapture(item, asks: asks)),
                           let saved = HistorySaveBatch.Export(url) {
                            // The capture's card shows it saved, and no longer says a copy couldn't be: closing by itself
                            // saves no other. It is not the card's own copy, which the card's Move to Trash takes.
                            quickAccess.markSaved(item.id, at: url, isCurrent: input.isCurrent(in: history))
                            exports.append(saved)
                        }
                    }
                    let urls = exports.compactMap(\.validatedURL)
                    if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                }
            },
            open: { [weak self] entry in self?.openInExternalApp(entry, scale: entry.pixelsPerPoint) },
            annotate: { [weak self] entry in
                guard let self else { return }
                guard entry.kind == .screenshot else { return recordings.open(entry) }
                annotate(entry, displayID: quickAccess.item(entry.id)?.displayID)
            },
            reveal: { [weak self] entry in
                self?.showInFinder(entry)
            },
            recognizeText: { [weak self] entry in
                guard let self else { return }
                let scale = scale(of: entry, orElse: 1)
                Task { await self.textCapture.openPanel(forFileAt: self.history.fileURL(for: entry), fallbackScale: scale) }
            },
            pin: { [weak self] entry in
                guard let self else { return }
                pin(fileAt: history.fileURL(for: entry), origin: .capture(entry.id), fallbackScale: scale(of: entry, orElse: 2))
            },
            moveToTrash: removeEntry(immediately: false)
        )
        historyActions.deleteImmediately = removeEntry(immediately: true)
        historyActions.undo = captureUndo
        historyActions.removeChecked = { [weak self] entry, immediately, primary in
            guard let self else { throw CocoaError(.fileNoSuchFile) }
            try trashCapture(entry, immediately: immediately, expectedPrimary: primary)
            quickAccess.remove(entry.id)
        }
        historyActions.canPreview = { [weak self] entry, notify in self?.mayDeliver(entry, notify: notify) ?? false }
        historyActions.isBeingEdited = { [weak self] entry in self?.isBeingEdited(entry.id) ?? false }
        historyActions.copyText = { [weak self] entry in
            guard let self, entry.kind == .screenshot else { return .noText }
            return await textCopier.copyText(ofPictureAt: history.fileURL(for: entry))
        }
        historyActions.translate = { [weak self] entry in
            guard let self, entry.kind == .screenshot else { return }
            let scale = scale(of: entry, orElse: 1)
            Task {
                await self.textCapture.openPanel(
                    forFileAt: self.history.fileURL(for: entry),
                    fallbackScale: scale,
                    source: entry.appName ?? entry.fileName,
                    translating: true
                )
            }
        }
        historyActions.saveAs = { [weak self] entry in
            guard let self else { return }
            let input = HistorySaveBatch.Input(entry, in: history)
            let done = beginCaptureWrite(entry.id)
            Task {
                defer { done() }
                guard input.isCurrent(in: history) else {
                    showSaveFailure(.converting(HistoryImageBatch.Failure.changed), onCardOf: entry.id)
                    return
                }
                if let url = savedOrSaidWhy(await files.saveCaptureAs(entry) { self.mayDeliver(entry) }),
                   let saved = HistorySaveBatch.Export(url) {
                    quickAccess.markSaved(entry.id, at: url, isCurrent: input.isCurrent(in: history))
                    if let current = saved.validatedURL { NSWorkspace.shared.activateFileViewerSelecting([current]) }
                }
            }
        }
        historyActions.print = { [weak self] entry, window in
            guard let self, entry.kind == .screenshot else { return }
            printPicture(fileAt: history.fileURL(for: entry), fallbackScale: scale(of: entry, orElse: 2), from: window)
        }
        historyActions.copyCombinedText = { [weak self] entries, window in self?.copyCombinedText(entries, window: window) }
        historyActions.compareScreenshots = { [weak self] entries in self?.compareScreenshots(entries) }
        historyActions.combine = { [weak self] entries in self?.combineIntoCollage(entries) }
        historyActions.exportPDF = { [weak self] entries, _ in self?.exportPDF(entries) }
        historyActions.sharing.menu = { [weak self] in self?.uploads.destinations.menu ?? .hidden }
        historyActions.sharing.uploadCenter = uploads.center
        historyActions.sharing.current = { [weak self] entry in self?.uploads.cardState(entry.id) }
        historyActions.sharing.canRetry = { [weak self] entry in self?.uploads.canRetry(entry.id) ?? false }
        historyActions.sharing.retry = { [weak self] entry in self?.uploads.retry(captureID: entry.id) }
        historyActions.sharing.upload = { [weak self] entry, destination in
            guard let self else { return }
            upload(captureID: entry.id, fileURL: history.fileURL(for: entry), to: destination)
        }
        historyActions.fileToHandOver = { [weak self] entry in
            guard let self, mayDeliver(entry) else { return nil }
            return handedOverOrSaidWhy(files.fileToHandOver(history.fileURL(for: entry), expected: entry))
        }
        historyActions.filesToHandOver = { [weak self] entries in
            guard let self, entries.allSatisfy({ mayDeliver($0) }) else { return nil }
            let copies = await files.filesToHandOver(entries)
            guard entries.allSatisfy({ mayDeliver($0) }) else { return nil }
            return handedOverOrSaidWhy(copies)
        }
        // Each in the format Settings choose, as one dragged out would be; none when one of them cannot be.
        historyActions.copyAsync = { [weak self] entry in
            guard let self, mayDeliver(entry) else { return false }
            return await files.copyToClipboard(fileAt: history.fileURL(for: entry), expectedID: entry.id)
        }
        let copyFiles: ([HistoryItem]) async -> Bool = { [weak self] entries in
            guard let self, entries.allSatisfy({ mayDeliver($0) }) else { return false }
            let copied = await files.copyFilesToClipboard(entries) { entries.allSatisfy { self.mayDeliver($0) } }
            return handedOverOrSaidWhy(copied) ?? false
        }
        historyActions.copyFiles = { entries in Task { _ = await copyFiles(entries) } }
        historyActions.copyFilesAsync = copyFiles
        historyActions.sharing.isUploading = { [weak self] entry in self?.uploads.isUploading(entry.id) ?? false }
        historyActions.sharing.cancel = { [weak self] entry in self?.uploads.cancel(captureID: entry.id) }
        historyActions.sharing.hasLink = { [weak self] entry in self?.uploads.hasLink(entry.id) ?? false }
        historyActions.sharing.offersCurrentVersion = { [weak self] entry in self?.uploads.offersCurrentVersion(entry.id) ?? false }
        historyActions.sharing.copyLink = { [weak self] entry in self?.uploads.copyLink(captureID: entry.id) }
        historyActions.sharing.canDeleteFromStorage = { [weak self] entry in self?.uploads.canDeleteFromStorage(entry.id) ?? false }
        historyActions.sharing.deleteFromStorage = { [weak self] entry in self?.uploads.deleteFromStorage(captureID: entry.id) }
        let controller = HistoryWindowController(
            store: history, settings: settings, actions: historyActions, textReader: textReader,
            retentionPreview: { [weak self] in await self?.retention.preview(for: $0) }
        )
        controller.onClose = MemoryRelief.unlinkOnClose(controller) { [weak self] closing in
            if self?.historyWindow === closing { self?.historyWindow = nil }
        }
        return controller
    }

    /// A recording was edited or put back as it was made: its card shows it as it is now.
    func recordingChanged(_ entry: HistoryItem) {
        uploads.captureChanged(entry.id)
        historyWindow?.reload(changed: [entry.id])
        let url = history.fileURL(for: entry)
        quickAccess.pictureChanged(entry, savedCopyIsStale: true) {
            await HistoryStore.cardThumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels)
        }
    }

    /// Brings a history item back as a Quick Access card. A capture of an area brings its area back too, as the one
    /// Capture Previous Area and the overlay's L take next, while its display is still where it was.
    func restore(_ entry: HistoryItem) async {
        quickAccess.restore(entry, on: displays.layout.pointerDisplay?.id ?? 0)
        if let area = entry.area?.area(in: displays.layout) { captures.noteLastArea(area) }
    }

    func quickAccessItem(for entry: HistoryItem) async -> QuickAccessItem? {
        let url = history.fileURL(for: entry)
        guard let thumbnail = await HistoryStore.cardThumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels) else { return nil }
        return QuickAccessItem(entry, fileURL: url, thumbnail: thumbnail, displayID: displays.layout.pointerDisplay?.id ?? 0)
    }

    /// A card's capture's pixels per point, for a file that says nothing of its resolution: as the history records it, else
    /// its display's (captures are saved without a resolution, so the scale is their display's, unless it was scaled to one
    /// pixel per point); `fallback` once that display is gone.
    private func scale(of item: QuickAccessItem, orElse fallback: CGFloat) -> CGFloat {
        history.item(id: item.id)?.pixelsPerPoint.map { CGFloat($0) } ?? displays.layout.display(id: item.displayID)?.pixelsPerPoint ?? fallback
    }

    /// A history capture's pixels per point, for a file that says nothing of its resolution: as the history records it,
    /// else the sharpest display's (the display a capture came from is not recorded; most captures come from the
    /// sharpest); `fallback` with no display.
    private func scale(of entry: HistoryItem, orElse fallback: CGFloat) -> CGFloat {
        entry.pixelsPerPoint.map { CGFloat($0) } ?? displays.layout.sharpestPixelsPerPoint ?? fallback
    }
}

/// Coalesces synchronous Save calls from Capture History (such as Save N Captures or ⌘S on a multi-selection) so
/// batch saves run sequentially without popping up N filename prompts or N Finder windows.
final class HistorySaveBatch {
    struct Input {
        let entry: HistoryItem
        private let stamp: RegularFileStamp?

        init(_ entry: HistoryItem, in history: HistoryStore) {
            self.entry = entry
            stamp = RegularFileStamp(history.fileURL(for: entry))
        }

        func isCurrent(in history: HistoryStore) -> Bool {
            let url = history.fileURL(for: entry)
            guard let stamp, stamp == RegularFileStamp(url), let current = history.item(forFileAt: url) else { return false }
            return current.id == entry.id && current.effectiveContentRevision == entry.effectiveContentRevision
        }
    }

    struct Export {
        let url: URL
        private let stamp: RegularFileStamp
        init?(_ url: URL) {
            guard let stamp = RegularFileStamp(url) else { return nil }
            self.url = url
            self.stamp = stamp
        }
        var validatedURL: URL? { RegularFileStamp(url) == stamp ? url : nil }
    }

    private var pending: [(input: Input, release: () -> Void)] = []
    private var flushTask: Task<Void, Never>?

    func enqueue(_ entry: HistoryItem, in history: HistoryStore, release: @escaping () -> Void,
                 perform: @escaping ([Input]) async -> Void) {
        pending.append((Input(entry, in: history), release))
        guard flushTask == nil else { return }
        flushTask = Task {
            await Task.yield()
            let batch = pending
            pending.removeAll()
            flushTask = nil
            defer { for saved in batch { saved.release() } }
            await perform(batch.map(\.input))
        }
    }
}
