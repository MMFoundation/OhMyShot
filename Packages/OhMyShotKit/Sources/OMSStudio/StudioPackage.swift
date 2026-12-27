import AVFoundation
import Foundation
import OMSMedia
import UniformTypeIdentifiers

/// Exports and imports standalone `.omsstudio` project packages containing a Studio recording's source movie,
/// telemetry, project settings, and optional sidecar assets (camera, separate audio tracks, custom background image).
nonisolated public enum StudioPackage {
    public static let fileExtension = "omsstudio"
    public static var contentType: UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .package) ?? .folder
    }
    public static let movieFileName = "movie.mp4"
    static let historySource = "source.mp4"

    public enum PackageError: LocalizedError, Equatable, Sendable {
        case invalidPackage
        case missingMovie
        case missingTelemetry
        case invalidFileName

        public var errorDescription: String? {
            switch self {
            case .invalidPackage:
                String(localized: "This file isn’t a valid OhMyShot Studio project package.", bundle: .module)
            case .missingMovie:
                String(localized: "The project package is missing its recorded movie.", bundle: .module)
            case .missingTelemetry:
                String(localized: "The project package is missing its recording telemetry.", bundle: .module)
            case .invalidFileName:
                String(localized: "The project references an invalid asset filename.", bundle: .module)
            }
        }
    }

    private static func assets(for project: StudioProject, in folder: URL) throws -> (background: [String], clips: [String]) {
        var background: [String] = []
        if case .picture(let name) = project.background {
            guard StudioFiles.isValidAssetName(name) else { throw PackageError.invalidFileName }
            if isRegularFile(at: folder.appending(path: name)) { background.append(name) }
        }

        var clips: [String] = []
        var seen = Set<String>()
        for name in project.clips.compactMap(\.mediaAsset) where seen.insert(name).inserted {
            guard StudioFiles.isValidAssetName(name) else { throw PackageError.invalidFileName }
            clips.append(name)
        }
        for name in clips {
            try requireMovie(at: folder.appending(path: name))
        }
        return (background, clips)
    }

    private static func optionalSidecars(in folder: URL) -> [String] {
        let camera = isRegularFile(at: folder.appending(path: StudioFiles.camera)) ? [StudioFiles.camera] : []
        return camera + StudioSound.files(in: folder).map { $0.url.lastPathComponent }
    }

    private static func requireMovie(at url: URL) throws {
        guard isRegularFile(at: url), let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isReadableKey]),
              values.isReadable == true, let size = values.fileSize, size > 0 else { throw PackageError.missingMovie }
    }

    /// Check the staged bytes before replacing a backup. AVMutableMovie reads QuickTime
    /// and ISO media headers only. Other imported video formats keep their file checks.
    private static func checkMovieHeaders(in staging: URL, clips: [String]) throws {
        for name in [movieFileName] + clips {
            try Task.checkCancellation()
            let url = staging.appending(path: name)
            guard ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) else { continue }
            let movie = AVMutableMovie(url: url, options: nil)
            let duration = movie.duration.seconds
            guard duration.isFinite, duration > 0, !movie.tracks(withMediaType: .video).isEmpty else {
                throw PackageError.invalidPackage
            }
        }
    }

    /// Stages a self-contained `.omsstudio` package directory and replaces `destinationURL` atomically.
    public static func export(
        sourceMovie: URL, studioFolder: URL, project: StudioProject, to destinationURL: URL,
        stripKeystrokes: Bool = false, movieDuration: Double? = nil, progress: @Sendable (Double) -> Void = { _ in }
    ) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        try requireMovie(at: sourceMovie)
        let telemetryURL = studioFolder.appending(path: StudioFiles.telemetry)
        guard isRegularFile(at: telemetryURL) else { throw PackageError.missingTelemetry }

        let assets = try assets(for: project, in: studioFolder)

        let parent = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let replacement = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destinationURL, create: true)
        defer { try? fm.removeItem(at: replacement) }
        let staging = replacement.appending(path: destinationURL.lastPathComponent, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let duration = movieDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? AVMutableMovie(url: sourceMovie, options: nil).duration.seconds
        var files = [(sourceMovie, movieFileName)]
        for name in optionalSidecars(in: studioFolder) + assets.background + assets.clips {
            files.append((studioFolder.appending(path: name), name))
        }
        var project = normalized(project, duration: duration)
        if stripKeystrokes || duration.isFinite && duration > 0 {
            var telemetry = try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: telemetryURL))
            if duration.isFinite, duration > 0 { telemetry = telemetry.retimed(start: 0, pauses: [], movieDuration: duration) }
            if stripKeystrokes {
                telemetry.keys.removeAll()
                telemetry.keystrokeMode = nil
                project.showsKeys = false
            }
            try Task.checkCancellation()
            try JSONEncoder().encode(telemetry).write(to: staging.appending(path: StudioFiles.telemetry))
        } else {
            files.append((telemetryURL, StudioFiles.telemetry))
        }
        try JSONEncoder().encode(project).write(to: staging.appending(path: StudioFiles.project))

        let sizes = try files.map { source, _ in
            guard let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw PackageError.invalidPackage }
            return size
        }
        let total = sizes.reduce(0.0) { $0 + Double($1) }
        var copied = 0.0, lastProgress = 0.0
        progress(0)
        for ((source, name), size) in zip(files, sizes) {
            try Task.checkCancellation()
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let destination = staging.appending(path: name)
            try Data().write(to: destination)
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
                copied += Double(chunk.count)
                let fraction = min(0.99, copied / max(1, total))
                if fraction - lastProgress >= 0.005 {
                    progress(fraction)
                    lastProgress = fraction
                }
            }
            guard try output.offset() == UInt64(size) else { throw PackageError.invalidPackage }
            try output.close()
        }
        try Task.checkCancellation()

        if fm.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            try checkMovieHeaders(in: staging, clips: assets.clips)
            try Task.checkCancellation()
            _ = try fm.replaceItemAt(destinationURL, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destinationURL)
        }
        progress(1)
    }

    /// Validates an `.omsstudio` package directory and copies its movie, telemetry, project, and optional assets
    /// into `movieURL` and `studioFolder`.
    public static func importPackage(
        at packageURL: URL, toMovieURL movieURL: URL, studioFolder: URL
    ) throws -> (telemetry: StudioTelemetry, project: StudioProject) {
        try unpack(at: packageURL, toMovieURL: movieURL, studioFolder: studioFolder, forHistory: true)
    }

    static func unpack(
        at packageURL: URL, toMovieURL movieURL: URL, studioFolder: URL, forHistory: Bool
    ) throws -> (telemetry: StudioTelemetry, project: StudioProject) {
        let fm = FileManager.default
        guard isRegularDirectory(at: packageURL) else {
            throw PackageError.invalidPackage
        }

        let packageMovie = packageURL.appending(path: movieFileName)
        try requireMovie(at: packageMovie)

        let packageTelemetry = packageURL.appending(path: StudioFiles.telemetry)
        guard isRegularFile(at: packageTelemetry) else { throw PackageError.missingTelemetry }
        let duration = AVMutableMovie(url: packageMovie, options: nil).duration.seconds

        let telemetry: StudioTelemetry
        do {
            let data = try Data(contentsOf: packageTelemetry)
            let decoded = try JSONDecoder().decode(StudioTelemetry.self, from: data)
            telemetry = duration.isFinite && duration > 0 ? decoded.retimed(start: 0, pauses: [], movieDuration: duration) : decoded
        } catch {
            throw PackageError.invalidPackage
        }

        var project = try readProject(in: packageURL, duration: duration, fm: fm)

        let assets = try assets(for: project, in: packageURL)
        let names = optionalSidecars(in: packageURL) + assets.clips + assets.background
        // History clones the primary recording into source.mp4 after installation. Keep legacy
        // attachments with that name separate. Headless edits must retain the package's own names.
        let replacements = forHistory ? reserveHistorySource(in: &project) : [:]

        try fm.createDirectory(at: movieURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: studioFolder, withIntermediateDirectories: true)

        try AtomicFileCopy.perform(from: packageMovie, to: movieURL, copy: fm.copyItem(at:to:))
        try JSONEncoder().encode(telemetry).write(to: studioFolder.appending(path: StudioFiles.telemetry), options: .atomic)

        let projectData = try JSONEncoder().encode(project)
        try projectData.write(to: studioFolder.appending(path: StudioFiles.project), options: .atomic)

        for name in names {
            let destination = studioFolder.appending(path: replacements[name] ?? name)
            try AtomicFileCopy.perform(from: packageURL.appending(path: name), to: destination, copy: fm.copyItem(at:to:))
        }

        return (telemetry, project)
    }

    private static func reserveHistorySource(in project: inout StudioProject) -> [String: String] {
        var replacements: [String: String] = [:]
        func importedName(_ name: String) -> String {
            guard name.lowercased() == historySource else { return name }
            if let replacement = replacements[name] { return replacement }
            let replacement = "clip-\(UUID().uuidString.lowercased()).mp4"
            replacements[name] = replacement
            return replacement
        }
        if case .picture(let name) = project.background { project.background = .picture(importedName(name)) }
        for index in project.clips.indices {
            project.clips[index].mediaAsset = project.clips[index].mediaAsset.map(importedName)
        }
        for index in project.redactions.indices {
            project.redactions[index].mediaAsset = project.redactions[index].mediaAsset.map(importedName)
        }
        return replacements
    }

    private static func readProject(in packageURL: URL, duration: Double, fm: FileManager) throws -> StudioProject {
        let file = packageURL.appending(path: StudioFiles.project)
        guard fm.fileExists(atPath: file.path(percentEncoded: false)) else { return StudioProject() }
        guard isRegularFile(at: file) else { throw PackageError.invalidPackage }
        do {
            let data = try Data(contentsOf: file)
            return normalized(try JSONDecoder().decode(StudioProject.self, from: data), duration: duration)
        } catch {
            throw PackageError.invalidPackage
        }
    }

    private static func normalized(_ input: StudioProject, duration: Double) -> StudioProject {
        guard !input.cuts.isEmpty || !input.redactions.isEmpty else { return input }
        guard duration.isFinite, duration > 0 else { return input }
        var project = input
        project.cuts = StudioProject.normalizedCuts(project.cuts, duration: duration)
        project.normalizeRedactions(primaryDuration: duration)
        return project
    }

    private static func isRegularDirectory(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else { return false }
        return values.isSymbolicLink == false && values.isDirectory == true
    }

    private static func isRegularFile(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]) else { return false }
        return values.isSymbolicLink == false && values.isRegularFile == true
    }
}
