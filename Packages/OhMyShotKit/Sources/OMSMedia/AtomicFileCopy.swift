import Darwin
import Foundation

/// Saves a movie or other file without removing the user's previous copy before the new one is complete.
/// The staging file is a sibling of the destination, so the final rename stays on one filesystem.
public enum AtomicFileCopy {
    @concurrent
    public static func copy(from source: URL, to destination: URL) async throws {
        try perform(from: source, to: destination, copy: { try FileManager.default.copyItem(at: $0, to: $1) }, checkCancellation: {
            try Task.checkCancellation()
        })
    }

    /// Protect both the source path and the file it reads through a symbolic link. A separate destination
    /// symlink can be replaced safely because the final rename replaces that link itself.
    public static func refuseSaving(over source: URL?, at destination: URL) throws {
        guard let source else { return }
        let resolved = source.resolvingSymlinksInPath()
        guard isSameFile(source, destination) || (resolved != source && isSameFile(resolved, destination)) else { return }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
    }

    /// Whether `first` and `second` are one file now, however the folders on their way are written, and in either letter
    /// case on a disk that ignores case; a link to a file is a file of its own. False when either is missing.
    public static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        guard let one = identifier(of: first), let other = identifier(of: second) else { return false }
        return one.isEqual(other)
    }

    private static func identifier(of url: URL) -> (any NSObjectProtocol)? {
        let file = url.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: url.lastPathComponent)
        return try? file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
    }

    /// The copy boundary is injectable for partial-write and cancellation tests; the commit always uses
    /// the filesystem's atomic rename, including when a destination already exists.
    public static func perform(
        from source: URL, to destination: URL,
        copy: (URL, URL) throws -> Void,
        checkCancellation: () throws -> Void = {}
    ) throws {
        guard source.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try stage(at: destination, checkCancellation: checkCancellation) { stage in try copy(source, stage) }
    }

    public static func stage(at destination: URL, checkCancellation: () throws -> Void, write: (URL) throws -> Void) throws {
        guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try checkCancellation()
        let staging = destination.deletingLastPathComponent().appending(path: ".ohmyshot-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(staging)
        try checkCancellation()
        try commit(staging, to: destination)
    }

    /// Validate and publish on the caller's actor without suspending between them. A producer may
    /// suspend for a large copy or for on-device OCR between pages.
    public static func stageAsync(
        at destination: URL, isolation: isolated (any Actor)? = #isolation,
        validate: () throws -> Void, write: @Sendable (URL) async throws -> Void
    ) async throws {
        guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try Task.checkCancellation()
        let staging = destination.deletingLastPathComponent().appending(path: ".ohmyshot-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try await write(staging)
        try Task.checkCancellation()
        try validate()
        try Task.checkCancellation()
        try commit(staging, to: destination)
    }

    private static func commit(_ staging: URL, to destination: URL) throws {
        let result = staging.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return Int32(EINVAL) }
                return Darwin.rename(from, to) == 0 ? 0 : errno
            }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
    }
}
