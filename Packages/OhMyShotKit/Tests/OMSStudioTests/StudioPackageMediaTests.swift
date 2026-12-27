import Foundation
import Testing
@testable import OMSStudio

@Suite(.serialized)
struct StudioPackageMediaTests {
    @Test func everyReferencedMovieMustBePresentBeforePublishingOrImporting() async throws {
        let fm = FileManager.default
        let root = try StudioSoundTests.folder()
        let movie = try await StudioSoundTests.movie(seconds: 1, sounds: [])
        defer { [root, movie].forEach { try? fm.removeItem(at: $0) } }
        let clip = root.appending(path: "extra.mov")
        let package = root.appending(path: "Backup.omsstudio")
        let packagedClip = package.appending(path: clip.lastPathComponent)
        let telemetry = StudioTelemetry(width: 320, height: 200, pixelsPerPoint: 1)
        try JSONEncoder().encode(telemetry).write(to: root.appending(path: StudioFiles.telemetry))
        let project = StudioProject(background: .picture("missing.png"), clips: [
            .init(mediaAsset: clip.lastPathComponent, sourceStart: 0.5, sourceEnd: 1),
            .init(mediaAsset: clip.lastPathComponent, sourceStart: 0, sourceEnd: 0.5),
        ])
        func export() throws {
            try StudioPackage.export(sourceMovie: movie, studioFolder: root, project: project, to: package)
        }
        try fm.copyItem(at: movie, to: clip)
        try export()
        try export()
        let importedMovie = root.appending(path: "copy.mp4")
        let importedFolder = root.appending(path: "imported")
        let imported = try StudioPackage.importPackage(at: package, toMovieURL: importedMovie, studioFolder: importedFolder)
        #expect(imported.project == project)
        let bytes = try Data(contentsOf: movie)
        #expect(try Data(contentsOf: importedFolder.appending(path: clip.lastPathComponent)) == bytes)

        let occupied = root.appending(path: "occupied.mp4")
        try fm.createDirectory(at: occupied, withIntermediateDirectories: false)
        let sentinel = occupied.appending(path: "keep.txt")
        try Data([42]).write(to: sentinel)
        #expect(throws: POSIXError.self) {
            try StudioPackage.importPackage(at: package, toMovieURL: occupied, studioFolder: importedFolder)
        }
        #expect(try Data(contentsOf: sentinel) == Data([42]))

        let damagedSource = root.appending(path: "damaged.mp4")
        try Data("broken".utf8).write(to: damagedSource)
        #expect(throws: StudioPackage.PackageError.invalidPackage) {
            try StudioPackage.export(sourceMovie: damagedSource, studioFolder: root, project: project, to: package, movieDuration: 1)
        }

        // Even if the source changes after preflight, the prior package must stay intact.
        #expect(throws: StudioPackage.PackageError.invalidPackage) {
            try StudioPackage.export(sourceMovie: movie, studioFolder: root, project: project, to: package) { progress in
                if progress == 0 { try? Data().write(to: clip) }
            }
        }
        #expect(throws: StudioPackage.PackageError.missingMovie) { try export() }
        try Data("broken".utf8).write(to: clip)
        #expect(throws: StudioPackage.PackageError.invalidPackage) { try export() }
        try fm.removeItem(at: clip)
        #expect(throws: StudioPackage.PackageError.missingMovie) { try export() }
        try fm.createSymbolicLink(at: clip, withDestinationURL: movie)
        #expect(throws: StudioPackage.PackageError.missingMovie) { try export() }
        #expect(try Data(contentsOf: packagedClip) == bytes)
        #expect(try Data(contentsOf: package.appending(path: StudioPackage.movieFileName)) == bytes)

        let original = Data([42])
        try original.write(to: importedMovie)
        let settings = importedFolder.appending(path: StudioFiles.project)
        try original.write(to: settings)
        try fm.removeItem(at: packagedClip)
        #expect(throws: StudioPackage.PackageError.missingMovie) {
            try StudioPackage.importPackage(at: package, toMovieURL: importedMovie, studioFolder: importedFolder)
        }
        #expect(try Data(contentsOf: importedMovie) == original)
        #expect(try Data(contentsOf: settings) == original)
    }

    @Test func invalidClipNamesAreRejectedBeforeWritingInEitherDirection() throws {
        let fm = FileManager.default
        let root = try StudioSoundTests.folder()
        defer { try? fm.removeItem(at: root) }
        let movie = root.appending(path: StudioPackage.movieFileName)
        try Data([1]).write(to: movie)
        let telemetry = StudioTelemetry(width: 320, height: 200, pixelsPerPoint: 1)
        try JSONEncoder().encode(telemetry).write(to: root.appending(path: StudioFiles.telemetry))
        let destination = root.appending(path: "output")
        for name in ["../movie.mp4", StudioFiles.project, ".studio-sounds.pending"] {
            let project = StudioProject(clips: [.init(mediaAsset: name, sourceStart: 0, sourceEnd: 1)])
            try JSONEncoder().encode(project).write(to: root.appending(path: StudioFiles.project))
            #expect(throws: StudioPackage.PackageError.invalidFileName) {
                try StudioPackage.export(sourceMovie: movie, studioFolder: root, project: project, to: destination.appending(path: "copy.omsstudio"))
            }
            #expect(throws: StudioPackage.PackageError.invalidFileName) {
                try StudioPackage.importPackage(at: root, toMovieURL: destination.appending(path: "copy.mp4"), studioFolder: destination)
            }
            #expect(!fm.fileExists(atPath: destination.path))
        }
    }
}
