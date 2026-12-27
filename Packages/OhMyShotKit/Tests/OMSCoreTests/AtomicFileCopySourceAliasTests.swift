import Foundation
import Testing
@testable import OMSCore

struct AtomicFileCopySourceAliasTests {
    @Test func sourceLinkProtectsBothTheLinkAndTheOriginalWhileAnotherLinkCanBeReplaced() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "AtomicFileCopySourceAlias-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let movie = folder.appending(path: "movie.mp4")
        let source = folder.appending(path: "source-link.mp4")
        let hardLink = folder.appending(path: "same-movie.mp4")
        let destination = folder.appending(path: "destination-link.mp4")
        let original = Data([1, 2, 3, 4])
        try original.write(to: movie)
        try files.createSymbolicLink(atPath: source.path, withDestinationPath: movie.lastPathComponent)
        try files.linkItem(at: movie, to: hardLink)
        try files.createSymbolicLink(at: destination, withDestinationURL: movie)
        for target in [source, movie, hardLink] {
            let failure = try #require(throws: (any Error).self) { try AtomicFileCopy.refuseSaving(over: source, at: target) }
            #expect((failure as NSError).domain == NSCocoaErrorDomain)
            #expect((failure as NSError).code == CocoaError.Code.fileWriteFileExists.rawValue)
            let outcome = await AtomicFileCopy.save(source, as: target)
            #expect(outcome.failure != nil && outcome.url == nil)
        }
        #expect(try Data(contentsOf: movie) == original)
        #expect(try Data(contentsOf: source) == original)
        #expect(try Data(contentsOf: hardLink) == original)
        #expect(try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)

        try AtomicFileCopy.refuseSaving(over: source, at: destination)
        let rendered = folder.appending(path: "rendered.mp4")
        let result = Data([5, 6])
        try result.write(to: rendered)
        #expect(await AtomicFileCopy.save(rendered, as: destination) == .saved(destination))
        #expect(try destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false)
        #expect(try Data(contentsOf: destination) == result)
        #expect(try Data(contentsOf: movie) == original)
        #expect(try Data(contentsOf: source) == original)
    }
}
