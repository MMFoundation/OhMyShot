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

/// An exported file can gain Finder tags without changing its contents. Other users of
/// RegularFileStamp (including History's working files) keep the strict ctime check.
public struct SavedFileStamp: Codable, Equatable, Sendable {
    private let stamp: RegularFileStamp
    private let generation: UInt32?

    /// Renaming the file may change ctime, so a strict stamp alone cannot verify a swap.
    var canVerifyRename: Bool { generation != nil }

    public init?(_ url: URL) {
        guard let stamp = RegularFileStamp(url) else { return nil }
        self.stamp = stamp
        generation = Self.writeGeneration(at: url)
        guard RegularFileStamp(url) == stamp else { return nil }
    }

    public func matches(_ url: URL) -> Bool {
        guard let current = RegularFileStamp(url) else { return false }
        if current == stamp { return true }
        guard let generation, let original = stamp.revision, let now = current.revision,
              original.device == now.device, original.file == now.file,
              current.size == stamp.size, current.modified == stamp.modified,
              Self.writeGeneration(at: url) == generation else { return false }
        return RegularFileStamp(url) == current
    }

    /// getattrlist(2) guarantees equal nonzero counts for the same object mean unchanged data.
    /// A mapped file or an unsupported volume may return zero or omit the attribute. Neither
    /// authorizes a changed stamp. This reads metadata only, even for long recordings.
    private static func writeGeneration(at url: URL) -> UInt32? {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        let count = attrgroup_t(ATTR_CMN_GEN_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | count
        var result = (length: UInt32(0), returned: attribute_set_t(), generation: UInt32(0))
        let size = MemoryLayout.size(ofValue: result)
        let flags = UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlist(url.path(percentEncoded: false), &request, &result, size, flags) == 0,
              result.length == size, result.returned.commonattr & count != 0, result.generation != 0 else { return nil }
        return result.generation
    }
}
