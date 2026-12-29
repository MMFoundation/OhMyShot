import Darwin
import Foundation
import Testing
@testable import OMSCore

struct QuickAccessSavedFileTests {
    /// Finder tags the file seconds after it is written; a card that took that for a change saved a second copy as it closed.
    @Test func aCardsCopyStaysSavedAsFinderTagsIt() throws {
        let copy = FileManager.default.temporaryDirectory.appending(path: "QuickAccessSavedFileTests-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: copy) }
        try Data([1]).write(to: copy)
        let before = try #require(RegularFileStamp(copy))
        let saved = QuickAccessItem.SavedFile(copy)
        #expect(setxattr(copy.path(percentEncoded: false), "com.apple.lastuseddate#PS", [1, 2], 2, 0, 0) == 0)
        #expect(RegularFileStamp(copy) != before)
        #expect(saved.validatedURL == copy)
        try Data([1, 2]).write(to: copy)
        #expect(saved.validatedURL == nil)
    }

    /// Keep the byte count and mtime identical. Both a write-only file and a recording
    /// larger than the former digest limit must stop being eligible for deletion.
    @Test(arguments: [1, (64 << 20) + 1])
    func anInPlaceEditWithRestoredDatesIsNotTheCardsCopy(size: Int) throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let path = file.path(percentEncoded: false)
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, size == 1 ? 0o200 : 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(ftruncate(fd, off_t(size)) == 0)
        let times = [timespec(tv_sec: 1234567890, tv_nsec: 0), timespec(tv_sec: 1234567890, tv_nsec: 0)]
        try #require(futimens(fd, times) == 0)
        let saved = QuickAccessItem.SavedFile(file)
        let before = try #require(RegularFileStamp(file))
        #expect(saved.validatedURL == file)
        try #require(pwrite(fd, [UInt8(42)], 1, off_t(size - 1)) == 1)
        try #require(futimens(fd, times) == 0)
        let after = try #require(RegularFileStamp(file))
        #expect(before.size == after.size && before.modified == after.modified)
        #expect(saved.validatedURL == nil)
    }

    /// A writable mapping makes the filesystem's data generation indeterminate.
    /// Two unavailable generations must never authorize an inode change.
    @Test func anUnknownGenerationRequiresTheOriginalStamp() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1]).write(to: file)
        let path = file.path(percentEncoded: false)
        let fd = open(path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        let bytes = try #require(mmap(nil, 1, PROT_WRITE | PROT_READ, MAP_SHARED, fd, 0))
        try #require(bytes != MAP_FAILED)
        defer { munmap(bytes, 1) }
        let saved = QuickAccessItem.SavedFile(file)
        #expect(saved.validatedURL == file)
        try #require(setxattr(path, "com.apple.lastuseddate#PS", [1, 2], 2, 0, 0) == 0)
        #expect(saved.validatedURL == nil)
    }

    @Test func aReplacementOrSymlinkIsNotTheCardsCopy() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let other = file.appendingPathExtension("old")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: other)
        }
        try Data([1]).write(to: file)
        let saved = QuickAccessItem.SavedFile(file)
        try FileManager.default.moveItem(at: file, to: other)
        try FileManager.default.copyItem(at: other, to: file)
        #expect(saved.validatedURL == nil)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        #expect(saved.validatedURL == nil)
    }
}
