import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import Synchronization
import ImageIO
import OSLog

/// How long captures stay in the history.
public enum HistoryRetention: String, CaseIterable, Sendable {
    case never
    case oneDay
    case threeDays
    case oneWeek
    case oneMonth
    case forever

    /// How long an item is kept, or nil for "never": items are removed once their Quick Access card
    /// closes. Infinite for `forever`: no capture grows old enough to go.
    public var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .oneDay: 86_400
        case .threeDays: 3 * 86_400
        case .oneWeek: 7 * 86_400
        case .oneMonth: 30 * 86_400
        case .forever: .infinity
        }
    }
}

public struct RetentionPreviewCounts: Equatable, Sendable {
    public let count: Int
    public let favorites: Int

    public init(count: Int, favorites: Int) {
        self.count = count
        self.favorites = favorites
    }
}

/// One capture kept in the history.
public struct HistoryItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case screenshot
        case recording
    }

    public let id: UUID
    public let kind: Kind
    public let createdAt: Date
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// The app that was in front when the capture was taken.
    public let appName: String?
    /// The file's name inside the history folder.
    public let fileName: String
    /// A recording's length.
    public let duration: TimeInterval?
    /// The pixels per point of the display the capture was made on: which sizes a GIF made of a recording as
    /// things were on screen, and says how large a screenshot was, so it can be saved at 1×. Nil for captures and
    /// recordings from before it was kept. A screenshot scaled to 1× in its card has 1.
    public let pixelsPerPoint: Double?
    /// The title of the window captured, or of the front window when an area was; nil when there was none or it is
    /// unknown. A saved copy's name can hold it.
    public let windowTitle: String?
    /// Whether the file is named from the file name template, so a copy saved later is named from it too (with the
    /// next number, if it counts). Nil for pictures that came with names of their own.
    public let isTemplateNamed: Bool?
    /// True for a capture added to Favorites in Capture History, which Keep captures doesn't take away (History off
    /// keeps nothing). Nil for one that isn't, as for every record from before favorites.
    public let favorite: Bool?
    /// Optional custom capture shortcut output profile preserved across edits, restores, and launches.
    public var output: ScreenshotOutput?
    /// Optional custom capture shortcut clipboard format preserved alongside `output`.
    public var clipboardFormat: ClipboardFormat?
    /// The area of the screen a capture of an area took, with its display: what Capture Previous Area takes again once
    /// the capture is restored from Capture History. Nil for windows, whole displays, recordings, pictures brought in,
    /// and captures from before it was kept.
    public let area: RememberedArea?
    /// Original file path on disk when the capture was opened or imported from an external file; nil for captures
    /// created directly by OhMyShot or records saved before this field existed.
    public let sourcePath: String?

    /// An edit changes the visible picture even when the dimensions stay the same. The first
    /// representation (including a pre-revision record) is identified by the original capture ID.
    public let contentRevision: UUID?
    public var effectiveContentRevision: UUID { contentRevision ?? id }
    /// Only a completed ordinary recording can pass its delivery policy on to a GIF.
    /// Missing metadata, a replaced movie or a removed Studio project fail closed.
    fileprivate struct RecordingOrigin: Codable, Equatable, Sendable {
        let revision: UUID
        let movie: RegularFileStamp
        let studio: Bool
    }
    fileprivate var ordinaryRecording: RecordingOrigin?

    public func isOrdinaryRecording(movie: RegularFileStamp, studio: Bool) -> Bool {
        ordinaryRecording == RecordingOrigin(revision: effectiveContentRevision, movie: movie, studio: studio)
    }

    /// Older edits of EXIF photos drew on the encoded pixels. A new edit draws on the displayed image,
    /// even when the transform leaves the dimensions unchanged.
    package fileprivate(set) var usesOrientedOriginal: Bool?

    /// The last ordinary export, constrained to the configured export folder.
    public internal(set) var savedCopy: SavedCopy?
    /// The capture's content `savedCopy` is of; nil in records from before this was kept.
    fileprivate var savedRevision: UUID?

    /// The saved copy in `directory` while it is as it was written and of the picture as it is now: one saved before an edit
    /// may show what the edit covered.
    public func currentSavedURL(in directory: URL) -> URL? {
        savedRevision == effectiveContentRevision ? savedCopy?.unchangedURL(in: directory) : nil
    }

    /// Whether the capture is in Favorites.
    public var isFavorite: Bool { favorite == true }

    public init(
        id: UUID = UUID(),
        kind: Kind,
        createdAt: Date = .now,
        pixelWidth: Int,
        pixelHeight: Int,
        appName: String?,
        fileName: String,
        duration: TimeInterval? = nil,
        pixelsPerPoint: Double? = nil,
        windowTitle: String? = nil,
        isTemplateNamed: Bool? = nil,
        favorite: Bool? = nil,
        output: ScreenshotOutput? = nil,
        clipboardFormat: ClipboardFormat? = nil,
        area: RememberedArea? = nil,
        sourcePath: String? = nil,
        contentRevision: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.appName = appName
        self.fileName = fileName
        self.duration = duration
        self.pixelsPerPoint = pixelsPerPoint
        self.windowTitle = windowTitle
        self.isTemplateNamed = isTemplateNamed
        self.favorite = favorite
        self.output = output
        self.clipboardFormat = clipboardFormat
        self.area = area
        self.sourcePath = sourcePath
        self.contentRevision = contentRevision
    }

    /// The record added to Favorites, or taken out of them.
    public func favoriting(_ favorite: Bool) -> HistoryItem {
        var item = HistoryItem(
            id: id, kind: kind, createdAt: createdAt, pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: appName, fileName: fileName,
            duration: duration, pixelsPerPoint: pixelsPerPoint, windowTitle: windowTitle, isTemplateNamed: isTemplateNamed,
            favorite: favorite ? true : nil, output: output, clipboardFormat: clipboardFormat, area: area, sourcePath: sourcePath, contentRevision: contentRevision
        )
        item.usesOrientedOriginal = usesOrientedOriginal
        item.ordinaryRecording = ordinaryRecording
        item.savedCopy = savedCopy
        item.savedRevision = savedRevision
        return item
    }

    /// The record updated with a custom capture shortcut output profile.
    public func withOutputProfile(_ output: ScreenshotOutput?, clipboardFormat: ClipboardFormat?) -> HistoryItem {
        var item = self
        item.output = output
        item.clipboardFormat = clipboardFormat
        return item
    }
}

/// Keeps every capture in an app-owned folder, so nothing lands on the Desktop unless the user saves it,
/// and a closed Quick Access card can always be brought back.
///
/// Each capture is a file plus a small JSON sidecar; the folder itself is the index, so there is no
/// database to keep in sync. Cleanup runs at launch and after each capture, never on a timer.
public final class HistoryStore: Sendable {
    public let directory: URL
    /// Each capture's file name by its id, as records are written and read: `item(id:)` reads one sidecar, not the
    /// whole history. A name it holds is checked against the record before it is trusted.
    private let fileNames = Mutex<[UUID: String]>([:])
    /// A repeated menu check can skip unchanged recording sidecars ahead of the first screenshot.
    /// Revalidate the candidate on every check, even when an edit leaves the directory unchanged.
    private struct ScreenshotHint: Sendable {
        let revision: RegularFileStamp.Revision
        let recordings: [(url: URL, stamp: RegularFileStamp)]
        let unavailable: [URL]
        let candidate: (name: String, id: UUID)?
    }
    private let screenshotHint = Mutex<ScreenshotHint?>(nil)
    /// Writes a record's bytes to its sidecar; a test makes it fail.
    private let writeRecordData: @Sendable (Data, URL) throws -> Void
    private let listDirectory: @Sendable (String) throws -> [String]
    private let removePrimary: @Sendable (URL) throws -> Void
    /// Only synchronous mutations hold this lock. Studio recovery and recording revert can call back
    /// into the store while committing, so a transaction can contain another on the same thread.
    private let mutations = NSRecursiveLock()
    private let recordWrites = Mutex((active: 0, revision: UInt64(0)))

    private var stableRecordRevision: UInt64? {
        recordWrites.withLock { $0.active == 0 ? $0.revision : nil }
    }

    @available(*, noasync)
    func beginWrite() {
        mutations.lock()
        recordWrites.withLock { $0.active += 1; $0.revision &+= 1 }
    }

    @available(*, noasync)
    func endWrite() {
        recordWrites.withLock { $0.active -= 1 }
        mutations.unlock()
    }

    public convenience init(directory: URL) {
        self.init(directory: directory) { try $0.write(to: $1, options: .atomic) }
    }

    init(
        directory: URL,
        listingDirectory: @escaping @Sendable (String) throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: $0) },
        removingPrimary: @escaping @Sendable (URL) throws -> Void = { url in
            guard unlink(url.path(percentEncoded: false)) == 0 || errno == ENOENT else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        },
        writingRecords: @escaping @Sendable (Data, URL) throws -> Void
    ) {
        self.directory = directory
        self.listDirectory = listingDirectory
        self.removePrimary = removingPrimary
        self.writeRecordData = writingRecords
    }

    /// The standard location: Application Support, under this build's bundle identifier.
    public static func standard() -> HistoryStore {
        HistoryStore(directory: AppFolders.support.appending(path: "History", directoryHint: .isDirectory))
    }

    public func fileURL(for item: HistoryItem) -> URL {
        directory.appending(path: item.fileName)
    }

    /// The capture as it was taken, kept beside it once it has been marked up. No `.json` suffix, so
    /// listing the history never mistakes it for a record.
    public func originalURL(for item: HistoryItem) -> URL {
        directory.appending(path: "\(item.fileName).original")
    }

    /// The marks on a marked-up capture, so they stay editable.
    public func annotationsURL(for item: HistoryItem) -> URL {
        directory.appending(path: "\(item.fileName).annotations")
    }

    /// Whether the capture has been marked up and its original kept.
    public func hasOriginal(_ item: HistoryItem) -> Bool {
        let original = originalURL(for: item)
        return FileManager.default.fileExists(atPath: original.path(percentEncoded: false)) && isCompanion(original)
    }

    /// Older renders of imported images could encode the display's guessed DPI.
    /// A retained original with no DPI cannot establish a scale for the edited pixels.
    @concurrent public func canUseRenditionDPI(for item: HistoryItem) async -> Bool {
        guard item.sourcePath != nil, item.pixelsPerPoint == nil, hasOriginal(item) else { return true }
        let url = originalURL(for: item)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        return ImageLoader.pixelsPerPoint(of: source) != nil
    }

    /// Shows a marked-up picture in place of the capture, keeping the original (the first time) and the
    /// marks beside it. `pixelsPerPoint` is kept as the capture's scale when given: the editor's resize scales
    /// it with the picture, and every reader of the record (saving at 1×, dragging out, pins, printing) goes
    /// by it. Returns the record with the new size.
    @discardableResult
    public func replaceImage(
        of item: HistoryItem, with data: Data, pixelWidth: Int, pixelHeight: Int, annotations: Data, pixelsPerPoint: Double? = nil
    ) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let item = try currentItem(matching: item)
        guard isCompanion(originalURL(for: item)), isCompanion(annotationsURL(for: item)) else { throw CocoaError(.fileWriteFileExists) }
        let firstEdit = !hasOriginal(item)
        if firstEdit {
            try FileManager.default.copyItem(at: fileURL(for: item), to: originalURL(for: item))
        }
        try data.write(to: fileURL(for: item), options: .atomic)
        try annotations.write(to: annotationsURL(for: item), options: .atomic)
        return try updated(
            item, pixelWidth: pixelWidth, pixelHeight: pixelHeight, duration: item.duration, pixelsPerPoint: pixelsPerPoint,
            usesOrientedOriginal: firstEdit && item.sourcePath != nil ? true : item.usesOrientedOriginal
        )
    }

    /// Puts a turned, flipped, or scaled picture in place of a capture that has never been edited. Unlike
    /// `replaceImage` it keeps no original and no marks: the new picture is the capture, so the editor, a
    /// restore, and Revert all see it. Turns and flips can be reversed. Scaling discards detail. A capture that has an
    /// original (marked up, cropped, or put on a background) is refused, since its original and its marks
    /// would go on showing the picture as it was. `pixelsPerPoint` is kept as the capture's scale when given
    /// (1 after scaling to one pixel per point). Returns the record with the new size.
    @discardableResult
    public func replacePicture(of item: HistoryItem, with data: Data, pixelWidth: Int, pixelHeight: Int, pixelsPerPoint: Double? = nil) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let item = try currentItem(matching: item)
        guard !hasOriginal(item) else { throw PictureError.hasOriginal }
        let sidecar = sidecarURL(forFileName: item.fileName)
        let prior = try Data(contentsOf: sidecar)
        var revised = item
        do {
            try AtomicFileCopy.stage(at: fileURL(for: item), checkCancellation: {}) { stage in
                try data.write(to: stage)
                revised = try updated(item, pixelWidth: pixelWidth, pixelHeight: pixelHeight, duration: item.duration, pixelsPerPoint: pixelsPerPoint)
            }
        } catch {
            if revised != item { try prior.write(to: sidecar, options: .atomic) }
            throw error
        }
        return revised
    }

    public enum PictureError: Error, Equatable, Sendable {
        /// The capture was edited, and its original and marks are kept beside it.
        case hasOriginal
    }

    /// Puts the capture back as it was taken and forgets its marks. `pixelsPerPoint` is kept as the capture's
    /// scale when given: a resize that was undone in the editor has put it back. Returns the record with the
    /// original's size; unchanged when it was never marked up.
    @discardableResult
    public func restoreOriginal(of item: HistoryItem, pixelsPerPoint: Double? = nil) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let item = try currentItem(matching: item)
        guard hasOriginal(item) else { return item }
        let original = originalURL(for: item)
        let size = CGImageSourceCreateWithURL(original as CFURL, nil).flatMap(Self.pixelSize(of:))
        _ = try FileManager.default.replaceItemAt(fileURL(for: item), withItemAt: original)
        // The original carries the date it was taken: dated now, the file reads as changed to what judges by its date (a
        // converted copy made of the marked picture, a pin of it).
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: fileURL(for: item).path(percentEncoded: false))
        removeCompanion(annotationsURL(for: item))
        return try updated(
            item, pixelWidth: size?.width ?? item.pixelWidth, pixelHeight: size?.height ?? item.pixelHeight, duration: item.duration,
            pixelsPerPoint: pixelsPerPoint
        )
    }

    /// Keeps an edited recording, the file at `edited` (moved in), in place of the recording, keeping the
    /// recording as it was made beside it the first time. Returns the record with the new size and length.
    @discardableResult
    public func replaceRecording(of item: HistoryItem, withFileAt edited: URL, pixelWidth: Int, pixelHeight: Int, duration: TimeInterval) throws -> HistoryItem {
        try replaceMovie(of: item, with: edited, pixelWidth: pixelWidth, pixelHeight: pixelHeight, duration: duration, studioMarker: nil)
    }

    /// Stage the movie beside its destination. Until its rename succeeds the previous movie stays in place,
    /// and a pending Studio export keeps either movie from being shared with the wrong settings.
    func replaceMovie(
        of item: HistoryItem, with movie: URL, pixelWidth: Int, pixelHeight: Int, duration: TimeInterval,
        studioMarker: (url: URL, pending: URL, data: Data)?
    ) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let item = try currentItem(matching: item)
        let manager = FileManager.default, destination = fileURL(for: item)
        guard movie.standardizedFileURL != destination.standardizedFileURL,
              try movie.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw CocoaError(.fileReadUnknown) }
        var revised = item
        var undo: [(url: URL, prior: Data?)] = []
        var newPending: URL?
        do {
            try AtomicFileCopy.perform(from: movie, to: destination, copy: { source, staging in
                try manager.moveItem(at: source, to: staging)
                if let marker = studioMarker {
                    _ = try Self.exists(marker.url, regular: true)
                    let interrupted = try Self.exists(marker.pending, regular: true)
                    try marker.data.write(to: marker.pending, options: .atomic)
                    if !interrupted { newPending = marker.pending }
                } else if !hasOriginal(item) {
                    let original = originalURL(for: item)
                    guard isCompanion(original) else { throw CocoaError(.fileWriteFileExists) }
                    try manager.copyItem(at: destination, to: original)
                    undo.append((original, nil))
                }
                let record = sidecarURL(forFileName: item.fileName)
                undo.append((record, try Data(contentsOf: record)))
                revised = try updated(item, pixelWidth: pixelWidth, pixelHeight: pixelHeight, duration: duration)
            })
        } catch {
            var restored = true
            func restore(_ url: URL, prior: Data?) {
                do {
                    if let prior {
                        if (try? Data(contentsOf: url)) != prior { try prior.write(to: url, options: .atomic) }
                    } else if unlink(url.path(percentEncoded: false)) != 0, errno != ENOENT {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                } catch {
                    restored = false
                    Log.history.error("Could not restore movie sidecar \(url.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .private)")
                }
            }
            for (url, prior) in undo.reversed() { restore(url, prior: prior) }
            // A failed retry cannot vouch for an export interrupted before this attempt.
            if restored, let newPending { restore(newPending, prior: nil) }
            throw error
        }
        // The movie has changed. Publish its marker and clear the pending state in a single rename.
        // On failure keep the new record and pending file so a fresh export can finish the repair.
        if let marker = studioMarker, rename(marker.pending.path(percentEncoded: false), marker.url.path(percentEncoded: false)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return revised
    }

    /// Puts a recording back as it was made. Returns the record with its size and length then; unchanged
    /// when it was never edited.
    @discardableResult
    @concurrent public func restoreRecording(of item: HistoryItem) async throws -> HistoryItem {
        try Task.checkCancellation()
        // AVFoundation needs the extension. Probe a private copy so neither file changes during the awaits.
        let original = originalURL(for: item)
        let staged = directory.appending(path: ".ohmyshot-restore-\(UUID()).\(fileURL(for: item).pathExtension)")
        defer { try? FileManager.default.removeItem(at: staged) }
        let (current, revision) = try mutations.withLock { () -> (HistoryItem, String?) in
            let current = try currentItem(matching: item)
            guard hasOriginal(current) else { return (current, nil) }
            let revision = try ExportedFiles.revision(of: original)
            try FileManager.default.copyItem(at: original, to: staged)
            return (current, revision)
        }
        guard let revision else { return current }
        let asset = AVURLAsset(url: staged)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let width: Int, height: Int
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            guard let w = Int(exactly: abs(shown.width).rounded()), w > 0,
                  let h = Int(exactly: abs(shown.height).rounded()), h > 0 else { throw CocoaError(.fileReadCorruptFile) }
            (width, height) = (w, h)
        } else {
            guard Self.isAudio(staged), try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            (width, height) = (current.pixelWidth, current.pixelHeight)
        }
        return try mutations.withLock {
            try Task.checkCancellation()
            let latest = try currentItem(matching: current)
            guard latest.effectiveContentRevision == current.effectiveContentRevision, hasOriginal(latest),
                  try ExportedFiles.revision(of: original) == revision else { throw CocoaError(.fileReadUnknown) }
            let restored = try replaceRecording(of: latest, withFileAt: staged, pixelWidth: width, pixelHeight: height, duration: duration)
            removeCompanion(original)
            return restored
        }
    }

    /// Keeps the marked-up picture as the capture and lets the original and the marks go: the marks can
    /// no longer be changed.
    public func flatten(_ item: HistoryItem) {
        beginWrite()
        defer { endWrite() }
        guard (try? currentItem(matching: item)) != nil else { return }
        removeEditExtras(of: item)
    }

    /// A new revision for each image or recording edit, including undo and same-size edits. Whether it is
    /// a favorite is read from the record as it is now: `item` may be from before it was added or taken out, as an
    /// editor's is.
    func updated(
        _ item: HistoryItem, pixelWidth: Int, pixelHeight: Int, duration: TimeInterval?, pixelsPerPoint: Double? = nil,
        usesOrientedOriginal: Bool? = nil
    ) throws -> HistoryItem {
        let item = try currentItem(matching: item)
        var updated = HistoryItem(
            id: item.id, kind: item.kind, createdAt: item.createdAt, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            appName: item.appName, fileName: item.fileName, duration: duration, pixelsPerPoint: pixelsPerPoint ?? item.pixelsPerPoint,
            windowTitle: item.windowTitle, isTemplateNamed: item.isTemplateNamed,
            favorite: item.favorite, output: item.output, clipboardFormat: item.clipboardFormat,
            area: item.area,
            sourcePath: item.sourcePath, contentRevision: UUID()
        )
        updated.usesOrientedOriginal = usesOrientedOriginal ?? item.usesOrientedOriginal
        updated.savedCopy = item.savedCopy
        updated.savedRevision = item.savedRevision
        try writeRecord(updated)
        return updated
    }

    /// Imports predating suffix normalization can themselves be named like a companion.
    func isCompanion(_ url: URL) -> Bool {
        (try? Self.exists(sidecarURL(forFileName: url.lastPathComponent), checkingCompanion: true)) == false
    }

    private func removeCompanion(_ url: URL) {
        guard isCompanion(url) else { return }
        _ = unlink(url.path(percentEncoded: false))
    }

    private func removeEditExtras(of item: HistoryItem) {
        removeCompanion(originalURL(for: item))
        removeCompanion(annotationsURL(for: item))
    }

    private func removeExtras(of item: HistoryItem) {
        removeEditExtras(of: item)
        let studio = studioURL(for: item)
        if isCompanion(studio) { try? FileManager.default.removeItem(at: studio) }
    }

    /// Moves a file into the history under `name` (made unique, its extension kept) and returns its record:
    /// for recordings, which are written to disk while they run and are never loaded whole. A staged Studio
    /// project moves with its movie before the record is published. A single file can itself be the
    /// last step of the commit, so a replay never leaves its source without a readable record.
    public func add(
        movingFileAt source: URL,
        name: String = "OhMyShot",
        kind: HistoryItem.Kind,
        pixelWidth: Int,
        pixelHeight: Int,
        appName: String?,
        duration: TimeInterval? = nil,
        pixelsPerPoint: Double? = nil,
        windowTitle: String? = nil,
        isTemplateNamed: Bool? = nil,
        date: Date = .now,
        movingStudioAt studio: URL? = nil
    ) throws -> HistoryItem {
        try add(
            name: name, fileExtension: source.pathExtension, kind: kind, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            appName: appName, duration: duration, pixelsPerPoint: pixelsPerPoint, windowTitle: windowTitle, isTemplateNamed: isTemplateNamed,
            date: date, movingStudioAt: studio, recordFirst: studio == nil
        ) { try Self.moveCapture(from: source, to: $0) } undoWrite: { try FileManager.default.moveItem(at: $0, to: source) }
    }

    /// Publish the whole file at once, without replacing a file that appeared after the name was reserved.
    /// For a different volume, keep the source until a complete sibling can be renamed into place.
    private static func moveCapture(from source: URL, to destination: URL) throws {
        guard source.isFileURL, destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let from = source.path(percentEncoded: false), path = destination.path(percentEncoded: false)
        guard !from.contains("\0"), !path.contains("\0") else { throw CocoaError(.fileWriteInvalidFileName) }
        if renamex_np(from, path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == EXDEV else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        let manager = FileManager.default
        let staged = destination.deletingLastPathComponent().appending(path: ".ohmyshot-import-\(UUID())")
        defer { try? manager.removeItem(at: staged) }
        try manager.copyItem(at: source, to: staged)
        try manager.moveItem(at: staged, to: destination)
        do {
            try manager.removeItem(at: source)
        } catch {
            Log.history.error("Kept an extra source copy after saving the capture: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Where `add(movingFileAt:…, orSavingInto:)` put a file.
    public enum Moved: Equatable, Sendable {
        /// In History, with this record.
        case history(HistoryItem)
        /// In the folder, as this file: History couldn't take it.
        case folder(URL)
    }

    /// `add(movingFileAt:…)` for a file nothing else keeps and nothing could make again, as a saved replay is (its
    /// seconds are gone from the buffer): when History can't take it (its record can't be written, on a full disk say),
    /// it is moved into `folder` instead, under `name` made unique as a saved copy's is, as Save would save it from
    /// History, rather than handed back to be deleted. When it can't go there either, it stays where it is, which is
    /// logged, and History's error is thrown.
    public func add(
        movingFileAt source: URL, name: String, kind: HistoryItem.Kind, pixelWidth: Int, pixelHeight: Int, appName: String?,
        duration: TimeInterval?, pixelsPerPoint: Double?, orSavingInto folder: URL
    ) throws -> Moved {
        do {
            return .history(try add(
                movingFileAt: source, name: name, kind: kind, pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: appName,
                duration: duration, pixelsPerPoint: pixelsPerPoint
            ))
        } catch {
            let manager = FileManager.default
            // Never fall back if there is no longer a source to move.
            guard manager.fileExists(atPath: source.path(percentEncoded: false)) else { throw error }
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = ImageExporter.availableURL(
                    in: folder, name: name.replacingOccurrences(of: "/", with: "-"), fileExtension: source.pathExtension
                )
                try manager.moveItem(at: source, to: destination)
                Log.history.error("History couldn't take \(destination.lastPathComponent, privacy: .private), so it was saved to the folder: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                return .folder(destination)
            } catch let saving {
                Log.history.error("\(source.path(percentEncoded: false), privacy: .private) stays where it is: History couldn't take it (\(Log.kind(of: error), privacy: .public)), nor the folder (\(Log.kind(of: saving), privacy: .public), \(saving.localizedDescription, privacy: .private))")
                throw error
            }
        }
    }

    /// Copies a picture or a recording of the user's into the history under its own name, leaving the file where it
    /// is: the URL API's `add-quick-access-overlay`. A movie or a GIF is kept as a recording, with its size and
    /// length; anything else must be a picture ImageIO reads. Runs off the caller's actor: a movie on another drive takes
    /// as long to copy as to read.
    @concurrent public func add(copyOf source: URL, date: Date = .now) async throws -> HistoryItem {
        let kind: HistoryItem.Kind
        let size: (width: Int, height: Int)
        var ext = source.pathExtension.lowercased()
        var duration: TimeInterval?
        if Self.isMovie(source) {
            let asset = AVURLAsset(url: source)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            kind = .recording
            size = (Int(abs(shown.width).rounded()), Int(abs(shown.height).rounded()))
            duration = try await asset.load(.duration).seconds
        } else {
            guard let picture = CGImageSourceCreateWithURL(source as CFURL, nil), let found = Self.pixelSize(of: picture),
                  let imageExtension = ExportedFiles.imageFileExtension(for: picture, preserving: ext) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            ext = imageExtension
            kind = ext == "gif" ? .recording : .screenshot
            size = found
            if kind == .recording { duration = Self.gifDuration(of: picture) }
        }
        // A large file can be on another volume. Copy it before taking the mutation lock.
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appending(path: ".ohmyshot-import-\(UUID())")
        defer { try? manager.removeItem(at: staged) }
        try manager.copyItem(at: source.resolvingSymlinksInPath(), to: staged)
        try Task.checkCancellation()
        return try add(
            name: source.deletingPathExtension().lastPathComponent, fileExtension: ext, kind: kind,
            pixelWidth: size.width, pixelHeight: size.height, appName: nil, duration: duration,
            sourcePath: source.path(percentEncoded: false), date: date
        ) { try manager.moveItem(at: staged, to: $0) }
    }

    /// A picture's first image's size in pixels, turned upright as it is shown.
    private static func pixelSize(of source: CGImageSource) -> (width: Int, height: Int)? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        return ImageLoader.orientedPixelSize(in: properties)
    }

    /// How long a GIF plays once: its frames' delays added up.
    private static func gifDuration(of source: CGImageSource) -> TimeInterval {
        (0..<CGImageSourceGetCount(source)).reduce(0) { total, index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
            return total + delay
        }
    }

    /// Editable sources accompanying an already rendered picture. Only the rendered PNG is
    /// published as the main file. Readers cannot discover the record until all three writes succeed.
    public struct EditablePicture: Sendable {
        public let original: Data
        public let annotations: Data

        public init(original: Data, annotations: Data) {
            self.original = original
            self.annotations = annotations
        }
    }

    /// Stores encoded image data under `name` (made unique) and returns its record. The file keeps a
    /// readable name, so dragging it out or revealing it shows the same name a saved copy would have.
    public func add(
        data: Data,
        name: String = "OhMyShot",
        fileExtension: String,
        kind: HistoryItem.Kind,
        pixelWidth: Int,
        pixelHeight: Int,
        appName: String?,
        duration: TimeInterval? = nil,
        pixelsPerPoint: Double? = nil,
        windowTitle: String? = nil,
        isTemplateNamed: Bool? = nil,
        area: RememberedArea? = nil,
        date: Date = .now,
        editable: EditablePicture? = nil
    ) throws -> HistoryItem {
        try add(
            name: name, fileExtension: fileExtension, kind: kind, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            appName: appName, duration: duration, pixelsPerPoint: pixelsPerPoint, windowTitle: windowTitle, isTemplateNamed: isTemplateNamed,
            area: area, date: date, editable: editable
        ) { try data.write(to: $0, options: .atomic) }
    }

    /// An empty sidecar claims a name exclusively. For a single moved file, fill in that record before
    /// the move. Listing requires both files and orphan cleanup holds the same mutation lock. For a
    /// capture with companions, publish the record last and use `undoWrite` if publication fails.
    private func add(
        name: String, fileExtension: String, kind: HistoryItem.Kind, pixelWidth: Int, pixelHeight: Int, appName: String?,
        duration: TimeInterval?, pixelsPerPoint: Double? = nil, windowTitle: String? = nil, isTemplateNamed: Bool? = nil,
        area: RememberedArea? = nil, sourcePath: String? = nil, date: Date, editable: EditablePicture? = nil, movingStudioAt studio: URL? = nil,
        recordFirst: Bool = false, writeFile: (URL) throws -> Void, undoWrite: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = name.replacingOccurrences(of: "/", with: "-")
        let ext = fileExtension.replacingOccurrences(of: "/", with: "-")
        let companions = ["original", "annotations", "text", "studio"]
        guard !companions.contains(ext.lowercased()), ext.lowercased() != "json",
              !base.contains("\0"), !ext.contains("\0") else { throw CocoaError(.fileWriteInvalidFileName) }
        let longest = studio != nil ? ".studio" : kind == .recording ? ".original" : ".annotations"
        let limit = Int(NAME_MAX) - longest.utf8.count - ext.utf8.count - 1
        var number = 0
        while true {
            number += 1
            let suffix = number == 1 ? "" : " (\(number))"
            guard limit > suffix.utf8.count else { throw CocoaError(.fileWriteInvalidFileName) }
            let stem = FilenameTemplate.cut(base, toBytes: limit - suffix.utf8.count)
            let fileName = "\(stem)\(suffix).\(ext)"
            let url = directory.appending(path: fileName)
            guard try !Self.exists(url), try !companions.contains(where: {
                try Self.exists(url.appendingPathExtension($0), checkingCompanion: true)
            }) else { continue }
            let record = sidecarURL(forFileName: fileName)
            do {
                try Data().write(to: record, options: .withoutOverwriting)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
            let item = HistoryItem(
                kind: kind, createdAt: date, pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: appName, fileName: fileName,
                duration: duration, pixelsPerPoint: pixelsPerPoint, windowTitle: windowTitle, isTemplateNamed: isTemplateNamed,
                area: area, sourcePath: sourcePath
            )
            do {
                if recordFirst { try writeRecordData(JSONEncoder.records.encode(item), record) }
                try writeFile(url)
            } catch {
                try? manager.removeItem(at: record)
                throw error
            }
            if recordFirst {
                fileNames.withLock { $0[item.id] = fileName }
                return item
            }
            var stagedExtras: [URL] = []
            var installedStudio: URL?
            do {
                if let studio {
                    guard try studio.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw CocoaError(.fileReadCorruptFile) }
                    let destination = studioURL(for: item)
                    try manager.moveItem(at: studio, to: destination)
                    installedStudio = destination
                }
                if let editable {
                    let original = originalURL(for: item)
                    let annotations = annotationsURL(for: item)
                    try editable.original.write(to: original, options: .withoutOverwriting)
                    stagedExtras.append(original)
                    try editable.annotations.write(to: annotations, options: .withoutOverwriting)
                    stagedExtras.append(annotations)
                }
                try writeRecord(item)
                return item
            } catch {
                for url in stagedExtras { try? manager.removeItem(at: url) }
                if let installedStudio, let studio {
                    do {
                        try manager.moveItem(at: installedStudio, to: studio)
                    } catch {
                        Log.history.error("Could not return the staged Studio project: \(error.localizedDescription, privacy: .private)")
                    }
                }
                do {
                    try undoWrite(url)
                } catch let undo {
                    Log.history.error("\(url.path(percentEncoded: false), privacy: .private) stays in History without a record: \(Log.kind(of: undo), privacy: .public), \(undo.localizedDescription, privacy: .private)")
                }
                try? manager.removeItem(at: record)
                throw error
            }
        }
    }

    /// Every item, newest first.
    public func items() -> [HistoryItem] {
        (try? readItems(checkCancellation: {})) ?? []
    }

    /// Directory enumeration and sidecar decoding for an open history window. Work stays off its actor
    /// and cancellation stops before reading the next file; a cancelled listing is never a partial list.
    @concurrent public func loadItems() async -> [HistoryItem] {
        (try? readItems()) ?? []
    }

    private func visitItems(
        checkCancellation: () throws -> Void, sweepingOrphansExcept held: Set<UUID>? = nil,
        verifyingPreview: Bool = false, _ visit: (HistoryItem) throws -> Void
    ) throws {
        try checkCancellation()
        let names: [String]
        do {
            names = try listDirectory(directory.path(percentEncoded: false))
        } catch let error as CocoaError where verifyingPreview && (error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile) {
            return
        }
        if let held {
            try sweepOrphans(in: names, keeping: held, checkCancellation: checkCancellation)
        }
        for name in names where name.hasSuffix(".json") {
            try checkCancellation()
            let url = directory.appending(path: name)
            let item: HistoryItem
            if verifyingPreview {
                // Orphaned metadata doesn't count. A failed read beside a present capture cannot mean zero.
                guard try Self.exists(url.deletingPathExtension(), regular: true) else { continue }
                item = try readRecord(at: url)
            } else {
                guard let record = recordWithPrimary(at: url) else { continue }
                item = record
            }
            try visit(item)
        }
        try checkCancellation()
    }

    private func sweepOrphans(in names: [String], keeping held: Set<UUID>, checkCancellation: () throws -> Void) throws {
        let suffixes = [".original", ".annotations", ".text", ".json"]
        let candidates = Set(names.compactMap { name in
            suffixes.first(where: name.hasSuffix).map { String(name.dropLast($0.count)) }
        }).subtracting(names)
        for name in candidates where !name.isEmpty {
            try checkCancellation()
            removeOrphanedSidecars(for: name, keeping: held)
        }
    }

    private func removeOrphanedSidecars(for name: String, keeping: Set<UUID>) {
        let primary = directory.appending(path: name)
        mutations.withLock {
            guard stableRecordRevision != nil, (try? Self.exists(primary)) == false else { return }
            let sidecar = sidecarURL(forFileName: name)
            let item = record(at: sidecar)
            if let item {
                guard !keeping.contains(item.id) else { return }
            } else {
                guard (try? Self.exists(sidecar)) == false else { return }
            }
            for suffix in ["original", "annotations", "text"] {
                removeCompanion(primary.appendingPathExtension(suffix))
            }
            if let item, !hasStudioProject(item), isCompanion(sidecar), unlink(sidecar.path(percentEncoded: false)) == 0 {
                fileNames.withLock { $0[item.id] = nil }
            }
        }
    }

    func readItems(checkCancellation: () throws -> Void = Task.checkCancellation, sweepingOrphansExcept held: Set<UUID>? = nil) throws -> [HistoryItem] {
        var items: [HistoryItem] = []
        var indices: [UUID: Int] = [:]
        var ambiguous: Set<UUID> = []
        try visitItems(checkCancellation: checkCancellation, sweepingOrphansExcept: held) { item in
            if let index = indices[item.id] {
                // A restored backup may contain two correctly named records claiming the same ID.
                // Present a stable representative regardless of directory order, but never expire either.
                if ambiguous.insert(item.id).inserted {
                    Log.history.error("Multiple captures claim the same history ID: \(item.id, privacy: .private)")
                }
                if item.fileName < items[index].fileName { items[index] = item }
            } else {
                indices[item.id] = items.count
                items.append(item)
            }
        }
        if held != nil, !ambiguous.isEmpty { items.removeAll { ambiguous.contains($0.id) } }
        fileNames.withLock { names in
            for item in items { names[item.id] = item.fileName }
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    /// The capture with `id`: from its own sidecar when its file name is known, as it is for every capture written or
    /// listed since launch; otherwise from the whole history, which a listing takes tens of milliseconds over
    /// (Docs/perf.md › Main-thread work after a capture).
    public func item(id: UUID) -> HistoryItem? {
        if let name = fileNames.withLock({ $0[id] }), let item = item(fileName: name), item.id == id,
           FileManager.default.fileExists(atPath: fileURL(for: item).path(percentEncoded: false)) {
            return item
        }
        return items().first { $0.id == id }
    }

    /// The record whose file is `url`; nil for a file outside the history folder. Reads that record's sidecar alone, not
    /// the whole folder's, since it is asked at the moment a drag begins.
    public func item(forFileAt url: URL) -> HistoryItem? {
        func path(_ url: URL) -> String {
            var path = url.resolvingSymlinksInPath().path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        let fileName = url.lastPathComponent
        guard
            path(url.deletingLastPathComponent()) == path(directory),
            let item = record(at: sidecarURL(forFileName: fileName)),
            item.fileName == fileName,
            FileManager.default.fileExists(atPath: fileURL(for: item).path(percentEncoded: false))
        else { return nil }
        return item
    }

    func currentItem(matching item: HistoryItem) throws -> HistoryItem {
        guard let current = self.item(forFileAt: fileURL(for: item)), current.id == item.id, current.fileName == item.fileName,
              try Self.exists(fileURL(for: current), regular: true) else { throw CocoaError(.fileNoSuchFile) }
        return current
    }

    /// A missing recovery target can authorize discarding the last copy of a draft. Only a complete,
    /// unambiguous lookup may report absence. Keep the name reserved until the caller finishes its commit.
    package func withRecoveryItem<T>(id: UUID, _ body: (HistoryItem?) throws -> T) throws -> T {
        try mutations.withLock {
            let names = Set(try listDirectory(directory.path(percentEncoded: false)))
            var found: HistoryItem?
            var incomplete = false
            for name in names {
                let url = directory.appending(path: name)
                if name.hasSuffix(".json") {
                    guard let item = record(at: url) else {
                        incomplete = true
                        continue
                    }
                    guard item.id == id else { continue }
                    let primary = fileURL(for: item)
                    guard found == nil, item.kind == .recording, Self.isMovie(primary),
                          try Self.exists(primary, regular: true),
                          FileManager.default.isReadableFile(atPath: primary.path(percentEncoded: false))
                    else { throw CocoaError(.fileReadUnknown) }
                    found = item
                } else if Self.isMovie(url), !names.contains(name + ".json") {
                    incomplete = true
                }
            }
            guard found != nil || !incomplete else { throw CocoaError(.fileReadUnknown) }
            return try body(found)
        }
    }

    /// The newest screenshot, or nil when the history holds none: a recording is newer than it, perhaps, but is
    /// no picture to mark up.
    public func latestScreenshot() -> HistoryItem? {
        items().first { $0.kind == .screenshot }
    }

    /// Menu validation only needs to know whether a screenshot exists. Visit names in ascending order
    /// so that the first valid record per ID is the same representative `readItems` keeps for duplicate IDs.
    public func hasScreenshot() -> Bool {
        let revision = directoryRevision
        if let revision, let hint = screenshotHint.withLock({ $0 }), hint.revision == revision,
           hint.recordings.allSatisfy({ RegularFileStamp($0.url) == $0.stamp }),
           hint.unavailable.allSatisfy({ recordWithPrimary(at: $0) == nil }) {
            guard let candidate = hint.candidate else { return false }
            if let item = recordWithPrimary(at: sidecarURL(forFileName: candidate.name)),
               item.id == candidate.id, item.kind == .screenshot { return true }
        }

        guard let names = screenshotCandidates() else { return false }
        var seen: Set<UUID> = []
        var recordings: [(URL, RegularFileStamp)]? = []
        var unavailable: [URL] = []
        var candidate: (String, UUID)?
        for name in names {
            let url = sidecarURL(forFileName: name)
            let stamp = RegularFileStamp(url)
            guard let item = recordWithPrimary(at: url) else {
                // Retry a damaged or orphaned record without decoding every unchanged recording again.
                unavailable.append(url)
                continue
            }
            guard seen.insert(item.id).inserted else {
                recordings = nil
                continue
            }
            if item.kind == .screenshot {
                candidate = (item.fileName, item.id)
                break
            }
            if let stamp { recordings?.append((url, stamp)) } else { recordings = nil }
        }
        if let revision, let recordings, directoryRevision == revision {
            let hint = ScreenshotHint(revision: revision, recordings: recordings, unavailable: unavailable, candidate: candidate)
            screenshotHint.withLock { $0 = hint }
        }
        return candidate != nil
    }

    private var directoryRevision: RegularFileStamp.Revision? {
        var info = stat()
        guard lstat(directory.path(percentEncoded: false), &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return .init(device: info.st_dev, file: info.st_ino, changedSeconds: info.st_ctimespec.tv_sec, changedNanos: info.st_ctimespec.tv_nsec)
    }

    /// Only decode sidecar names. A folder with 5,000 captures can also have tens of thousands
    /// of pictures, annotations, and text files that menu validation never needs.
    private func screenshotCandidates() -> [String]? {
        guard let folder = opendir(directory.path(percentEncoded: false)) else { return nil }
        defer { closedir(folder) }
        let suffix = ".json".utf8
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(folder) else { return errno == 0 ? names.sorted() : nil }
            let count = Int(entry.pointee.d_namlen)
            guard count > suffix.count else { continue }
            withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                let filename = bytes.prefix(count)
                guard filename.suffix(suffix.count).elementsEqual(suffix),
                      let name = String(validating: filename.dropLast(suffix.count), as: UTF8.self) else { return }
                names.append(name)
            }
        }
    }

    /// The record of the capture whose file is `fileName`, read from its own sidecar: for what is asked often
    /// (a card's menu, VoiceOver's actions), which should not read the whole history.
    public func item(fileName: String) -> HistoryItem? {
        record(at: sidecarURL(forFileName: fileName))
    }

    public func delete(_ item: HistoryItem) {
        deleteIfPresent(item)
    }

    /// Remove only the capture that still owns this name. A locked primary stays listed with its
    /// editable sources so a later pass can retry. A missing primary can still have a record to clean.
    @discardableResult
    public func deleteIfPresent(_ item: HistoryItem) -> Bool {
        beginWrite()
        defer { endWrite() }
        let sidecar = sidecarURL(forFileName: item.fileName)
        guard let current = record(at: sidecar), current.id == item.id, current.fileName == item.fileName, isCompanion(sidecar) else { return false }
        let primary = fileURL(for: item)
        do {
            try removePrimary(primary)
        } catch {
            guard (try? Self.exists(primary)) == false else {
                Log.history.error("Could not delete capture: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }
        removeExtras(of: item)
        removeCompanion(textURL(for: item))
        guard unlink(sidecar.path(percentEncoded: false)) == 0 || errno == ENOENT else { return false }
        fileNames.withLock { $0[item.id] = nil }
        return true
    }

    /// Moves the capture to the Trash, where it can still be recovered, and forgets it. A Studio recording's
    /// `.studio` project bundle is moved to the Trash beside it rather than deleted permanently. `trash` takes each
    /// file away: the app erases them instead while Settings › General › Deleting says so.
    public func moveToTrash(
        _ item: HistoryItem, expectedPrimary: RegularFileStamp? = nil,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        beginWrite()
        defer { endWrite() }
        // A staged deletion names the version that the user saw. Another surface may
        // have saved an edit under this same ID while Undo was still available.
        let expected = item.effectiveContentRevision
        let item = try currentItem(matching: item)
        guard item.effectiveContentRevision == expected else { throw CocoaError(.fileWriteFileExists) }
        guard isCompanion(sidecarURL(forFileName: item.fileName)) else { throw CocoaError(.fileReadUnknown) }
        // A Finder replacement or an in-place edit can leave the JSON revision untouched.
        // Recheck inside the mutation lock, immediately before either destructive callback.
        let primary = fileURL(for: item)
        if let expectedPrimary, RegularFileStamp(primary) != expectedPrimary { throw CocoaError(.fileWriteFileExists) }
        try trash(primary)
        let studio = studioURL(for: item)
        if isCompanion(studio), FileManager.default.fileExists(atPath: studio.path(percentEncoded: false)) {
            try trash(studio)
        }
        fileNames.withLock { $0[item.id] = nil }
        // The Trash keeps the capture (and any Studio project) as it was last shown; the original, the marks, and its text go with the record.
        removeEditExtras(of: item)
        removeCompanion(textURL(for: item))
        removeCompanion(sidecarURL(forFileName: item.fileName))
    }

    public func deleteAll() {
        items().forEach(delete)
    }

    /// Record the exact published movie, independently of whether automatic uploads
    /// are enabled today. Edits create a new revision without this authorization.
    public func rememberOrdinaryRecording(_ item: HistoryItem, movie: RegularFileStamp, studio: Bool) throws {
        beginWrite()
        defer { endWrite() }
        var current = try currentItem(matching: item)
        guard current.media == .movie, current.effectiveContentRevision == item.effectiveContentRevision,
              RegularFileStamp(fileURL(for: current)) == movie,
              hasStudioProject(current) == studio, !studio || studioMovieProject(of: current) != nil
        else { throw CocoaError(.fileReadUnknown) }
        guard !current.isOrdinaryRecording(movie: movie, studio: studio) else { return }
        current.ordinaryRecording = .init(revision: current.effectiveContentRevision, movie: movie, studio: studio)
        try writeRecord(current)
    }

    /// Adds the capture to Favorites, which Keep captures doesn't take away, or takes it out of them; returns its record
    /// as written. The record is read as it is now, so nothing else in it goes back; a capture no longer in the history
    /// throws.
    @discardableResult
    public func setFavorite(_ favorite: Bool, of item: HistoryItem) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let current = try currentItem(matching: item)
        let updated = current.favoriting(favorite)
        if updated != current { try writeRecord(updated) }
        return updated
    }

    /// Persists a custom capture shortcut's output profile on the capture's latest sidecar record.
    @discardableResult
    public func setOutputProfile(_ output: ScreenshotOutput, clipboardFormat: ClipboardFormat, of item: HistoryItem) throws -> HistoryItem {
        beginWrite()
        defer { endWrite() }
        let current = try currentItem(matching: item)
        let updated = current.withOutputProfile(output, clipboardFormat: clipboardFormat)
        if updated != current { try writeRecord(updated) }
        return updated
    }

    /// Record only the identity captured before publication. A late export cannot authorize
    /// replacement for a newer edit or for an unrelated file now occupying that name.
    public func setSavedCopy(_ copy: HistoryItem.SavedCopy?, of item: HistoryItem) throws {
        beginWrite()
        defer { endWrite() }
        var current = try currentItem(matching: item)
        guard current.effectiveContentRevision == item.effectiveContentRevision else { throw HistoryImageBatch.Failure.changed }
        current.savedCopy = copy
        current.savedRevision = copy == nil ? nil : item.effectiveContentRevision
        try writeRecord(current)
    }

    /// The items older than the retention allows, except those in `keeping` (captures still on screen as
    /// Quick Access cards) and favorites. With history off, that is everything else, favorites too.
    public func expired(retention: HistoryRetention, keeping: Set<UUID> = [], now: Date = .now) -> [HistoryItem] {
        readExpired(retention: retention, keeping: keeping, now: now, checkCancellation: {})
    }

    /// `expired(retention:keeping:now:)`, listed off the caller's actor: after every capture, where a listing on the
    /// main actor took 17 ms with 300 captures and 280 ms with 5,000 (Docs/perf.md). The caller deletes; what it lists
    /// may have changed by then (see `CaptureRetention.removeExpired`).
    @concurrent public func loadExpired(retention: HistoryRetention, keeping: Set<UUID> = [], now: Date = .now) async -> [HistoryItem] {
        readExpired(retention: retention, keeping: keeping, now: now, checkCancellation: Task.checkCancellation)
    }

    private func readExpired(
        retention: HistoryRetention, keeping: Set<UUID>, now: Date, checkCancellation: () throws -> Void
    ) -> [HistoryItem] {
        // Forever still cleans up orphaned sidecars. Avoid decoding and sorting an unbounded history after each capture.
        do {
            if retention == .forever {
                try checkCancellation()
                let names = try listDirectory(directory.path(percentEncoded: false))
                try sweepOrphans(in: names, keeping: keeping, checkCancellation: checkCancellation)
                return []
            }
            let items = try readItems(checkCancellation: checkCancellation, sweepingOrphansExcept: keeping)
            return Self.expired(items, retention: retention, keeping: keeping, now: now)
        } catch {
            return []
        }
    }

    /// A zero applies without confirmation, so discard it if a hold was released or a record was written during the scan.
    @MainActor public func loadRetentionPreview(
        retention: HistoryRetention, keeping: @MainActor () -> Set<UUID> = { [] }, now: Date = .now
    ) async -> RetentionPreviewCounts? {
        if retention == .forever { return Task.isCancelled ? nil : RetentionPreviewCounts(count: 0, favorites: 0) }
        let held = keeping(), revision = stableRecordRevision
        guard let counts = await countExpired(retention: retention, keeping: held, now: now), !Task.isCancelled else { return nil }
        if counts.count == 0 {
            guard let revision, held.isSubset(of: keeping()), revision == stableRecordRevision else { return nil }
        }
        return counts
    }

    @concurrent private func countExpired(retention: HistoryRetention, keeping: Set<UUID>, now: Date) async -> RetentionPreviewCounts? {
        var count = 0, favorites = 0
        var seen: Set<UUID> = []
        do {
            try visitItems(checkCancellation: Task.checkCancellation, verifyingPreview: true) { item in
                guard seen.insert(item.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
                guard Self.isExpired(item, retention: retention, keeping: keeping, now: now) else { return }
                count += 1
                if item.isFavorite { favorites += 1 }
            }
        } catch {
            return nil
        }
        return RetentionPreviewCounts(count: count, favorites: favorites)
    }

    /// Of `expired`, listed off the main actor for a check made at `checkedAt`, the captures to delete now: none that
    /// something holds now (`held`, asked again after the listing), and none newer than the check. With history off
    /// every capture not held is expired, so a capture taken, or put back on a card, while the listing ran must not go.
    public static func removable(_ expired: [HistoryItem], held: Set<UUID>, checkedAt: Date) -> [HistoryItem] {
        expired.filter { !held.contains($0.id) && $0.createdAt <= checkedAt }
    }

    /// Of the captures listed as expired at `now`, those still expired as their records are now: one deleted since, one
    /// whose file another capture has taken, and one added to Favorites since stay.
    public func stillExpired(_ listed: [HistoryItem], retention: HistoryRetention, now: Date) -> [HistoryItem] {
        guard retention != .forever else { return [] }
        let current = listed.compactMap { listed in item(forFileAt: fileURL(for: listed)).flatMap { $0.id == listed.id ? $0 : nil } }
        return Self.expired(current, retention: retention, keeping: [], now: now)
    }

    private static func expired(_ items: [HistoryItem], retention: HistoryRetention, keeping: Set<UUID>, now: Date) -> [HistoryItem] {
        items.filter { isExpired($0, retention: retention, keeping: keeping, now: now) }
    }

    private static func isExpired(_ item: HistoryItem, retention: HistoryRetention, keeping: Set<UUID>, now: Date) -> Bool {
        guard !keeping.contains(item.id) else { return false }
        guard let interval = retention.interval else { return true }
        return !item.isFavorite && now.timeIntervalSince(item.createdAt) > interval
    }

    /// Deletes the expired items. Returns how many were removed.
    @discardableResult
    public func removeExpired(retention: HistoryRetention, keeping: Set<UUID> = [], now: Date = .now) -> Int {
        let expired = expired(retention: retention, keeping: keeping, now: now)
        return mutations.withLock {
            stillExpired(expired, retention: retention, now: now).count(where: deleteIfPresent)
        }
    }

    /// The record of the capture whose file is `fileName`, beside it.
    private func sidecarURL(forFileName fileName: String) -> URL {
        directory.appending(path: "\(fileName).json")
    }

    /// Writes `item`'s record beside its file.
    private func writeRecord(_ item: HistoryItem) throws {
        try writeRecordData(JSONEncoder.records.encode(item), sidecarURL(forFileName: item.fileName))
        fileNames.withLock { $0[item.id] = item.fileName }
    }

    /// The record kept in the sidecar at `url`; nil when there is none, or it can't be read.
    private func record(at url: URL) -> HistoryItem? {
        try? readRecord(at: url)
    }

    private func recordWithPrimary(at url: URL) -> HistoryItem? {
        guard let item = record(at: url), FileManager.default.fileExists(atPath: fileURL(for: item).path(percentEncoded: false)) else { return nil }
        return item
    }

    private func readRecord(at url: URL) throws -> HistoryItem {
        let record = try JSONDecoder.records.decode(HistoryItem.self, from: Data(contentsOf: url))
        guard !record.fileName.isEmpty, record.fileName != ".", record.fileName != "..",
              !record.fileName.contains("\0"), record.fileName + ".json" == url.lastPathComponent else {
            Log.history.error("Ignoring a mismatched history record: \(url.lastPathComponent, privacy: .private)")
            throw CocoaError(.fileReadCorruptFile)
        }
        return record
    }

    /// FileManager.fileExists also returns false for some I/O errors and dangling links. Neither frees
    /// a name. A companion longer than the filesystem's name limit cannot already occupy that name.
    private static func exists(_ url: URL, regular: Bool = false, checkingCompanion: Bool = false) throws -> Bool {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else {
            let code = errno
            if code == ENOENT || (checkingCompanion && code == ENAMETOOLONG) { return false }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard !regular || (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        return true
    }

    /// Whether a history file is a movie, by its extension.
    public static func isMovie(_ url: URL) -> Bool {
        ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
    }

    /// The extensions of sound kept as a recording: Record Audio's M4A.
    public static let audioExtensions: Set<String> = ["m4a"]

    /// Whether a history file is sound alone, by its extension.
    public static func isAudio(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased())
    }

    /// Whether a history file is a recording, kept as a movie, a GIF, or sound alone, by its extension.
    public static func isRecording(_ url: URL) -> Bool {
        isMovie(url) || isAudio(url) || url.pathExtension.lowercased() == "gif"
    }
}
