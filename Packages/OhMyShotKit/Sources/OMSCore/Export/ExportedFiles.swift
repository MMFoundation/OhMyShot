import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// The files screenshots are handed over as where nothing is saved: dragged out of a card or History, uploaded,
/// returned to a Shortcut. A capture in the history is a PNG as it was taken; when Settings ask for another
/// format, or for the picture to be changed, a converted copy is made in the caches and that is handed over. It
/// keeps the capture's name, so every way out names it alike.
public enum ExportedFiles {
    /// Where converted copies are kept.
    public static var standardFolder: URL {
        AppFolders.caches.appending(path: "Exports", directoryHint: .isDirectory)
    }

    /// How long a converted copy stays: an upload can be retried, and a drag's target may take the file later.
    public static let lifetime: TimeInterval = 3 * 24 * 3600

    /// Consumers can edit a file they received. Only reuse a copy we published and can still identify.
    /// Eviction or relaunch costs a fresh copy, without keeping a growing index of old exports.
    private struct Cache {
        var writers: [UUID: [String]] = [:]
        var copies: [URL: RegularFileStamp] = [:]

        mutating func remember(_ copy: URL) throws {
            guard let stamp = RegularFileStamp(copy) else { throw CocoaError(.fileReadUnknown) }
            if copies.count >= 2_048, copies[copy] == nil { copies.remove(at: copies.startIndex) }
            copies[copy] = stamp
        }

        mutating func reuse(_ copy: URL) -> Bool {
            guard let stamp = copies[copy], RegularFileStamp(copy) == stamp else {
                copies[copy] = nil
                return false
            }
            // A deferred drag should still have days before the next sweep can remove its file.
            guard Date.now.timeIntervalSinceReferenceDate - stamp.modified > lifetime / 2 else { return true }
            do {
                try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: copy.path(percentEncoded: false))
                try remember(copy)
                return true
            } catch { return false }
        }
    }

    /// A sweep may run while a copy still has its source's timestamp or before its first write.
    private static let cache = Mutex(Cache())

    private static func beginWriting(in directory: URL) throws -> UUID {
        let id = UUID()
        try cache.withLock { state in
            // Resolve only after mkdir. The enumerator may use a different spelling
            // of the cache root, e.g. /private/var for /var.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            state.writers[id] = directory.resolvingSymlinksInPath().pathComponents
        }
        return id
    }

    private static func endWriting(_ id: UUID) {
        cache.withLock { $0.writers[id] = nil }
    }

    private static func write(_ data: Data, to destination: URL) throws {
        _ = try publish(to: destination) { temporary in
            try data.write(to: temporary, options: .withoutOverwriting)
            return true
        }
    }

    /// Keep large writes outside the lock. Publish and record their identity together, or use a
    /// concurrent writer's verified copy. A stale cache entry is replaced atomically.
    private static func publish(to destination: URL, prepare: (URL) throws -> Bool) throws -> Bool {
        let directory = destination.deletingLastPathComponent()
        let id = try beginWriting(in: directory)
        defer { endWriting(id) }
        let temporary = directory.appending(path: ".\(UUID().uuidString).tmp")
        var moved = false
        defer { if !moved { try? FileManager.default.removeItem(at: temporary) } }
        guard try prepare(temporary) else { return false }
        moved = try cache.withLock { state in
            if state.reuse(destination) { return false }
            guard rename(temporary.path(percentEncoded: false), destination.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try state.remember(destination)
            return true
        }
        return true
    }

    /// Whether a file is a picture that `ScreenshotOutput` applies to: recordings, movies and GIFs alike, are not.
    public static func isPicture(_ url: URL) -> Bool {
        guard url.isFileURL, !HistoryStore.isRecording(url) else { return false }
        if ImageLoader.canLoad(url) { return true }
        // Older URL imports could keep an arbitrary suffix, including no suffix at all.
        guard let ext = detectedImageExtension(of: url) else { return false }
        return ext.lowercased() != "gif"
    }

    static func imageFileExtension(for source: CGImageSource, preserving ext: String) -> String? {
        guard let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String), type.conforms(to: .image) else { return nil }
        if !ext.isEmpty, UTType(filenameExtension: ext) == type { return ext }
        return type.preferredFilenameExtension
    }

    private static func detectedImageExtension(of url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return imageFileExtension(for: source, preserving: url.pathExtension)
    }

    /// The editor writes a lossless PNG at the capture's stable path. Keep an imported JPEG or HEIC's
    /// extension only while the file still contains that format, including after Revert.
    public static func unchangedFileExtension(of source: URL) -> String {
        let ext = source.pathExtension
        guard source.isFileURL, !HistoryStore.isRecording(source), ext.lowercased() != "png" else { return ext }
        return detectedImageExtension(of: source) ?? ext
    }

    private static func unchangedFileName(of source: URL) -> String {
        let ext = unchangedFileExtension(of: source)
        guard ext != source.pathExtension else { return source.lastPathComponent }
        return source.deletingPathExtension().appendingPathExtension(ext).lastPathComponent
    }

    /// The file to hand over for the capture at `source`: the capture itself when Settings leave it as it is (or
    /// it is no picture), else its converted copy of the capture as it is now, made now unless it is there.
    ///
    /// Each copy is kept in a folder for the revision of the capture it was read from (`revision(of:)`), and is
    /// written there only when the capture was the same after it was read as before: a copy that took long, and was
    /// read before the capture last changed (marks kept, a redaction), is never handed over for the picture as it is
    /// now, nor can it replace the copy of it, however late it ends.
    /// - Parameters:
    ///   - pixelsPerPoint: the capture's scale, which 1× needs.
    ///   - name: the file's name without its extension; the capture's own by default.
    public static func file(
        for source: URL, pixelsPerPoint: Double?, output: ScreenshotOutput, name: String? = nil, in folder: URL = standardFolder
    ) throws -> URL {
        try file(for: source, pixelsPerPoint: pixelsPerPoint, output: output, name: name, in: folder, afterReading: {})
    }

    /// `file(for:…)`, with `afterReading` run once the capture is read and converted, before it is looked at again: a
    /// test holds a conversion there while the capture changes.
    static func file(
        for source: URL, pixelsPerPoint: Double?, output: ScreenshotOutput, name: String?, in folder: URL, afterReading: () -> Void
    ) throws -> URL {
        guard !output.isUnchanged, isPicture(source) else {
            if unchangedFileExtension(of: source) != source.pathExtension { return try stagedCopy(of: source, in: folder) }
            return source
        }
        let directory = folder
            .appending(path: "\(output.cacheKey)-\(pixelsPerPoint.map { String($0) } ?? "unknown")", directoryHint: .isDirectory)
            .appending(path: Self.tag(of: source), directoryHint: .isDirectory)
        let fileName = "\(name ?? source.deletingPathExtension().lastPathComponent).\(output.format.fileExtension)"
        // A capture that changed while it was read is read again, a few times at most.
        for _ in 0..<3 {
            let revision = try revision(of: source)
            let destination = directory.appending(path: revision, directoryHint: .isDirectory).appending(path: fileName)
            if reused(destination) { return destination }
            let encoded = try PictureExport.encode(fileAt: source, pixelsPerPoint: pixelsPerPoint, output: output)
            afterReading()
            guard try self.revision(of: source) == revision else { continue }
            try write(encoded.data, to: destination)
            return destination
        }
        throw CocoaError(.fileReadUnknown)
    }

    /// The same off the main actor, for a capture too large to convert between two frames.
    @concurrent
    public static func fileOffMain(
        for source: URL, pixelsPerPoint: Double?, output: ScreenshotOutput, name: String? = nil, in folder: URL = standardFolder
    ) async throws -> URL {
        try file(for: source, pixelsPerPoint: pixelsPerPoint, output: output, name: name, in: folder)
    }

    // MARK: Handing over

    /// An independent, disposable file for an editable or deferred consumer, never the original or a reusable export.
    public static func disposableCopy(of source: URL, in folder: URL = standardFolder) throws -> URL {
        let manager = FileManager.default, original = try regularFile(at: source)
        let directory = folder.appending(path: "Handoffs", directoryHint: .isDirectory).appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let id = try beginWriting(in: directory)
        defer { endWriting(id) }
        do {
            let copy = directory.appending(path: unchangedFileName(of: source))
            try manager.copyItem(at: original, to: copy)
            try manager.setAttributes([.modificationDate: Date.now], ofItemAtPath: copy.path(percentEncoded: false))
            return copy
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    /// A revision-keyed staged copy of `source`, reused while `source` stays unchanged so off-main
    /// pre-staging makes later drags and shares instant without blocking the main thread.
    public static func stagedCopy(of source: URL, in folder: URL = standardFolder) throws -> URL {
        let original = try regularFile(at: source)
        let directory = folder
            .appending(path: "Handoffs", directoryHint: .isDirectory)
            .appending(path: Self.tag(of: original), directoryHint: .isDirectory)
        for _ in 0..<3 {
            let rev = try revision(of: original)
            let destination = directory.appending(path: rev, directoryHint: .isDirectory).appending(path: unchangedFileName(of: source))
            if reused(destination) { return destination }
            if try publishStagedCopy(from: original, to: destination, expectedRevision: rev) { return destination }
        }
        throw CocoaError(.fileReadUnknown)
    }

    @concurrent
    public static func stagedCopyOffMain(of source: URL, in folder: URL = standardFolder) async throws -> URL {
        try stagedCopy(of: source, in: folder)
    }

    private static func regularFile(at source: URL) throws -> URL {
        let original = source.resolvingSymlinksInPath()
        guard source.isFileURL, try original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnknown)
        }
        return original
    }

    private static func publishStagedCopy(from original: URL, to destination: URL, expectedRevision: String) throws -> Bool {
        try publish(to: destination) { temp in
            try FileManager.default.copyItem(at: original, to: temp)
            guard try revision(of: original) == expectedRevision else { return false }
            try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: temp.path(percentEncoded: false))
            return true
        }
    }

    /// The file to hand over for the capture at `source`, as `file(for:…)` makes it, or why the copy Settings ask for
    /// could not be made. The capture itself goes only when nothing is asked of it, never in place of a copy that failed:
    /// one asked for with a watermark, in another format, at 1×, in sRGB, or with a border must not leave without them.
    public static func handOver(
        _ source: URL, pixelsPerPoint: Double?, output: ScreenshotOutput, in folder: URL = standardFolder
    ) -> Result<URL, ExportFailure> {
        Result { try file(for: source, pixelsPerPoint: pixelsPerPoint, output: output, in: folder) }.mapError { .converting($0) }
    }

    /// Several captures' files at once (Capture History's Copy of a selection), each as `handOver` makes it, or the
    /// first failure: none of them goes when one could not be made.
    @concurrent
    public static func handOver(
        _ captures: [(url: URL, pixelsPerPoint: Double?)], output: ScreenshotOutput, in folder: URL = standardFolder
    ) async -> Result<[URL], ExportFailure> {
        var files: [URL] = []
        for capture in captures {
            switch handOver(capture.url, pixelsPerPoint: capture.pixelsPerPoint, output: output, in: folder) {
            case .success(let file): files.append(file)
            case .failure(let failure): return .failure(failure)
            }
        }
        return .success(files)
    }

    /// The file an upload sends for a capture whose bytes were read when it was asked for (see `file(forPicture:…)`), or
    /// why it could not be made: bytes that are no picture, or a copy that could not be written.
    @concurrent
    public static func handOver(
        pictureData data: Data, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput, in folder: URL = standardFolder
    ) async -> Result<URL, ExportFailure> {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil).flatMap({ ImageLoader.orientedImage(from: $0) }) else {
            return .failure(.converting(ImageExporter.ExportError.cannotRead))
        }
        return Result { try file(forPicture: image, named: name, pixelsPerPoint: pixelsPerPoint, output: output, in: folder) }
            .mapError { .converting($0) }
    }

    /// A picture in memory made into a file named `name`, for an upload, which may be retried long after the capture's
    /// own file is gone: it is in a folder of its own, since a later picture of the same name must not replace it.
    public static func file(
        forPicture image: CGImage, hdr: CGImage? = nil, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput, in folder: URL = standardFolder
    ) throws -> URL {
        let encoded = try PictureExport.encode(image, pixelsPerPoint: pixelsPerPoint, hdr: hdr, output: output)
        let directory = folder
            .appending(path: "\(output.cacheKey)-picture", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let destination = directory.appending(path: "\(name).\(encoded.fileExtension)")
        try write(encoded.data, to: destination)
        return destination
    }

    /// The file a capture's pin hands over when its capture's file no longer holds its picture (the capture gone from the
    /// history, or changed since it was pinned): the pin's own picture, as `picture` draws it to leave the app, written as
    /// `output` says and named `name`. Drags reuse the same copy for a given pin revision and output profile.
    /// Only a missing or unverifiable copy calls `picture`. If drawing throws, nothing is written in its place.
    public static func file(
        forPin id: UUID, revision: UInt64 = 0, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput, in folder: URL = standardFolder,
        picture: () throws -> CGImage
    ) throws -> URL {
        let pinFolder = revision == 0 ? id.uuidString : "\(id.uuidString)-\(revision)"
        let directory = folder
            .appending(path: "\(output.cacheKey)-pin", directoryHint: .isDirectory)
            .appending(path: pinFolder, directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for file in files where (file as NSString).pathExtension == output.format.fileExtension {
            let kept = directory.appending(path: file)
            if reused(kept) { return kept }
        }
        let encoded = try PictureExport.encode(try picture(), pixelsPerPoint: pixelsPerPoint, output: output)
        let destination = directory.appending(path: "\(name).\(encoded.fileExtension)")
        try write(encoded.data, to: destination)
        return destination
    }

    /// How many of the clipboard's copies are kept: the last few batches, which an app slow to paste, or a clipboard
    /// manager, may still name. An older one goes as a new one is made, so copying again and again does not fill the
    /// caches.
    public static let clipboardFilesKept = 5

    /// Sequence numbers are local to the clipboard folder and survive clock changes and relaunches.
    private static let deliveryLock = Mutex(())

    /// A picture in memory made into a file named `name`, for the clipboard's file. Each is in a folder of its own
    /// under `Clipboard`, which holds only the last few, so uploads (see `file(forPicture:…)`) never lose theirs to it.
    public static func file(
        forClipboard image: CGImage, hdr: CGImage? = nil, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput,
        png: Data? = nil, in folder: URL = standardFolder
    ) throws -> URL {
        try clipboardFile(image, hdr: hdr, named: name, pixelsPerPoint: pixelsPerPoint, output: output, png: png, in: folder).keep()
    }

    /// Keep the previous pasteboard's files until the replacement is actually accepted.
    @concurrent
    public static func withClipboardFile(
        _ image: CGImage, hdr: CGImage? = nil, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput,
        png: Data? = nil, in folder: URL = standardFolder, publish: @MainActor @Sendable (URL) throws -> Bool
    ) async throws -> Bool {
        let batch = try clipboardFile(image, hdr: hdr, named: name, pixelsPerPoint: pixelsPerPoint, output: output, png: png, in: folder)
        return try await batch.deliver(publish)
    }

    private static func clipboardFile(
        _ image: CGImage, hdr: CGImage?, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput,
        png: Data?, in folder: URL
    ) throws -> ClipboardBatch<URL> {
        try clipboardBatch(in: folder) { directory in
            // Use the exact bytes offered as public.png, including the original DPI, when no conversion is needed.
            if output.isUnchanged, let png {
                let file = directory.appending(path: "\(name).png")
                try png.write(to: file, options: .atomic)
                return file
            }
            let encoded = try PictureExport.encode(image, pixelsPerPoint: pixelsPerPoint, hdr: hdr, output: output)
            let file = directory.appending(path: "\(name).\(encoded.fileExtension)")
            try encoded.data.write(to: file, options: .atomic)
            return file
        }
    }

    /// A multi-selection counts as a single copy. Never expose the live file, even when there is no conversion.
    /// Separate subfolders keep two files with the same base name distinct after format conversion.
    public static func filesForClipboard(
        _ captures: [(URL, Double?, ScreenshotOutput)], in folder: URL = standardFolder
    ) throws -> [URL] {
        try clipboardFiles(captures, in: folder).keep()
    }

    /// Revalidate the selection and offer the whole batch together on the main actor.
    @concurrent
    public static func withClipboardFiles(
        _ captures: [(URL, Double?, ScreenshotOutput)], in folder: URL = standardFolder,
        publish: @MainActor @Sendable ([URL]) throws -> Bool
    ) async throws -> Bool {
        let batch = try clipboardFiles(captures, in: folder)
        return try await batch.deliver(publish)
    }

    private static func clipboardFiles(
        _ captures: [(URL, Double?, ScreenshotOutput)], in folder: URL
    ) throws -> ClipboardBatch<[URL]> {
        try clipboardBatch(in: folder) { directory in
            try captures.enumerated().map { index, capture in
                try Task.checkCancellation()
                let (url, scale, output) = capture
                let target = directory.appending(path: String(index), directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                if output.isUnchanged || !isPicture(url) {
                    let file = target.appending(path: unchangedFileName(of: url))
                    try FileManager.default.copyItem(at: regularFile(at: url), to: file)
                    try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path(percentEncoded: false))
                    return file
                }
                let encoded = try PictureExport.encode(fileAt: url, pixelsPerPoint: scale, output: output)
                let file = target.appending(path: "\(url.deletingPathExtension().lastPathComponent).\(encoded.fileExtension)")
                try encoded.data.write(to: file, options: .atomic)
                return file
            }
        }
    }

    private struct ClipboardBatch<Value: Sendable> {
        let id: UUID
        let directory: URL
        let value: Value

        func keep() -> Value {
            markDelivered()
            finish(delivered: true)
            return value
        }

        func deliver(_ publish: @MainActor @Sendable (Value) throws -> Bool) async throws -> Bool {
            var delivered = false
            defer { finish(delivered: delivered) }
            delivered = try await MainActor.run {
                try Task.checkCancellation()
                guard try publish(value) else { return false }
                // Record the order on the pasteboard's actor. Background cleanups may finish out of order.
                markDelivered()
                return true
            }
            return delivered
        }

        private func markDelivered() {
            // A missing marker excludes this batch from pruning, even in another app instance.
            deliveryLock.withLock { _ in
                guard let previous = deliveries(in: directory.deletingLastPathComponent()) else { return }
                let last = previous.map(\.order).max() ?? 0
                guard last < UInt64.max else { return }
                try? Data(String(last + 1).utf8).write(to: directory.appending(path: ".delivered"), options: .atomic)
            }
        }

        private func finish(delivered: Bool) {
            defer { endWriting(id) }
            guard delivered else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            removeOlderBatches(in: directory.deletingLastPathComponent())
        }
    }

    private static func clipboardBatch<Value: Sendable>(
        in folder: URL, write: (URL) throws -> Value
    ) throws -> ClipboardBatch<Value> {
        let clipboard = folder.appending(path: "Clipboard", directoryHint: .isDirectory)
        let directory = clipboard.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let id = try beginWriting(in: directory)
        do {
            return try ClipboardBatch(id: id, directory: directory, value: write(directory))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            endWriting(id)
            throw error
        }
    }

    @concurrent
    public static func fileOffMain(
        forClipboard image: CGImage, hdr: CGImage? = nil, named name: String, pixelsPerPoint: Double?, output: ScreenshotOutput,
        png: Data? = nil, in folder: URL = standardFolder
    ) async throws -> URL {
        try file(forClipboard: image, hdr: hdr, named: name, pixelsPerPoint: pixelsPerPoint, output: output, png: png, in: folder)
    }

    /// Takes away the copies nobody can still want, and the folders they leave empty.
    public static func removeOld(in folder: URL = standardFolder, now: Date = .now) {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return }
        var directories: [URL] = []
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]) else { continue }
            guard values.isRegularFile == true else {
                directories.append(url)
                continue
            }
            if let date = values.contentModificationDate, now.timeIntervalSince(date) > lifetime {
                let components = url.resolvingSymlinksInPath().pathComponents
                let path = url.path(percentEncoded: false)
                cache.withLock { state in
                    // Enumeration may have seen the old date just before a reuse refreshed it.
                    guard !state.writers.values.contains(where: { components.starts(with: $0) }),
                          let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                          attributes[.type] as? FileAttributeType == .typeRegular,
                          let written = attributes[.modificationDate] as? Date, now.timeIntervalSince(written) > lifetime else { return }
                    if unlink(path) == 0 { state.copies[url] = nil }
                }
            }
        }
        // Remove only empty folders, deepest first. rmdir checks emptiness and removes in one operation.
        for directory in directories.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            let components = directory.resolvingSymlinksInPath().pathComponents
            cache.withLock { state in
                guard !state.writers.values.contains(where: { components.starts(with: $0) || $0.starts(with: components) }) else { return }
                _ = rmdir(directory.path(percentEncoded: false))
            }
        }
    }

    private static func deliveries(in folder: URL) -> [(url: URL, order: UInt64, modified: TimeInterval)]? {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return folders.compactMap { directory in
            let marker = directory.appending(path: ".delivered")
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let stamp = RegularFileStamp(marker), stamp.size <= 20,
                  let data = try? Data(contentsOf: marker) else { return nil }
            // Legacy markers were empty and have only the filesystem date to order them by.
            guard let order = data.isEmpty ? 0 : UInt64(String(decoding: data, as: UTF8.self)) else { return nil }
            return (directory, order, stamp.modified)
        }
    }

    /// Keep the most recently delivered batches, regardless of preparation or cleanup order.
    private static func removeOlderBatches(in folder: URL) {
        guard let delivered = deliveries(in: folder) else { return }
        let sorted = delivered.sorted { first, second in
            first.order == second.order ? first.modified > second.modified : first.order > second.order
        }
        for old in sorted.dropFirst(clipboardFilesKept) {
            try? FileManager.default.removeItem(at: old.url)
        }
    }

    private static func reused(_ copy: URL) -> Bool {
        cache.withLock { $0.reuse(copy) }
    }

    /// Read fresh metadata in one call. An in-place edit can preserve both byte count and mtime.
    static func revision(of url: URL) throws -> String {
        var info = stat()
        let path = url.path(percentEncoded: false)
        guard stat(path, &info) == 0 else {
            let code = errno
            // ExportFailure distinguishes a missing capture from an unavailable output folder.
            if code == ENOENT { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: path]) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        let modified = info.st_mtimespec, changed = info.st_ctimespec
        return [UInt64(info.st_ino), UInt64(bitPattern: info.st_size),
                UInt64(truncatingIfNeeded: modified.tv_sec), UInt64(modified.tv_nsec),
                UInt64(truncatingIfNeeded: changed.tv_sec), UInt64(changed.tv_nsec)]
            .map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// A short name for a source file's place, so two captures with one name do not share a copy.
    private static func tag(of url: URL) -> String {
        String(cacheHash(url.standardizedFileURL.path(percentEncoded: false)), radix: 16)
    }

    /// FNV-1a over the original UTF-8 bytes keeps cache names stable across launches.
    static func cacheHash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
}
