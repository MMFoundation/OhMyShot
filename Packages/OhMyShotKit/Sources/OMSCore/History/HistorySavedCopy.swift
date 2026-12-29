import Darwin
import Foundation

extension HistoryItem {
    /// Keep only a leaf name. A History record must never direct an unattended write
    /// outside the current export folder. Save As and the working image are independent.
    public struct SavedCopy: Codable, Equatable, Sendable {
        private let name: String
        private let stamp: SavedFileStamp

        public init?(destination: URL, stagedAt staging: URL) {
            guard let stamp = SavedFileStamp(staging), stamp.canVerifyRename else { return nil }
            name = destination.lastPathComponent
            self.stamp = stamp
        }

        public func unchangedURL(in directory: URL) -> URL? {
            guard directory.isFileURL, stamp.canVerifyRename, !name.isEmpty, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\0") else { return nil }
            let file = directory.appending(component: name)
            return stamp.matches(file) ? file : nil
        }

        /// A nil result requests an ordinary new copy. A source validation failure or
        /// cancellation propagates to the caller and must never trigger another save.
        public func replace(
            at file: URL, with data: Data, isolation: isolated (any Actor)? = #isolation,
            validate: () throws -> Void
        ) async throws -> SavedCopy? {
            try Task.checkCancellation()
            guard file.lastPathComponent == name, let previous = RegularFileStamp(file), stamp.matches(file) else { return nil }
            let stage = file.deletingLastPathComponent().appending(path: ".ohmyshot-edit-\(UUID().uuidString)")
            guard let next = try await Self.prepare(data, at: stage, copyingAccessFrom: file) else { return nil }
            defer { next.removeIfUnchanged(stage) }
            try Task.checkCancellation()
            guard RegularFileStamp(file) == previous, next.stamp.matches(stage) else { return nil }
            try validate()
            try Task.checkCancellation()
            return try publish(next, from: stage, at: file)
        }

        private func removeIfUnchanged(_ file: URL) {
            if stamp.matches(file) { _ = unlink(file.path(percentEncoded: false)) }
        }

        private func publish(_ next: SavedCopy, from stage: URL, at file: URL) throws -> SavedCopy? {
            guard Self.exchange(stage, file) else { return nil }
            // After the swap the staging path holds the displaced file. Remove it
            // only if it is the exact version this edit was authorized to replace.
            if stamp.matches(stage), Self.sameAttributes(stage, file) {
                removeIfUnchanged(stage)
                return next
            }
            // An unrelated writer landed after validation. Put the displaced file
            // back unless the new output has itself been edited in the meantime.
            if next.stamp.matches(file), Self.exchange(stage, file) { return nil }
            try Self.recoverDisplacedFile(stage, beside: file)
            throw CocoaError(.fileWriteFileExists)
        }

        private static func exchange(_ first: URL, _ second: URL) -> Bool {
            renamex_np(first.path(percentEncoded: false), second.path(percentEncoded: false), UInt32(RENAME_SWAP)) == 0
        }

        /// Two concurrent edits left neither path safe to replace. Keep both in the
        /// export folder and report failure instead of confirming the editor can close.
        private static func recoverDisplacedFile(_ stage: URL, beside file: URL) throws {
            let recovery = file.deletingLastPathComponent().appending(path: "\(UUID().uuidString).\(file.pathExtension)")
            guard renamex_np(stage.path(percentEncoded: false), recovery.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0
            else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }

        /// Apply the destination's owner, mode and ACL before writing any picture bytes.
        /// Reject a read-only file, link or unsupported permission transfer.
        @concurrent private static func prepare(_ data: Data, at stage: URL, copyingAccessFrom file: URL) async throws -> SavedCopy? {
            let source = open(file.path(percentEncoded: false), O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { return nil }
            defer { close(source) }
            guard let attributes = Attributes(source) else { return nil }
            let destination = open(stage.path(percentEncoded: false), O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard destination >= 0 else { return nil }
            var keep = false
            defer {
                if !keep, Self.owns(destination, path: stage) { _ = unlink(stage.path(percentEncoded: false)) }
                close(destination)
            }
            guard attributes.apply(from: source, to: destination) else { return nil }
            try Task.checkCancellation()
            let handle = FileHandle(fileDescriptor: destination, closeOnDealloc: false)
            try handle.write(contentsOf: data)
            guard let result = SavedCopy(destination: file, stagedAt: stage), Self.owns(destination, path: stage) else { return nil }
            keep = true
            return result
        }

        private static func owns(_ fd: Int32, path: URL) -> Bool {
            var opened = stat(), current = stat()
            guard fstat(fd, &opened) == 0, lstat(path.path(percentEncoded: false), &current) == 0 else { return false }
            return opened.st_dev == current.st_dev && opened.st_ino == current.st_ino
        }

        private static func sameAttributes(_ first: URL, _ second: URL) -> Bool {
            let a = open(first.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard a >= 0 else { return false }
            defer { close(a) }
            let b = open(second.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard b >= 0 else { return false }
            defer { close(b) }
            guard let attributes = Attributes(a) else { return false }
            return Attributes(b) == attributes
        }

        private struct Attributes: Equatable {
            private static let tagsKey = "com.apple.metadata:_kMDItemUserTags"
            let tags: Data?
            let owner: uid_t
            let group: gid_t
            let mode: mode_t
            let acl: String

            init?(_ fd: Int32) {
                var info = stat()
                guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else { return nil }
                owner = info.st_uid
                group = info.st_gid
                mode = info.st_mode
                do { tags = try Self.readTags(fd) } catch { return nil }
                guard let list = acl_get_fd(fd) else {
                    guard errno == ENOENT else { return nil }
                    acl = ""
                    return
                }
                defer { acl_free(UnsafeMutableRawPointer(list)) }
                guard let text = acl_to_text(list, nil) else { return nil }
                defer { acl_free(text) }
                acl = String(cString: text)
            }

            // Keep Finder tags without transferring cached previews of the old pixels.
            private static func readTags(_ fd: Int32) throws -> Data? {
                let count = fgetxattr(fd, tagsKey, nil, 0, 0, 0)
                if count < 0, errno == ENOATTR { return nil }
                guard (0...65536).contains(count) else { throw CocoaError(.fileReadUnknown) }
                var bytes = Data(count: count)
                let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, tagsKey, $0.baseAddress, count, 0, 0) }
                guard read == count else { throw CocoaError(.fileReadUnknown) }
                return bytes
            }

            func apply(from source: Int32, to destination: Int32) -> Bool {
                guard fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_SECURITY)) == 0 else { return false }
                if let tags {
                    let result = tags.withUnsafeBytes { fsetxattr(destination, Self.tagsKey, $0.baseAddress, $0.count, 0, 0) }
                    guard result == 0 else { return false }
                }
                return Attributes(destination) == self
            }
        }
    }
}
