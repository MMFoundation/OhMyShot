import AppKit
import Foundation
import ImageIO
import OMSCore
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// Every way a screenshot leaves the app as a file or as a picture on the clipboard, written as Settings say
/// (`ScreenshotOutput`) and named from the file name pattern; and a recording, which leaves as its own file. One for the
/// whole app, made by the composition root.
///
/// The history keeps each capture as a lossless PNG as it was taken, and this converts a copy when one is wanted:
/// saved to the export folder, saved with Save As, dragged out, uploaded, handed to a shortcut, copied.
final class ScreenshotFiles {
    private let settings: SettingsStore
    private let history: HistoryStore
    private let captureProfile: (HistoryItem) -> OutputProfile?
    /// When converted copies too old to want were last cleared: at launch, then about hourly while copies are made.
    private var lastSweep = Date.now
    /// A recording's file in the history was just put on the clipboard, which refers to the file and holds nothing else.
    var recordingCopied: ((UUID) -> Void)?
    /// A picture could not be made for the clipboard, which stays as it was: said by the pointer, where a beep said nothing.
    var copyFailed: (() -> Void)?
    /// The file was published, but History cannot point to it on the next Show in Finder.
    var savedLocationFailed: ((URL) -> Void)?
    lazy var recovery = ScreenshotRecovery(files: self)
    var willUploadCapture: ((UUID, Bool) -> Void)?
    var hasLocalResult: ((UUID) -> Bool)?
    var holdUnsavedCard: ((_ id: UUID, _ copyFailed: Bool) -> Void)?
    var uploadStarted: ((UUID) -> Bool)?
    private struct SoleUpload {
        let item: HistoryItem
        let hasRecoverableDraft: () -> Bool
        let finish: (_ needsRecovery: Bool) -> Void
    }
    private var uploadOnly: [UUID: SoleUpload] = [:]
    // A cancelled transfer may still be the only owner of a capture. Keep its file
    // through the final quit decision, including a failed Quit & Reopen.
    private var approvedUploadCancellations: [UUID: UUID] = [:]
    private var cancelledAtQuit: [UUID: () -> Void] = [:]

    /// Reserving the rendered bytes and moving them to the notice share one memory budget.
    func watchSoleUpload(_ item: HistoryItem, png: Data, profile: OutputProfile) async {
        let scale = item.pixelsPerPoint ?? 1
        if recovery.reserveUpload(item.id, png: png, scale: scale, profile: profile) {
            uploadOnly[item.id] = SoleUpload(item: item, hasRecoverableDraft: { false }) { [weak self] recover in
                self?.recovery.resolveUpload(item.id, recover: recover)
            }
        } else {
            await recovery.offer(png: png, scale: scale, profile: profile, problem: .uploadPending)
        }
    }

    /// A replay clip has no raw draft. For a normal recording the original
    /// draft can survive Quit, even if the upload never gets a response.
    func watchRecordingUpload(
        _ item: HistoryItem, hasRecoverableDraft: @escaping () -> Bool, finish: @escaping (Bool) -> Void
    ) {
        uploadOnly[item.id] = SoleUpload(item: item, hasRecoverableDraft: hasRecoverableDraft, finish: finish)
    }

    private func wouldLose(_ entry: HistoryItem) -> Bool {
        guard settings.historyRetention == .never else { return false }
        // A missing working image can still be restored from the reserved PNG.
        // An explicit deletion or a revision change supersedes the old result.
        guard let current = history.item(fileName: entry.fileName), current.id == entry.id,
              current.effectiveContentRevision == entry.effectiveContentRevision else { return false }
        return entry.kind == .recording || hasLocalResult?(entry.id) != true
    }

    private var soleUploadRevisions: [UUID: UUID] {
        uploadOnly.compactMapValues { pending in
            guard wouldLose(pending.item), !pending.hasRecoverableDraft() else { return nil }
            return pending.item.effectiveContentRevision
        }
    }

    func confirmStoppingSoleUploads(_ confirm: () -> Bool) -> Bool {
        let snapshot = soleUploadRevisions
        guard snapshot.isEmpty || (confirm() && snapshot == soleUploadRevisions) else { return false }
        approvedUploadCancellations = snapshot
        return true
    }

    var hasUnreviewedSoleUpload: Bool {
        soleUploadRevisions.contains { approvedUploadCancellations[$0.key] != $0.value }
    }

    func finishUploadShutdown(quitting: Bool) {
        let interrupted = cancelledAtQuit
        cancelledAtQuit = [:]
        approvedUploadCancellations = [:]
        for (id, release) in interrupted {
            finishSoleUpload(id, failed: !quitting)
            release()
        }
    }

    func uploadEnded(_ id: UUID, failed: Bool, cancelled: Bool = false, acquireLease: () -> () -> Void) {
        if (failed || cancelled), let pending = uploadOnly[id], approvedUploadCancellations[id] == pending.item.effectiveContentRevision {
            if cancelledAtQuit[id] == nil { cancelledAtQuit[id] = acquireLease() }
            return
        }
        finishSoleUpload(id, failed: failed || cancelled)
    }

    private func finishSoleUpload(_ id: UUID, failed: Bool) {
        guard let pending = uploadOnly.removeValue(forKey: id) else { return }
        pending.finish(failed && wouldLose(pending.item))
    }

    /// Integration checks use a private pasteboard without disturbing the system clipboard.
    lazy var pasteboard = NSPasteboard.general
    var chooseFileName = FileNamePrompt.ask(offering:fileExtension:folder:)
    var choosePictureDestination = SavePanel.askForPicture
    var chooseRecordingDestination = SavePanel.ask
    var encodeScreenshotFile = PictureExport.encoded(fileAt:pixelsPerPoint:output:)

    init(settings: SettingsStore, history: HistoryStore, captureProfile: @escaping (HistoryItem) -> OutputProfile? = { _ in nil }) {
        self.settings = settings
        self.history = history
        self.captureProfile = captureProfile
    }

    /// Clears converted copies nobody can still want, off the main actor, at most once an hour: the app may run for weeks.
    private func sweepConvertedCopies() {
        guard Date.now.timeIntervalSince(lastSweep) > 3600 else { return }
        lastSweep = .now
        Task.detached(priority: .background) { ExportedFiles.removeOld() }
    }

    /// Output settings paired with clipboard format for a single capture or custom shortcut.
    struct OutputProfile: Equatable, Sendable {
        var output: ScreenshotOutput
        var clipboardFormat: ClipboardFormat
    }

    /// How screenshots are written now.
    var output: ScreenshotOutput { settings.screenshotOutput }

    /// The current global output and clipboard settings together.
    var defaultProfile: OutputProfile {
        OutputProfile(output: output, clipboardFormat: settings.clipboardFormat)
    }

    /// Makes the copy a drag will hand over, off the main actor and before anyone drags: when Settings change the file
    /// (another format, 1×, sRGB, a border), a drag converts on the main actor between two frames otherwise, 36–154 ms
    /// for a full-screen capture (Docs/perf.md › Main-thread work after a capture). Unchanged files are staged too.
    func prepareHandOver(_ url: URL, scale: Double?, output overrideOutput: ScreenshotOutput? = nil) {
        let output = overrideOutput ?? history.item(forFileAt: url).flatMap(captureProfile)?.output ?? output
        let converts = !output.isUnchanged && ExportedFiles.isPicture(url)
        sweepConvertedCopies()
        Task(priority: .utility) {
            do {
                if converts {
                    _ = try await ExportedFiles.fileOffMain(for: url, pixelsPerPoint: scale, output: output)
                } else {
                    _ = try await ExportedFiles.stagedCopyOffMain(of: url)
                }
            } catch {
                Log.capture.notice("Staging \(url.lastPathComponent, privacy: .private) ahead of a drag failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func handoverInputs(_ entries: [HistoryItem]) -> [(URL, Double?, ScreenshotOutput)] {
        entries.map { entry in
            (history.fileURL(for: entry), entry.pixelsPerPoint, captureProfile(entry)?.output ?? output)
        }
    }

    /// Converts the whole selection off the main actor before handing it over for a drag.
    func filesToHandOver(_ entries: [HistoryItem]) async -> Result<[URL], ExportFailure> {
        defer { sweepConvertedCopies() }
        let result = await Self.stagedHandovers(handoverInputs(entries))
        // A deletion followed by a same-name replacement must never substitute another capture in this selection.
        if case .success = result, !entries.allSatisfy({ isCurrent($0) }) {
            return .failure(.converting(CocoaError(.fileReadUnknown)))
        }
        return Self.logged(result, "Converting captures", entries.map(\.fileName).joined(separator: ", "))
    }

    /// History's Copy keeps the previous batch until the pasteboard accepts all of the new files.
    func copyFilesToClipboard(_ entries: [HistoryItem], mayDeliver: @MainActor @Sendable () -> Bool) async -> Result<Bool, ExportFailure> {
        defer { sweepConvertedCopies() }
        let changeCount = pasteboard.changeCount
        do {
            let copied = try await ExportedFiles.withClipboardFiles(handoverInputs(entries)) { urls in
                guard entries.allSatisfy({ self.isCurrent($0) }) else { throw CocoaError(.fileReadUnknown) }
                guard !Task.isCancelled, mayDeliver() else { return false }
                return PasteboardWriter.write(fileURLs: urls, to: self.pasteboard, ifUnchangedSince: changeCount)
            }
            return .success(copied)
        } catch is CancellationError {
            return .success(false)
        } catch {
            return Self.logged(.failure(.converting(error)), "Converting captures", entries.map(\.fileName).joined(separator: ", "))
        }
    }

    private func currentVersion(of entry: HistoryItem, at url: URL? = nil) -> HistoryItem? {
        guard let current = history.item(forFileAt: url ?? history.fileURL(for: entry)),
              current.id == entry.id, current.kind == entry.kind,
              current.effectiveContentRevision == entry.effectiveContentRevision else { return nil }
        return current
    }

    private func isCurrent(_ entry: HistoryItem) -> Bool {
        currentVersion(of: entry) != nil
    }

    /// A card may predate the export, or a different capture may now have the same name.
    func finderURL(for entry: HistoryItem) -> URL? {
        guard let current = currentVersion(of: entry) else { return nil }
        return current.currentSavedURL(in: settings.exportDirectory) ?? history.fileURL(for: current)
    }

    /// Keep the original identity through conversion. The same name may be used again after deletion.
    func openExternalCopy(of entry: HistoryItem, scale: Double?, open: (URL) throws -> Void) async throws {
        guard isCurrent(entry) else { throw CocoaError(.fileReadUnknown) }
        let copy = try await Self.externalCopy(
            of: history.fileURL(for: entry), scale: scale, output: captureProfile(entry)?.output ?? output
        )
        do {
            try Task.checkCancellation()
            guard isCurrent(entry) else { throw CocoaError(.fileReadUnknown) }
            try open(copy)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    @concurrent private nonisolated static func externalCopy(of url: URL, scale: Double?, output: ScreenshotOutput) async throws -> URL {
        let export = try ExportedFiles.file(for: url, pixelsPerPoint: scale, output: output)
        return try ExportedFiles.disposableCopy(of: export, in: ExportedFiles.standardFolder)
    }

    @concurrent private nonisolated static func stagedHandovers(
        _ captures: [(URL, Double?, ScreenshotOutput)]
    ) async -> Result<[URL], ExportFailure> {
        Result {
            try captures.map { url, scale, output in
                try Task.checkCancellation()
                return try stagedHandover(url, scale: scale, output: output)
            }
        }.mapError { .converting($0) }
    }

    private nonisolated static func stagedHandover(
        _ url: URL, scale: Double?, output: ScreenshotOutput, in folder: URL = ExportedFiles.standardFolder
    ) throws -> URL {
        let export = try ExportedFiles.file(for: url, pixelsPerPoint: scale, output: output, in: folder)
        return export == url ? try ExportedFiles.stagedCopy(of: export, in: folder) : export
    }

    /// A picture in memory, and the extended-range copy of it when the capture has one.
    struct Picture {
        var image: CGImage
        var hdr: CGImage?

        init(_ image: CGImage, hdr: CGImage? = nil) {
            self.image = image
            self.hdr = hdr
        }
    }

    /// Where a saved screenshot comes from: a capture's file, or a picture that has none (a pin from the clipboard).
    private enum Source {
        case file(URL, Picture?)
        case picture(Picture)

        var fileURL: URL? {
            if case .file(let url, _) = self { url } else { nil }
        }
    }

    // MARK: Names

    /// What a saved copy is called.
    private struct Name {
        let text: String
        /// The pattern's name, with the number it took, when the pattern gave it: the number goes back unless the
        /// file is saved under the name.
        let reserved: SettingsStore.ReservedFileName?
    }

    /// The name a copy of a capture is offered under: the pattern's, with the capture's date, app, and window and the
    /// next number, for a capture named from the pattern; else the name it has, as a picture opened from a file does.
    /// The number is taken now, before anything waits for a person, so a copy saved meanwhile takes the next.
    private func offeredName(for entry: HistoryItem?, fileURL: URL?) -> Name {
        if let entry, entry.isTemplateNamed == true {
            let reserved = settings.reserveFileName(date: entry.createdAt, appName: entry.appName, windowTitle: entry.windowTitle)
            return Name(text: reserved.name, reserved: reserved)
        }
        guard let fileURL else {
            let reserved = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
            return Name(text: reserved.name, reserved: reserved)
        }
        return Name(text: fileURL.deletingPathExtension().lastPathComponent, reserved: nil)
    }

    /// A file is to be saved as `name`: the number the offered name took stays taken if the name is the pattern's, and
    /// goes back if it is the person's own.
    private func didName(_ name: String, offered: Name) {
        if name != offered.text { gaveUp(offered) }
    }

    /// Nothing is saved under the offered name (cancelled): the number it took goes back.
    private func gaveUp(_ offered: Name) {
        if let reserved = offered.reserved { settings.release(reserved) }
    }

    private static func folderName(_ directory: URL) -> String {
        FileManager.default.displayName(atPath: directory.path(percentEncoded: false))
    }

    /// A Save confirmed on the live annotation overlay. Until the requested file is written, even a cancelled
    /// delivery or a failed History write gives the proposed sequence number back.
    final class PreparedSave {
        private let settings: SettingsStore
        private let reservation: SettingsStore.ReservedFileName
        let date: Date
        let name: String
        let directory: URL
        let output: ScreenshotOutput
        var suggestedName: String { reservation.name }
        fileprivate var used = false

        init(settings: SettingsStore, reservation: SettingsStore.ReservedFileName, date: Date, name: String, directory: URL, output: ScreenshotOutput) {
            self.settings = settings
            self.reservation = reservation
            self.date = date
            self.name = name
            self.directory = directory
            self.output = output
        }

        isolated deinit {
            if !used { settings.release(reservation) }
        }
    }

    func prepareSave(on window: NSWindow, appName: String?, windowTitle: String?, output: ScreenshotOutput) async -> PreparedSave? {
        let date = Date.now, directory = settings.exportDirectory
        let reservation = settings.reserveFileName(date: date, appName: appName, windowTitle: windowTitle)
        guard let name = await FileNamePrompt.ask(
            offering: reservation.name, fileExtension: output.format.fileExtension, folder: Self.folderName(directory), on: window
        ), !Task.isCancelled else {
            settings.release(reservation)
            return nil
        }
        return PreparedSave(settings: settings, reservation: reservation, date: date, name: name, directory: directory, output: output)
    }

    // MARK: Saving

    /// Saves a copy of a capture to the export folder: a screenshot as `saveScreenshot` saves it, asking for the name
    /// first when Settings say so and `asks` is true (a save nobody waits at, as a card's closing by itself or Save All
    /// is, passes false); a recording as `saveRecording` does.
    func saveCapture(_ entry: HistoryItem, asks: Bool = true, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        let url = history.fileURL(for: entry)
        if entry.kind == .screenshot, ExportedFiles.isPicture(url) {
            return await saveScreenshot(fileAt: url, entry: entry, asks: asks, output: overrideOutput)
        }
        return saveRecording(fileAt: url, of: entry)
    }

    /// Studio and the recording window supply just the URL. External players have no History entry.
    private func recordingSource(at url: URL, matching entry: HistoryItem?) throws -> HistoryItem? {
        guard let entry else { return history.item(forFileAt: url) }
        guard let current = currentVersion(of: entry, at: url) else { throw CocoaError(.fileReadUnknown) }
        return current
    }

    /// Saves a copy of a recording's file, or any file that is no screenshot, to the export folder, under the file's
    /// name and kind.
    func saveRecording(fileAt url: URL, of entry: HistoryItem? = nil) -> SaveOutcome {
        let directory = settings.exportDirectory
        do {
            let source = try recordingSource(at: url, matching: entry)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let stamp = RegularFileStamp(url)
            let staging = directory.appending(path: ".ohmyshot-save-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.copyItem(at: url, to: staging)
            let name = url.deletingPathExtension().lastPathComponent
            let destination = ImageExporter.availableURL(in: directory, name: name, fileExtension: url.pathExtension)
            let receipt = HistoryItem.SavedCopy(destination: destination, stagedAt: staging)
            if let source {
                guard let stamp, RegularFileStamp(url) == stamp, isCurrent(source) else { throw CocoaError(.fileReadUnknown) }
            }
            try FileManager.default.moveItem(at: staging, to: destination)
            remember(receipt, of: source, at: destination)
            return Self.logged(.saved(destination), "Saving")
        } catch {
            return Self.logged(.failed(.saving(error, into: directory)), "Saving")
        }
    }

    /// Logs how a save ended, and passes it on. A failure is not beeped for: whoever asked shows why, on the card or
    /// by the pointer.
    private static func logged(_ outcome: SaveOutcome, _ kind: String) -> SaveOutcome {
        switch outcome {
        case .saved(let url): Log.capture.notice("\(kind, privacy: .public) saved \(url.lastPathComponent, privacy: .private)")
        case .cancelled: Log.capture.notice("\(kind, privacy: .public) cancelled")
        case .failed(let failure):
            Log.capture.error("\(kind, privacy: .public) failed: \(String(describing: failure.cause), privacy: .public), \(failure.detail, privacy: .private)")
        }
        return outcome
    }

    /// Asks where to save a copy of a capture. A screenshot is saved in the format of the name typed, else the one
    /// Settings choose; a recording as the kind of file it is.
    func saveCaptureAs(_ entry: HistoryItem, allowRecording: () -> Bool) async -> SaveOutcome {
        let source = history.fileURL(for: entry)
        if entry.kind == .screenshot { return await saveScreenshotAs(fileAt: source, entry: entry) }
        guard isCurrent(entry), let revision = RegularFileStamp(source) else { return .failed(.converting(CocoaError(.fileReadUnknown))) }
        let types = [UTType(filenameExtension: source.pathExtension) ?? .data]
        guard allowRecording(), let destination = await chooseRecordingDestination(
            source.deletingPathExtension().lastPathComponent, types, settings.exportDirectory
        ) else { return .cancelled }
        let previous = RegularFileStamp(destination)
        func validate() throws {
            guard isCurrent(entry), RegularFileStamp(source) == revision else { throw CocoaError(.fileReadUnknown) }
            guard allowRecording() else { throw CancellationError() }
            try validateDestination(destination, previous: previous, source: source)
        }
        let outcome = await SaveOutcome.saving(into: destination.deletingLastPathComponent()) {
            try validate()
            try await AtomicFileCopy.stageAsync(at: destination, validate: validate) { stage in
                try await Self.stageRecording(from: source, to: stage)
            }
            return destination
        }
        return Self.logged(outcome, "Save As")
    }

    @concurrent private nonisolated static func stageRecording(from source: URL, to stage: URL) async throws {
        try FileManager.default.copyItem(at: source, to: stage)
    }

    /// Saves a screenshot to the export folder, in the format Settings choose and named from the pattern.
    /// - Parameters:
    ///   - scale: the capture's pixels per point, which 1× needs; the history's record of it by default.
    ///   - picture: the capture in memory, when it is at hand: an HDR copy of it makes a HEIC with a gain map.
    ///   - asks: asks for the name first, when Settings say to; a save nobody is waiting at (the URL API's, a
    ///     shortcut's) passes false.
    ///   - replacesSavedCopy: writes over the copy saved last, asking nothing, while that is as it was written and in the
    ///     same format; else a new copy is saved.
    /// - Returns: where it went, that it was cancelled, or why it failed, which the caller shows.
    func saveScreenshot(
        fileAt url: URL, entry: HistoryItem? = nil, scale: Double? = nil, picture: Picture? = nil, asks: Bool,
        output overrideOutput: ScreenshotOutput? = nil, prepared: PreparedSave? = nil, editorRender: Bool = false,
        replacesSavedCopy: Bool = false
    ) async -> SaveOutcome {
        let entry = entry ?? history.item(forFileAt: url)
        return await save(.file(url, picture), entry: entry, scale: scale ?? entry?.pixelsPerPoint, asks: asks,
                          output: overrideOutput ?? entry.flatMap(captureProfile)?.output, prepared: prepared, editorRender: editorRender,
                          replacesSavedCopy: replacesSavedCopy)
    }

    /// The same for a picture that has no file of its own.
    func saveScreenshot(_ picture: Picture, scale: Double?, asks: Bool, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        await save(.picture(picture), entry: nil, scale: scale, asks: asks, output: overrideOutput)
    }

    /// A protected editor render may live outside History. Validate both the
    /// editable capture and those exact pixels before publishing a saved copy.
    private struct SaveSelection {
        let batch: HistoryImageBatch?
        let render: (URL, RegularFileStamp)?

        func validate() throws {
            try batch?.validate()
            if let (file, stamp) = render, RegularFileStamp(file) != stamp { throw HistoryImageBatch.Failure.changed }
        }
    }

    private func saveSelection(_ entry: HistoryItem?, source: Source, editorRender: Bool) throws -> SaveSelection? {
        guard let url = source.fileURL else { return nil }
        let batch = try entry.map { try HistoryImageBatch([$0], store: history) }
        if let entry {
            if url.standardizedFileURL == history.fileURL(for: entry).standardizedFileURL {
                return SaveSelection(batch: batch, render: nil)
            }
            // Only the editor's private render directory is a valid alternative
            // to the selected capture's primary. Never accept another capture.
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
            guard editorRender, UUID(uuidString: parent.lastPathComponent) != nil,
                  parent.deletingLastPathComponent().standardizedFileURL.path == ExportedFiles.standardFolder.resolvingSymlinksInPath().path
            else { throw HistoryImageBatch.Failure.changed }
        }
        guard let stamp = RegularFileStamp(url) else { throw HistoryImageBatch.Failure.changed }
        return SaveSelection(batch: batch, render: (url, stamp))
    }

    /// A Save As panel may stay open while another export changes the path.
    /// A pin or an in-memory retry also has no file URL to protect by itself.
    private func validateDestination(_ url: URL, previous: RegularFileStamp?, source: URL?, protecting: URL? = nil) throws {
        guard RegularFileStamp(url) == previous, history.item(forFileAt: url.resolvingSymlinksInPath()) == nil else {
            throw CocoaError(.fileWriteFileExists)
        }
        try AtomicFileCopy.refuseSaving(over: source, at: url)
        try AtomicFileCopy.refuseSaving(over: protecting, at: url)
    }

    private func save(
        _ source: Source, entry: HistoryItem?, scale: Double?, asks: Bool, output overrideOutput: ScreenshotOutput? = nil,
        prepared: PreparedSave? = nil, editorRender: Bool = false,
        replacesSavedCopy: Bool = false
    ) async -> SaveOutcome {
        guard !Task.isCancelled else { return .cancelled }
        let selection: SaveSelection?
        do { selection = try saveSelection(entry, source: source, editorRender: editorRender) }
        catch is CancellationError { return .cancelled }
        catch { return Self.logged(.failed(.converting(error)), "Saving") }
        let output = prepared?.output ?? overrideOutput ?? output
        let exportScale = await outputScale(scale, for: entry, output: output)
        let request = ScreenshotWrite(source: source, entry: entry, selection: selection, output: output, scale: exportScale)
        if replacesSavedCopy, prepared == nil, let outcome = await replaceLastCopy(request, asks: asks) {
            return outcome
        }
        return await saveNewCopy(request, asks: asks, prepared: prepared)
    }

    /// Older editor renders could carry a guessed display DPI. For an edited import
    /// with no recorded scale, trust the rendition's DPI only when the original had one.
    private func outputScale(_ scale: Double?, for entry: HistoryItem?, output: ScreenshotOutput) async -> Double? {
        guard scale == nil, output.retinaAtOneX, let entry, entry.sourcePath != nil else { return scale }
        return await history.canUseRenditionDPI(for: entry) ? nil : 1
    }

    private struct ScreenshotWrite {
        let source: Source
        let entry: HistoryItem?
        let selection: SaveSelection?
        let output: ScreenshotOutput
        let scale: Double?

        var copied: URL? { output.isUnchanged ? source.fileURL : nil }
        var fileExtension: String {
            copied.map(ExportedFiles.unchangedFileExtension(of:)) ?? output.format.fileExtension
        }
    }

    @concurrent private static func readBytes(_ file: URL) async throws -> Data {
        try Task.checkCancellation()
        return try Data(contentsOf: file)
    }

    /// A lost or changed destination is a reason to choose a fresh name. A stale source
    /// or a cancelled operation must stop before either destination receives any pixels.
    private func replaceLastCopy(_ request: ScreenshotWrite, asks: Bool) async -> SaveOutcome? {
        let directory = settings.exportDirectory
        guard let entry = request.entry, let saved = entry.savedCopy, let file = saved.unchangedURL(in: directory),
              file.pathExtension.lowercased() == request.fileExtension.lowercased(),
              history.item(forFileAt: file.resolvingSymlinksInPath()) == nil else { return nil }
        let data: Data
        do {
            try request.selection?.validate()
            if let copied = request.copied {
                data = try await Self.readBytes(copied)
            } else {
                data = try await encoded(request.source, scale: request.scale, output: request.output).data
            }
            try request.selection?.validate()
        } catch is CancellationError { return .cancelled }
        catch { return Self.logged(.failed(.converting(error)), "Preparing editor export") }
        do {
            if let next = try await saved.replace(at: file, with: data, validate: {
                try request.selection?.validate()
                try AtomicFileCopy.refuseSaving(over: request.source.fileURL, at: file)
                try AtomicFileCopy.refuseSaving(over: history.fileURL(for: entry), at: file)
            }) {
                remember(next, of: entry, at: file)
                return .saved(file)
            }
        } catch is CancellationError { return .cancelled }
        catch { return Self.logged(.failed(.saving(error, into: directory)), "Saving in place") }
        return await saveNewCopy(request, asks: asks, prepared: nil, converted: data)
    }

    private func saveNewCopy(
        _ request: ScreenshotWrite, asks: Bool, prepared: PreparedSave?, converted: Data? = nil
    ) async -> SaveOutcome {
        guard !Task.isCancelled else { return .cancelled }
        let entry = request.entry
        let directory = prepared?.directory ?? settings.exportDirectory
        let offered = prepared.map { Name(text: $0.suggestedName, reserved: nil) } ?? offeredName(for: entry, fileURL: request.source.fileURL)
        let chosen: String? = if let prepared { prepared.name }
            else { await saveName(offering: offered.text, asks: asks, fileExtension: request.fileExtension, directory: directory) }
        guard let name = chosen, !Task.isCancelled else {
            gaveUp(offered)
            return Self.logged(.cancelled, "Saving")
        }
        let encodedData: Data?
        do {
            encodedData = try await prepareNewCopy(request, converted: converted)
        } catch {
            gaveUp(offered)
            if Task.isCancelled { return .cancelled }
            return Self.logged(.failed(.converting(error)), "Saving")
        }
        let outcome = await SaveOutcome.saving(into: directory) {
            let result = try Self.writeScreenshot(request, data: encodedData, directory: directory, name: name)
            remember(result.receipt, of: entry, at: result.url)
            return result.url
        }
        prepared?.used = outcome.url != nil && name == offered.text
        if outcome.url == nil { gaveUp(offered) } else { didName(name, offered: offered) }
        return Self.logged(outcome, "Saving")
    }

    private func prepareNewCopy(_ request: ScreenshotWrite, converted: Data?) async throws -> Data? {
        try request.selection?.validate()
        guard request.copied == nil else { return nil }
        if let converted { return converted }
        let data = try await encoded(request.source, scale: request.scale, output: request.output).data
        try request.selection?.validate()
        return data
    }

    /// Keeps where a capture's copy went, for a later Save to write over. Without it that Save makes a new copy.
    private func remember(_ receipt: HistoryItem.SavedCopy?, of entry: HistoryItem?, at url: URL) {
        guard let entry else { return }
        do {
            try history.setSavedCopy(receipt, of: entry)
            if receipt != nil { return }
        } catch {
            Log.capture.error("Keeping where a copy was saved failed: \(Log.kind(of: error), privacy: .public)")
        }
        if settings.historyRetention != .never { savedLocationFailed?(url) }
    }

    private func saveName(offering name: String, asks: Bool, fileExtension: String, directory: URL) async -> String? {
        guard asks && settings.asksForFileName else { return name }
        return await chooseFileName(name, fileExtension, Self.folderName(directory))
    }

    private static func writeScreenshot(
        _ request: ScreenshotWrite, data: Data?, directory: URL, name: String
    ) throws -> (url: URL, receipt: HistoryItem.SavedCopy?) {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appending(path: ".ohmyshot-save-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        if let copied = request.copied {
            try FileManager.default.copyItem(at: copied, to: staging)
        } else if let data {
            try ImageExporter.write(data, to: staging)
        }
        let destination = ImageExporter.availableURL(in: directory, name: name, fileExtension: request.fileExtension)
        let receipt = HistoryItem.SavedCopy(destination: destination, stagedAt: staging)
        try Task.checkCancellation()
        try request.selection?.validate()
        try FileManager.default.moveItem(at: staging, to: destination)
        return (destination, receipt)
    }

    private func encoded(_ source: Source, scale: Double?, output: ScreenshotOutput) async throws -> PictureExport.Encoded {
        switch source {
        case .file(_, let picture?), .picture(let picture):
            try await PictureExport.encoded(picture.image, pixelsPerPoint: scale, hdr: picture.hdr, output: output)
        case .file(let url, nil):
            try await encodeScreenshotFile(url, scale, output)
        }
    }

    /// Asks where to save a screenshot and how, and saves it there. The panel opens in the export folder with the
    /// format and picture options Settings choose, which the person may change for this file; a name typed with
    /// another format's extension saves in that format. Says where it went, that it was cancelled, or why it failed.
    func saveScreenshotAs(
        fileAt url: URL, entry: HistoryItem? = nil, scale: Double? = nil,
        output overrideOutput: ScreenshotOutput? = nil, editorRender: Bool = false
    ) async -> SaveOutcome {
        let entry = entry ?? history.item(forFileAt: url)
        let sourceFormat = ImageExporter.Format(fileExtension: ExportedFiles.unchangedFileExtension(of: url))
        var offeredOutput = overrideOutput ?? entry.flatMap(captureProfile)?.output ?? output
        // A capture left as it is is offered as the kind of file it is.
        if offeredOutput.isUnchanged { offeredOutput.format = sourceFormat ?? .png }
        return await saveAs(.file(url, nil), entry: entry, scale: scale ?? entry?.pixelsPerPoint,
                            offering: offeredOutput, sourceFormat: sourceFormat, editorRender: editorRender)
    }

    /// Save As for a picture that has no file of its own (a pin from the clipboard).
    func saveScreenshotAs(_ picture: Picture, scale: Double?, output overrideOutput: ScreenshotOutput? = nil, protecting: URL? = nil) async -> SaveOutcome {
        await saveAs(.picture(picture), entry: nil, scale: scale, offering: overrideOutput ?? output, sourceFormat: nil, protecting: protecting)
    }

    private func saveAs(
        _ source: Source, entry: HistoryItem?, scale: Double?, offering: ScreenshotOutput, sourceFormat: ImageExporter.Format?,
        editorRender: Bool = false, protecting: URL? = nil
    ) async -> SaveOutcome {
        let selection: SaveSelection?
        do { selection = try saveSelection(entry, source: source, editorRender: editorRender) }
        catch is CancellationError { return .cancelled }
        catch { return Self.logged(.failed(.converting(error)), "Save As") }
        let offered = offeredName(for: entry, fileURL: source.fileURL)
        let configuredWatermark = Watermark(
            text: settings.watermarkText, tone: settings.watermarkTone,
            opacity: settings.watermarkOpacity, size: settings.watermarkSize
        )
        let availableWatermark = offering.watermark ?? (configuredWatermark.isBlank ? nil : configuredWatermark)
        guard let (chosen, output) = await choosePictureDestination(
            offered.text, offering, settings.exportDirectory, availableWatermark
        ) else {
            gaveUp(offered)
            return Self.logged(.cancelled, "Save As")
        }
        // The capture's own file in History is no place for its copy: nothing is saved, so the number the offered name
        // took goes back.
        let previous = RegularFileStamp(chosen)
        let original = protecting ?? entry.map { history.fileURL(for: $0) }
        do {
            try validateDestination(chosen, previous: previous, source: source.fileURL, protecting: original)
        } catch {
            gaveUp(offered)
            return Self.logged(.failed(.saving(error, into: chosen.deletingLastPathComponent())), "Save As")
        }
        let usesReservation = chosen.deletingPathExtension().lastPathComponent == offered.text
        if !usesReservation { gaveUp(offered) }
        let saved = await SaveOutcome.saving(into: chosen.deletingLastPathComponent()) {
            // The panel and conversion can outlast a scale change or a new revision at the same path.
            try selection?.validate()
            let data: Data
            if case .file(let url, _) = source, output.isUnchanged, output.format == sourceFormat {
                data = try Data(contentsOf: url)
            } else {
                data = try await encoded(source, scale: scale, output: output).data
            }
            try Task.checkCancellation()
            try selection?.validate()
            try validateDestination(chosen, previous: previous, source: source.fileURL, protecting: original)
            try ImageExporter.write(data, to: chosen)
            return chosen
        }
        if usesReservation, saved.url == nil { gaveUp(offered) }
        return Self.logged(saved, "Save As")
    }

    // MARK: Handing over

    /// The file to hand to another app when a capture is dragged out of a card, History, the editor, or a pin, or shared:
    /// independently staged when unchanged, otherwise converted to the chosen format. A deferred drop never needs
    /// the original to survive the card's close or a change to Never retention.
    func fileToHandOver(
        _ url: URL, scale: Double? = nil, output overrideOutput: ScreenshotOutput? = nil,
        expected: HistoryItem? = nil, in folder: URL = ExportedFiles.standardFolder
    ) -> Result<URL, ExportFailure> {
        defer { sweepConvertedCopies() }
        let entry = expected ?? history.item(forFileAt: url)
        let output = overrideOutput ?? entry.flatMap(captureProfile)?.output ?? output
        let result = Result {
            // A row can still be visible while its name already belongs to a different capture.
            if let entry {
                guard history.fileURL(for: entry).standardizedFileURL == url.standardizedFileURL,
                      isCurrent(entry), let stamp = RegularFileStamp(url) else { throw CocoaError(.fileReadUnknown) }
                let copy = try Self.stagedHandover(url, scale: scale ?? entry.pixelsPerPoint, output: output, in: folder)
                guard isCurrent(entry), RegularFileStamp(url) == stamp else { throw CocoaError(.fileReadUnknown) }
                return copy
            }
            return try Self.stagedHandover(url, scale: scale, output: output, in: folder)
        }
        return Self.logged(result.mapError { .converting($0) }, "Converting", url.lastPathComponent)
    }

    /// The same for a capture's pin whose capture's file no longer holds its picture (gone from the history, or changed
    /// since it was pinned): `picture`, the pin's own as it leaves the app, written as Settings say and named from the
    /// file name pattern. The pin's copy for the way Settings write it is kept, so a second drag is quick, and `picture`
    /// is drawn only when there is none; why it could not be made, and then nothing goes.
    func fileToHandOver(pin id: UUID, revision: UInt64 = 0, scale: Double, output overrideOutput: ScreenshotOutput? = nil,
                        picture: () throws -> CGImage) -> Result<URL, ExportFailure> {
        defer { sweepConvertedCopies() }
        let name = settings.nextFileName(date: .now, appName: nil, windowTitle: nil)
        let result = Result { try ExportedFiles.file(forPin: id, revision: revision, named: name, pixelsPerPoint: scale, output: overrideOutput ?? output, picture: picture) }
        return Self.logged(result.mapError { .converting($0) }, "Converting", name)
    }

    /// The same where nobody drags, for a capture whose bytes are in hand: an upload, which must not depend on the
    /// capture's file staying. Converted off the main actor; why it could not be, when the bytes are no picture or
    /// the copy cannot be written.
    func exportedFile(forPictureData data: Data, named name: String, scale: Double?, output overrideOutput: ScreenshotOutput? = nil) async -> Result<URL, ExportFailure> {
        defer { sweepConvertedCopies() }
        return Self.logged(await ExportedFiles.handOver(pictureData: data, named: name, pixelsPerPoint: scale, output: overrideOutput ?? output), "Converting", name)
    }

    /// Logs a copy of `name` that could not be made to hand over, and passes the result on.
    private static func logged<Value>(_ result: Result<Value, ExportFailure>, _ what: String, _ name: String) -> Result<Value, ExportFailure> {
        if case .failure(let failure) = result {
            Log.capture.error(
                "\(what, privacy: .public) \(name, privacy: .private) failed: \(String(describing: failure.cause), privacy: .public), \(failure.detail, privacy: .private)"
            )
        }
        return result
    }

    /// What a shortcut is handed for a capture: the picture as Settings write it, read now.
    func shortcutFile(for entry: HistoryItem) async throws -> (data: Data, name: String, type: UTType) {
        let url = history.fileURL(for: entry)
        let output = captureProfile(entry)?.output ?? output
        let stem = (entry.fileName as NSString).deletingPathExtension
        guard !output.isUnchanged, ExportedFiles.isPicture(url) else {
            let data = try Data(contentsOf: url)
            let ext = ExportedFiles.unchangedFileExtension(of: url)
            return (data, ext == url.pathExtension ? entry.fileName : "\(stem).\(ext)", UTType(filenameExtension: ext) ?? .png)
        }
        let encoded = try await PictureExport.encoded(fileAt: url, pixelsPerPoint: entry.pixelsPerPoint, output: output)
        return (encoded.data, "\(stem).\(encoded.fileExtension)", encoded.format.type)
    }

    // MARK: Clipboard

    /// Copies a capture from its file: a card's and History's Copy. By default the picture alone, no file: some apps paste
    /// a file reference instead of the picture when both are offered. A recording, a movie or a GIF, goes as its
    /// file, as Finder's Copy does: a GIF's picture alone would paste as its first frame.
    func copy(fileAt url: URL) {
        let entry = history.item(forFileAt: url)
        let profile = entry.flatMap(captureProfile) ?? defaultProfile
        if let copied = copyImmediately(fileAt: url, profile: profile) {
            if !copied { copyFailed?() }
            return
        }
        let count = pasteboard.changeCount
        Task {
            guard pasteboard.changeCount == count else { return }
            if let entry, !isCurrent(entry) { return }
            _ = await copyToClipboard(fileAt: url, expectedID: entry?.id, profile: profile)
        }
    }

    func copyRecording(fileAt url: URL) -> Bool {
        guard !Task.isCancelled, PasteboardWriter.write(fileURL: url, to: pasteboard) else { return false }
        if let entry = history.item(forFileAt: url) { recordingCopied?(entry.id) }
        return true
    }

    /// The fast paths retain their synchronous behavior for capture and automation callers.
    /// Nil means the picture needs asynchronous conversion.
    private func copyImmediately(fileAt url: URL, profile overrideProfile: OutputProfile? = nil) -> Bool? {
        guard !Task.isCancelled else { return false }
        if HistoryStore.isRecording(url) { return copyRecording(fileAt: url) }
        let profile = overrideProfile ?? defaultProfile
        // As it has always been: the capture's PNG, as it is. Non-PNG history files (JPEG/HEIC) fall through
        // to async PNG re-encoding so raw JPEG/HEIC bytes are never tagged as `public.png`.
        let isPNG = url.pathExtension.lowercased() == "png"
        if isPNG, !profile.output.changesPicture, profile.clipboardFormat == .pictureOnly {
            guard
                let data = try? Data(contentsOf: url),
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to copy it")
                return false
            }
            return !Task.isCancelled && PasteboardWriter.write(png: data, image: image, to: pasteboard)
        }
        return nil
    }

    /// Returns only once the clipboard owns the capture, so its card can safely close.
    func copyToClipboard(fileAt url: URL, expectedID: UUID? = nil, profile overrideProfile: OutputProfile? = nil) async -> Bool {
        let entry = history.item(forFileAt: url)
        if let expectedID, entry?.id != expectedID { return false }
        let profile = overrideProfile ?? entry.flatMap(captureProfile) ?? defaultProfile
        if let copied = copyImmediately(fileAt: url, profile: profile) { return copied }
        let changeCount = pasteboard.changeCount
        guard let loaded = await Self.load(url) else {
            Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to copy it")
            return false
        }
        let png = url.pathExtension.lowercased() == "png" ? loaded.data : nil
        let scale = await outputScale(entry?.pixelsPerPoint, for: entry, output: profile.output)
        return await copy(
            Picture(loaded.image), png: png, name: url.deletingPathExtension().lastPathComponent,
            scale: scale ?? loaded.pixelsPerPoint, source: entry, profile: profile, ifUnchangedSince: changeCount
        )
    }

    /// Snapshot these at the key press, before rendering, asking for a name or encoding.
    struct EditorCopyIntent {
        let profile: OutputProfile
        let changeCount: Int
        fileprivate let awaitingFirstRecord: Bool
    }

    func editorCopyIntent(for entry: HistoryItem?) -> EditorCopyIntent {
        EditorCopyIntent(profile: entry.flatMap(captureProfile) ?? defaultProfile, changeCount: pasteboard.changeCount,
                         awaitingFirstRecord: entry == nil)
    }

    /// Recovery can create the first History record during rendering. Only its own
    /// restored profile may supersede the defaults captured at the key press.
    func resolvedEditorCopy(_ intent: EditorCopyIntent?, for entry: HistoryItem) -> EditorCopyIntent? {
        guard let intent, intent.awaitingFirstRecord, let recovered = captureProfile(entry) else { return intent }
        return EditorCopyIntent(profile: recovered, changeCount: intent.changeCount, awaitingFirstRecord: false)
    }

    /// A protected render may carry redactions absent from History. Validate the exact
    /// input on both sides of the read and never fall back to the working picture.
    func copyEditorRender(
        fileAt url: URL, entry: HistoryItem, stamp: RegularFileStamp?, intent: EditorCopyIntent
    ) async -> Bool {
        let scale = await outputScale(entry.pixelsPerPoint, for: entry, output: intent.profile.output)
        guard let stamp, RegularFileStamp(url) == stamp, pasteboard.changeCount == intent.changeCount,
              let loaded = await Self.load(url), RegularFileStamp(url) == stamp else {
            copyFailed?()
            return false
        }
        return await copy(
            Picture(loaded.image), png: url.pathExtension.lowercased() == "png" ? loaded.data : nil,
            name: (entry.fileName as NSString).deletingPathExtension,
            scale: scale ?? loaded.pixelsPerPoint, source: entry,
            profile: intent.profile, ifUnchangedSince: intent.changeCount
        )
    }

    var convertClipboardPicture = PictureExport.clipboardPicture
    var encodeClipboardPNG: @MainActor (CGImage, Double?) async throws -> Data = { image, scale in
        try await ImageExporter.encode(image, as: .png, pixelsPerPoint: scale)
    }

    /// Puts a picture on the clipboard: its PNG, scaled, converted, and given a border as Settings say, and with
    /// Settings' file beside it when they say so.
    /// - Parameters:
    ///   - png: the picture already encoded, as it is, if it is.
    ///   - name: the file's name, if one is made.
    ///   - source: the record read before asynchronous file loading, so a late result cannot copy a replacement.
    ///   - withFile: false for a picture that is to go alone (a pin's).
    ///   - announcesFailure: false when the caller presents its own notice for every copy result.
    @discardableResult
    func copy(
        _ picture: Picture, png: Data?, name: String, scale: Double?, source: HistoryItem? = nil, withFile: Bool = true,
        profile overrideProfile: OutputProfile? = nil, ifUnchangedSince previousCount: Int? = nil, announcesFailure: Bool = true,
        onWrite: (@MainActor @Sendable (Int) -> Void)? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        func failed() -> Bool {
            if announcesFailure { copyFailed?() }
            return false
        }
        let profile = overrideProfile ?? defaultProfile
        let output = profile.output
        let withFile = withFile && profile.clipboardFormat == .fileAndPicture
        let changeCount = previousCount ?? pasteboard.changeCount
        var shown = picture.image
        var data = png
        if output.changesPicture {
            guard let processed = await convertClipboardPicture(shown, scale, output) else { return failed() }
            shown = processed.image
            data = processed.png
        }
        if data == nil { data = try? await encodeClipboardPNG(shown, scale) }
        guard let data else { return failed() }
        let publish: @MainActor @Sendable (URL?) -> Bool = { [shown] file in
            if let source, !self.isCurrent(source) { return failed() }
            guard !Task.isCancelled,
                  PasteboardWriter.write(png: data, image: shown, fileURL: file, to: self.pasteboard, ifUnchangedSince: changeCount)
            else { return false }
            // A file-backed copy can finish cleanup after another app copies
            // something else. Acknowledge the exact write before yielding.
            onWrite?(self.pasteboard.changeCount)
            return true
        }
        guard withFile else { return publish(nil) }
        // A file URL may be read much later than the PNG, even after the user has reverted a redaction.
        defer { sweepConvertedCopies() }
        do {
            return try await ExportedFiles.withClipboardFile(
                picture.image, hdr: picture.hdr, named: name, pixelsPerPoint: scale, output: output, png: data, publish: publish
            )
        } catch is CancellationError {
            return false
        } catch {
            return failed()
        }
    }

    /// Reads a picture file with its bytes, off the main actor.
    @concurrent private static func load(_ url: URL) async -> (image: CGImage, data: Data, pixelsPerPoint: Double?)? {
        guard
            let data = try? Data(contentsOf: url),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = ImageLoader.orientedImage(from: source)
        else { return nil }
        return (image, data, ImageLoader.pixelsPerPoint(of: source))
    }
}
