import Darwin
import Foundation

/// A fresh identity for a regular file. An in-place edit can preserve both size and modification date.
public struct RegularFileStamp: Codable, Equatable, Sendable {
    public var size: Int
    public var modified: TimeInterval
    struct Revision: Codable, Equatable, Sendable {
        let device: Int32
        let file: UInt64
        let changedSeconds: Int
        let changedNanos: Int
    }
    var revision: Revision?

    /// Older History text records contained only these two fields.
    public init(size: Int, modified: TimeInterval) {
        self.size = size
        self.modified = modified
    }

    public init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path(percentEncoded: false), &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        self.init(size: Int(info.st_size), modified: modified - Date.timeIntervalBetween1970AndReferenceDate)
        revision = .init(device: info.st_dev, file: info.st_ino, changedSeconds: info.st_ctimespec.tv_sec, changedNanos: info.st_ctimespec.tv_nsec)
    }
}
