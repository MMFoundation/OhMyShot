import AVFoundation
import Foundation

/// One of a Studio recording's sounds, set on its own in the movie. The system's sound and the microphone are
/// recorded in tracks of their own; the history keeps the recording with them mixed into one, which every player
/// plays, and Studio keeps each in a file of its own beside the project. A recording kept before that has its
/// sound as one, in the recording itself.
nonisolated public enum StudioSound: String, CaseIterable, Sendable {
    case system
    case microphone
    /// The recording's own sound, as one: what is played where the sounds weren't kept apart.
    case recorded

    /// Its file in the project folder; nil for the recording's own sound.
    var fileName: String? {
        switch self {
        case .system: StudioFiles.systemAudio
        case .microphone: StudioFiles.microphone
        case .recorded: nil
        }
    }

    private static let publicationLock = NSLock()
    static let pendingFileName = ".studio-sounds.pending"

    /// A crash between renames leaves the marker in place. Until the draft repairs the
    /// installation, both playback and package export must use the movie's complete mix.
    static func files(in folder: URL) -> [(sound: StudioSound, url: URL)] {
        publicationLock.withLock {
            let fm = FileManager.default
            guard !fm.fileExists(atPath: folder.appending(path: pendingFileName).path(percentEncoded: false)) else { return [] }
            var installed: [(sound: StudioSound, url: URL)] = []
            for sound in allCases {
                guard let name = sound.fileName else { continue }
                let url = folder.appending(path: name)
                guard fm.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isReadableKey, .fileSizeKey]),
                      values.isRegularFile == true, values.isSymbolicLink == false, values.isReadable == true,
                      let size = values.fileSize, size > 0 else { return [] }
                installed.append((sound, url))
            }
            // Earlier versions installed the system track first, leaving a hidden .<UUID>.m4a
            // for the microphone on interruption. Don't delete an unidentified temporary file.
            if installed.count == 1, installed.first?.sound == .system,
               let names = try? fm.contentsOfDirectory(atPath: folder.path(percentEncoded: false)),
               names.contains(where: { $0.hasPrefix(".") && $0.hasSuffix(".m4a") && UUID(uuidString: String($0.dropFirst().dropLast(4))) != nil }) {
                return []
            }
            return installed
        }
    }

    /// Whether `folder` keeps a recording's sounds apart.
    public static func areKept(in folder: URL) -> Bool {
        !files(in: folder).isEmpty
    }

    /// A linked draft is authoritative even for installations made before the publication marker.
    @concurrent public static func areKept(in folder: URL, matching movie: URL) async -> Bool {
        let asset = AVURLAsset(url: movie)
        defer { withExtendedLifetime(asset) {} }
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let installed = files(in: folder)
            guard let expected = try await sounds(in: tracks), installed.map(\.sound) == expected else { return false }
            for (file, source) in zip(installed, tracks) {
                let separate = AVURLAsset(url: file.url)
                defer { withExtendedLifetime(separate) {} }
                let copies = try await separate.loadTracks(withMediaType: .audio)
                guard copies.count == 1, let copy = copies.first,
                      try await channelCount(copy) == channelCount(source) else { return false }
                let end = try await source.load(.timeRange).end
                let copiedEnd = try await copy.load(.timeRange).end
                guard abs((copiedEnd - end).seconds) <= 1.0 / 600 else { return false }
            }
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private static func sounds(in tracks: [AVAssetTrack]) async throws -> [StudioSound]? {
        var channels: [Int] = []
        for track in tracks { channels.append(try await channelCount(track)) }
        return sounds(ofTracksWithChannels: channels)
    }

    private static func channelCount(_ track: AVAssetTrack) async throws -> Int {
        let description = try await track.load(.formatDescriptions).first
        return Int(description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 0)
    }

    /// Which sound each of a recording's audio tracks holds, from their channels, in order: the recorder writes the
    /// system's sound first, in stereo, then the microphone, in mono. Nil for tracks it never writes.
    static func sounds(ofTracksWithChannels channels: [Int]) -> [StudioSound]? {
        switch channels.count {
        case 0: []
        case 1: channels[0] == 1 ? [.microphone] : [.system]
        case 2: [.system, .microphone]
        default: nil
        }
    }

    /// Keeps each sound of `movie` (the movie written while recording) in its file in `folder`, copied as it was
    /// encoded, on the movie's timeline, so Studio plays it in step with the recording. The files are put in place only
    /// once every one is whole, and none is when one fails: Studio, finding some, would play those and leave the others
    /// out, where the recording's own sound has them all. Returns the sounds kept: none when the movie has no sound, or
    /// tracks the recorder never writes.
    @concurrent public static func keep(from movie: URL, in folder: URL) async throws -> [StudioSound] {
        let asset = AVURLAsset(url: movie)
        defer { withExtendedLifetime(asset) {} }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try Task.checkCancellation()
        guard let sounds = try await sounds(in: tracks), !sounds.isEmpty else { return [] }
        let end = try await asset.load(.duration)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let marker = folder.appending(path: pendingFileName)
        // During repair, hide an older incomplete pair even if staging the retry fails.
        if sounds.count == 2, files(in: folder).count == 1 {
            try Data().write(to: marker, options: .atomic)
        }
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? fm.removeItem(at: staging) }
        var written: [(partial: URL, destination: URL)] = []
        for (track, sound) in zip(tracks, sounds) {
            try Task.checkCancellation()
            guard let name = sound.fileName else { continue }
            let partial = staging.appending(path: name)
            written.append((partial, folder.appending(path: name)))
            try await copy(track, endingAt: end, to: partial)
        }
        try publicationLock.withLock {
            try Task.checkCancellation()
            try Data().write(to: marker, options: .atomic)
            for file in written {
                if fm.fileExists(atPath: file.destination.path(percentEncoded: false)) {
                    guard try file.destination.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    _ = try fm.replaceItemAt(file.destination, withItemAt: file.partial)
                } else {
                    try fm.moveItem(at: file.partial, to: file.destination)
                }
            }
            try fm.removeItem(at: marker)
        }
        return sounds
    }

    /// Preserve the track's edit list. Copying raw AAC packets alone shifts a late
    /// microphone to time zero. Empty edits need the full audio-only MPEG-4 container.
    private static func copy(_ track: AVAssetTrack, endingAt end: CMTime, to destination: URL) async throws {
        let composition = AVMutableComposition()
        let range = try await track.load(.timeRange).intersection(CMTimeRange(start: .zero, end: end))
        guard range.duration > .zero,
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw StudioError.renderFailed
        }
        try sound.insertTimeRange(range, of: track, at: range.start)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw StudioError.writingFailed("An M4A can't hold this sound as it was encoded")
        }
        let segments = try await track.load(.segments)
        let container: AVFileType = segments.count > 1 || range.start > .zero ? .mp4 : .m4a
        do {
            try await session.export(to: destination, as: container)
        } catch {
            try Task.checkCancellation()
            throw StudioError.writingFailed(String(describing: error))
        }
    }
}
