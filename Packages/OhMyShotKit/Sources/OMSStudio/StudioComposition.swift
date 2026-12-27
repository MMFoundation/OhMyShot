import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import OMSProcessSupport
import OSLog

/// A Studio recording put together for playing and for export: the recording with its cuts left out (and
/// the camera's movie beside it, cut alike), and a video composition whose compositor films each frame
/// through a `StudioRenderer`. An AVPlayerItem plays it in real time; `StudioExporter` writes it out. Both
/// draw the same frames.
nonisolated public struct StudioComposition: @unchecked Sendable {
    public let asset: AVComposition
    public let videoComposition: AVVideoComposition
    public let renderer: StudioRenderer
    /// The movie's length, cuts left out.
    public let duration: Double
    /// The color space its frames are drawn and tagged in.
    public let colors: Colors
    /// Its audio tracks, with the sound each plays.
    var audioTracks: [AudioTrack] = []
    /// The kept recording segments laid end to end in this composition.
    @_spi(StudioUI) public internal(set) var segments: [Segment] = []
    /// Display dimensions of imported assets, for mapping source masks through aspect fill.
    var externalSizes: [String: CGSize] = [:]
    /// Redactions stay in encoded source coordinates, including those saved before orientation support.
    /// A nil key identifies the primary recording, regardless of which track carries it in a dissolve.
    var redactionTransforms: [String?: CGAffineTransform] = [:]

    @_spi(StudioUI) public func displayedRedactionRect(_ mask: StudioProject.RedactionMask) -> CGRect {
        guard let transform = redactionTransforms[mask.mediaAsset], !transform.isIdentity else { return mask.rect }
        return mask.rect.applying(transform)
    }

    @_spi(StudioUI) public func sourceRedactionRect(_ displayed: CGRect, mediaAsset: String?) -> CGRect {
        guard let transform = redactionTransforms[mediaAsset], !transform.isIdentity else { return displayed }
        return displayed.applying(transform.inverted())
    }

    /// Micro-fade duration (15 ms) applied on each side of an interior cut boundary to avoid pops or clicks.
    static let cutMicroFade = 0.015

    struct AudioTrack: Equatable {
        struct Gain: Equatable {
            let start: Double
            let end: Double
            let volume: Double
        }

        let sound: StudioSound
        let trackID: CMPersistentTrackID
        /// Non-unit clip volumes, ordered by the samples actually inserted on this track.
        var gains: [Gain] = []
    }

    /// One of the recording's sounds kept apart, in a file of its own on the recording's timeline.
    public struct SoundSource: @unchecked Sendable {
        public let sound: StudioSound
        public let asset: AVAsset

        public init(sound: StudioSound, asset: AVAsset) {
            self.sound = sound
            self.asset = asset
        }
    }

    /// The sounds the movie can play, in order: those kept apart, or the recording's own as one.
    public var sounds: [StudioSound] {
        StudioSound.allCases.filter { sound in audioTracks.contains { $0.sound == sound } }
    }

    /// Plays each sound as `audio` sets it, applying master gain, start/end fades, and 15 ms cut micro-fades;
    /// returns nil while every sound plays as recorded with no fades and no interior cut gaps.
    public func audioMix(for audio: StudioProject.Audio) -> AVAudioMix? {
        Self.makeAudioMix(tracks: audioTracks, segments: segments, duration: duration, audio: audio)
    }

    /// Builds a non-overlapping piecewise-linear `AVMutableAudioMix` honoring per-track and master gain,
    /// start/end fades, and 15 ms micro-fades across interior cut gaps (never across continuous speed seams).
    static func makeAudioMix(
        tracks: [AudioTrack], segments: [Segment], duration: Double, audio: StudioProject.Audio
    ) -> AVAudioMix? {
        guard !tracks.isEmpty, duration > 0 else { return nil }
        let clampedFadeIn = min(StudioProject.Audio.clampedFade(audio.fadeIn), duration)
        let clampedFadeOut = min(StudioProject.Audio.clampedFade(audio.fadeOut), duration)
        func hasCutGap(_ previous: Segment, _ next: Segment) -> Bool {
            previous.mediaAsset == next.mediaAsset
                && next.movieStart >= previous.movieStart + previous.duration - 1e-6
                && next.sourceStart - (previous.sourceStart + previous.sourceDuration) > 1e-4
        }
        let neighbors = zip(segments, segments.dropFirst())
        let needsMix = clampedFadeIn > 1e-6
            || clampedFadeOut > 1e-6
            || neighbors.contains(where: hasCutGap)
            || tracks.contains { !$0.gains.isEmpty || abs(audio.effectiveGain(for: $0.sound) - 1.0) > 1e-6 }
        guard needsMix else { return nil }

        var fadeIn = clampedFadeIn
        var fadeOut = clampedFadeOut
        if fadeIn + fadeOut > duration, fadeIn + fadeOut > 0 {
            let scale = duration / (fadeIn + fadeOut)
            fadeIn *= scale
            fadeOut *= scale
        }
        let fadeInEnd = fadeIn
        let fadeOutStart = max(fadeInEnd, duration - fadeOut)

        struct CutDip {
            let leftStart: Double
            let boundary: Double
            let rightEnd: Double
        }
        var dips: [CutDip] = []
        // Only micro-fade across actual cut gaps, never across continuous speed-change seams or dissolves.
        for (previous, next) in neighbors where hasCutGap(previous, next) {
            let boundary = next.movieStart
            let leftReach = min(Self.cutMicroFade, previous.duration * 0.25)
            let rightReach = min(Self.cutMicroFade, next.duration * 0.25)
            guard leftReach > 0 || rightReach > 0 else { continue }
            dips.append(CutDip(
                leftStart: max(0, boundary - leftReach),
                boundary: boundary,
                rightEnd: min(duration, boundary + rightReach)
            ))
        }

        func outerGain(at t: Double) -> Double {
            var gain = 1.0
            if fadeInEnd > 1e-6, t < fadeInEnd {
                gain = min(gain, max(0, t / fadeInEnd))
            }
            if duration - fadeOutStart > 1e-6, t > fadeOutStart {
                gain = min(gain, max(0, (duration - t) / (duration - fadeOutStart)))
            }
            return gain
        }

        func cutGain(at t: Double) -> Double {
            var gain = 1.0
            for dip in dips {
                if t > dip.leftStart, t < dip.boundary {
                    let span = dip.boundary - dip.leftStart
                    if span > 1e-9 { gain = min(gain, max(0, (dip.boundary - t) / span)) }
                } else if abs(t - dip.boundary) <= 1e-9 {
                    return 0
                } else if t > dip.boundary, t < dip.rightEnd {
                    let span = dip.rightEnd - dip.boundary
                    if span > 1e-9 { gain = min(gain, max(0, (t - dip.boundary) / span)) }
                }
            }
            return gain
        }

        var rawTimes: [Double] = [0, duration]
        if fadeInEnd > 1e-6, fadeInEnd < duration { rawTimes.append(fadeInEnd) }
        if fadeOutStart > 1e-6, fadeOutStart < duration { rawTimes.append(fadeOutStart) }
        for dip in dips {
            rawTimes.append(dip.leftStart)
            rawTimes.append(dip.boundary)
            rawTimes.append(dip.rightEnd)
        }
        for track in tracks {
            for gain in track.gains {
                rawTimes.append(gain.start)
                rawTimes.append(gain.end)
            }
        }

        var points: [(seconds: Double, cm: CMTime)] = []
        for seconds in rawTimes.sorted() {
            let clamped = min(max(seconds, 0), duration)
            let cm = time(clamped)
            if let last = points.last, last.cm == cm {
                if dips.contains(where: { abs($0.boundary - clamped) <= 1e-9 }) {
                    points[points.count - 1] = (clamped, cm)
                }
            } else {
                points.append((clamped, cm))
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = track.trackID
            let effective = audio.effectiveGain(for: track.sound)
            if effective <= 1e-6 || points.count < 2 {
                parameters.setVolume(Float(max(effective, 0)), at: .zero)
                return parameters
            }
            var gainIndex = 0
            for index in 0..<(points.count - 1) {
                let a = points[index], b = points[index + 1]
                guard b.cm > a.cm else { continue }
                let mid = (a.seconds + b.seconds) / 2
                while gainIndex < track.gains.count, mid >= track.gains[gainIndex].end { gainIndex += 1 }
                let segGain = gainIndex < track.gains.count && mid >= track.gains[gainIndex].start ? track.gains[gainIndex].volume : 1
                let v0 = Float(effective * outerGain(at: a.seconds) * cutGain(at: a.seconds) * segGain)
                let v1 = Float(effective * outerGain(at: b.seconds) * cutGain(at: b.seconds) * segGain)
                // Explicitly hold flat intervals. The asset reader otherwise interpolates between
                // successive setVolume calls, fading the earlier clip over its entire duration.
                parameters.setVolumeRamp(
                    fromStartVolume: v0, toEndVolume: v1, timeRange: CMTimeRange(start: a.cm, end: b.cm)
                )
            }
            return parameters
        }
        return mix
    }

    typealias FrameTime = (source: Double, title: Double, requestedSource: Double)

    /// The editor maps movie seconds to source seconds before AVFoundation rounds the endpoints.
    struct EditClock: Equatable, Sendable {
        let movieStart: Double
        let sourceStart: Double
        let speed: Double

        func sourceTime(at time: Double) -> Double {
            sourceStart + max(0, time - movieStart) * speed
        }
    }

    /// The parts of the recording (or imported clips) kept, where each starts in the movie, how long it lasts there,
    /// and how much faster than recorded it plays.
    @_spi(StudioUI) public struct Segment: Equatable, Sendable {
        public internal(set) var movieStart: Double
        public internal(set) var sourceStart: Double
        /// In the movie.
        public internal(set) var duration: Double
        public internal(set) var speed: Double = 1
        /// Track ID in the composition holding this segment's video frames (invalid for pure clock segments).
        var trackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
        /// A composition track can carry clips with different display orientations.
        var imageTransform: CGAffineTransform = .identity
        /// Whether this segment comes from the primary recording (so cursor, clicks, auto-zooms, camera apply).
        public var isPrimarySource: Bool { mediaAsset == nil }
        public internal(set) var mediaAsset: String?
        public internal(set) var clipID: UUID?
        /// Whether this segment holds a single frozen source frame for `duration` seconds.
        var isFreeze: Bool = false
        var editClock: EditClock?

        /// How much of the recording it holds.
        public var sourceDuration: Double { isFreeze ? 0 : duration * speed }

        public func sourceTime(at movieTime: Double) -> Double {
            isFreeze ? sourceStart : sourceStart + min(max(movieTime - movieStart, 0), duration) * speed
        }

        mutating func place(source: CMTimeRange, at start: CMTime, duration length: CMTime) {
            editClock = EditClock(movieStart: movieStart, sourceStart: sourceStart, speed: speed)
            movieStart = start.seconds
            duration = length.seconds
            sourceStart = source.start.seconds
            speed = source.duration.seconds / duration
        }

        /// Explicit clips share a movie-time title track. All source-bound edits keep their own clock.
        func frameTime(at movieTime: Double) -> FrameTime {
            let source = sourceTime(at: movieTime)
            return (source, clipID == nil && isPrimarySource ? source : movieTime, editClock?.sourceTime(at: movieTime) ?? source)
        }
    }

    /// A rendered transition across a boundary between two adjacent segments in the movie's time.
    struct Transition: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case crossfade(outgoing: Segment, incoming: Segment)
            case fadeBlack
        }

        let start: Double
        let end: Double
        let kind: Kind

        func contains(_ movieTime: Double) -> Bool {
            movieTime >= start && movieTime <= end && end > start
        }
    }

    /// The camera's movie, recorded beside the recording.
    public struct CameraSource: @unchecked Sendable {
        public let asset: AVAsset
        /// Where it begins on the recording's timeline, in seconds; negative when it began first.
        public let start: Double

        public init(asset: AVAsset, start: Double) {
            self.asset = asset
            self.start = start
        }
    }

    /// Puts `source` (the recording's movie) together with `renderer`, leaving out `cuts` and playing `speeds`
    /// faster or slower; supports multi-clip timelines (`clips`), transitions, freeze frames (`freezeFrames`),
    /// the camera's movie beside it, and separated sound files (`sounds`).
    @concurrent public static func make(
        source: AVAsset, renderer: StudioRenderer, cuts: [ClosedRange<Double>], speeds: [StudioProject.Speed] = [], camera: CameraSource? = nil,
        sounds: [SoundSource] = [], clips: [StudioProject.TimelineClip] = [], freezeFrames: [StudioProject.FreezeFrame] = [],
        mediaFolder: URL? = nil
    ) async throws -> StudioComposition {
        try await make(
            source: source, renderer: renderer, cuts: cuts, speeds: speeds, camera: camera, sounds: sounds,
            clips: clips, freezeFrames: freezeFrames, mediaFolder: mediaFolder, reusesFrames: true
        )
    }

    /// The same; `reusesFrames` false draws every frame, even where the one before could be handed back.
    @concurrent static func make(
        source: AVAsset, renderer: StudioRenderer, cuts: [ClosedRange<Double>], speeds: [StudioProject.Speed] = [], camera: CameraSource? = nil,
        sounds: [SoundSource] = [], clips: [StudioProject.TimelineClip] = [], freezeFrames: [StudioProject.FreezeFrame] = [],
        mediaFolder: URL? = nil, reusesFrames: Bool
    ) async throws -> StudioComposition {
        try Task.checkCancellation()
        let sourceDuration = try await source.load(.duration).seconds
        guard sourceDuration.isFinite, sourceDuration > 0 else { throw StudioError.noVideo }
        defer { withExtendedLifetime((source, sounds, camera)) {} }
        let composition = AVMutableComposition()
        let sourceVideo = try await source.loadTracks(withMediaType: .video).first
        guard let sourceVideo, let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw StudioError.noVideo
        }
        let fps = renderer.project.resolvedFramesPerSecond
        let sourceGeometry = try await StudioVideoGeometry.load(from: sourceVideo)
        let sourceRange = try await sourceVideo.load(.timeRange)
        let sourceTick = CMTime(value: 1, timescale: try await sourceVideo.load(.naturalTimeScale))

        // Each sound kept apart, or the recording's own; a sound's track is cut to what it holds, so a part past
        // its end is silence rather than a failure.
        var sourceAudio: [(sound: StudioSound, track: AVAssetTrack, range: CMTimeRange?)] = []
        for sound in sounds {
            guard let track = try await sound.asset.loadTracks(withMediaType: .audio).first else { continue }
            sourceAudio.append((sound.sound, track, try await track.load(.timeRange)))
        }
        if sourceAudio.isEmpty {
            for track in try await source.loadTracks(withMediaType: .audio) {
                let range = clips.isEmpty ? nil : try await track.load(.timeRange)
                sourceAudio.append((.recorded, track, range))
            }
        }
        let audio = sourceAudio.compactMap { _ in composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
        guard audio.count == sourceAudio.count else { throw StudioError.renderFailed }
        var clipGains: [CMPersistentTrackID: [AudioTrack.Gain]] = [:]

        var segments: [Segment] = []
        var transitions: [Transition] = []
        var secondaryVideoTrack: AVMutableCompositionTrack?
        var externalAudioTrack: AVMutableCompositionTrack?
        var extraTrackIDs: [CMPersistentTrackID] = []
        var externalSizes: [String: CGSize] = [:]
        var redactionTransforms: [String?: CGAffineTransform] = [nil: sourceGeometry.normalizedTransform]

        guard let normalizedClips = StudioProject.normalizedClips(clips, primaryDuration: sourceDuration) else {
            throw StudioError.noVideo
        }
        if !normalizedClips.isEmpty {
            // Multi-clip mode: supports split segments, reordered clips, imported external clips, per-clip
            // speed/mute/volume, crossfade dissolves (dual-track overlap), and fade-to-black transitions.
            let needsDualTrack = normalizedClips.dropFirst().contains { $0.transitionIn == .crossfade }
            if needsDualTrack {
                secondaryVideoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                guard let secondaryVideoTrack else { throw StudioError.noVideo }
                extraTrackIDs.append(secondaryVideoTrack.trackID)
            }
            // AVAssetTrack holds its asset weakly. Keep each owner through the last insertion, including
            // for a duplicate clip. A detached track fails insertTimeRange with AVFoundation -12780.
            struct External {
                let asset: AVURLAsset
                let video: AVAssetTrack
                let audio: AVAssetTrack?
                let geometry: StudioVideoGeometry
                let videoRange: CMTimeRange
                let duration: Double
            }
            var loadedExternalAssets: [String: External] = [:]
            defer { withExtendedLifetime(loadedExternalAssets) {} }
            let plan = clipSegments(normalized: normalizedClips)
            guard plan.count == normalizedClips.count else { throw StudioError.noVideo }
            var useSecondary = false

            for (clip, planned) in zip(normalizedClips, plan) {
                try Task.checkCancellation()
                let clipVideoTrack: AVAssetTrack
                let clipExternalAudio: AVAssetTrack?
                let clipGeometry: StudioVideoGeometry
                let videoRange: CMTimeRange
                if let assetName = clip.mediaAsset, let mediaFolder {
                    let external: External
                    if let cached = loadedExternalAssets[assetName] {
                        external = cached
                    } else {
                        let assetURL = mediaFolder.appending(path: assetName)
                        let extAsset = AVURLAsset(url: assetURL)
                        guard let extVideo = try await extAsset.loadTracks(withMediaType: .video).first else { throw StudioError.noVideo }
                        external = External(
                            asset: extAsset, video: extVideo, audio: try await extAsset.loadTracks(withMediaType: .audio).first,
                            geometry: try await StudioVideoGeometry.load(from: extVideo),
                            videoRange: try await extVideo.load(.timeRange), duration: try await extAsset.load(.duration).seconds
                        )
                        loadedExternalAssets[assetName] = external
                        externalSizes[assetName] = external.geometry.displaySize
                        redactionTransforms[assetName] = external.geometry.normalizedTransform
                    }
                    guard external.duration.isFinite, time(clip.sourceEnd) <= time(external.duration) else { throw StudioError.noVideo }
                    clipVideoTrack = external.video
                    clipExternalAudio = external.audio
                    clipGeometry = external.geometry
                    videoRange = external.videoRange
                } else if clip.mediaAsset == nil {
                    clipVideoTrack = sourceVideo
                    clipExternalAudio = nil
                    clipGeometry = sourceGeometry
                    videoRange = sourceRange
                } else {
                    throw StudioError.noVideo
                }

                // Match the exact track insertion times. Even one ULP at a cut can pick the
                // outgoing clip's redactions for the first frame of the incoming clip.
                let startCM = time(planned.movieStart)
                let endCM = time(planned.movieStart + planned.duration)
                guard endCM > startCM else { throw StudioError.noVideo }
                let lengthCM = endCM - startCM
                let startMovie = startCM.seconds
                let played = lengthCM.seconds
                let previousEnd = segments.last.map { time($0.movieStart + $0.duration).seconds } ?? 0
                let overlaps = startMovie < previousEnd
                if overlaps { useSecondary.toggle() }
                let targetVideoTrack = (useSecondary ? secondaryVideoTrack : nil) ?? video
                let srcRange = CMTimeRange(start: time(clip.sourceStart), end: time(clip.sourceEnd))
                guard srcRange.duration > .zero, srcRange.intersection(videoRange).duration > .zero else {
                    throw StudioError.noVideo
                }
                try place(srcRange, of: clipVideoTrack, in: targetVideoTrack, at: startCM, lasting: lengthCM)

                // A video dissolve retains the outgoing sound until its end. Trim only overlapping
                // samples on the same audio track. Independent tracks can both play at their own gain.
                func placeAudio(_ source: AVAssetTrack, range: CMTimeRange?, in track: AVMutableCompositionTrack) throws {
                    let held = range.map(srcRange.intersection) ?? srcRange
                    guard held.duration > .zero else { return }
                    let at = startCM + stretched(held.start - srcRange.start, by: clip.speed)
                    // A new composition track has an invalid timeRange until its first insertion.
                    let trackEnd = track.segments.isEmpty ? CMTime.zero : track.timeRange.end
                    let audioAt = max(at, trackEnd)
                    let targetLen = held == srcRange ? lengthCM : stretched(held.duration, by: clip.speed)
                    let audioEnd = min(endCM, at + targetLen)
                    guard audioEnd > audioAt else { return }
                    let skip = clip.speed == 1 ? audioAt - at : CMTimeMultiplyByFloat64(audioAt - at, multiplier: clip.speed)
                    let clippedRange = CMTimeRange(start: held.start + skip, end: held.end)
                    guard clippedRange.duration > .zero else { return }
                    if trackEnd < at {
                        track.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: at))
                    }
                    try place(clippedRange, of: source, in: track, at: audioAt, lasting: audioEnd - audioAt)
                    if clip.volume < 1 {
                        clipGains[track.trackID, default: []].append(.init(start: audioAt.seconds, end: audioEnd.seconds, volume: clip.volume))
                    }
                }
                if !clip.isMuted, clip.volume > 0.001 {
                    if clip.isPrimarySource {
                        for (track, sourceTrack) in zip(audio, sourceAudio) {
                            try placeAudio(sourceTrack.track, range: sourceTrack.range, in: track)
                        }
                    } else if let extAudio = clipExternalAudio {
                        if externalAudioTrack == nil {
                            externalAudioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                        }
                        guard let externalAudioTrack else { throw StudioError.renderFailed }
                        let extRange = try await extAudio.load(.timeRange)
                        try placeAudio(extAudio, range: extRange, in: externalAudioTrack)
                    }
                }

                var currentSeg = planned
                currentSeg.place(source: srcRange, at: startCM, duration: lengthCM)
                currentSeg.trackID = targetVideoTrack.trackID
                currentSeg.imageTransform = clipGeometry.imageTransform
                if let prev = segments.last {
                    let maxTransition = min(clip.transitionDuration, prev.duration * 0.45, played * 0.45)
                    if overlaps {
                        transitions.append(Transition(
                            start: startMovie,
                            end: previousEnd,
                            kind: .crossfade(outgoing: prev, incoming: currentSeg)
                        ))
                    } else if clip.transitionIn == .fadeBlack, maxTransition >= 0.05 {
                        let half = maxTransition / 2
                        transitions.append(Transition(
                            start: max(0, startMovie - half),
                            end: startMovie + half,
                            kind: .fadeBlack
                        ))
                    }
                }
                segments.append(currentSeg)
            }
        } else {
            let baseSegments = keptSegments(duration: sourceDuration, cuts: cuts, speeds: speeds, freezeFrames: freezeFrames)
            var cursor = CMTime.zero
            for rawSegment in baseSegments {
                try Task.checkCancellation()
                let until = time(rawSegment.movieStart + rawSegment.duration)
                guard until > cursor else { continue }
                let length = until - cursor
                var seg = rawSegment
                seg.trackID = video.trackID
                seg.imageTransform = sourceGeometry.imageTransform
                if seg.isFreeze {
                    let held = try still(at: time(seg.sourceStart), in: sourceRange, tick: sourceTick)
                    // The input track may have a much coarser clock than the editor. Freeze
                    // masks and titles at the selected instant, even inside a long sample.
                    seg.movieStart = cursor.seconds
                    seg.duration = length.seconds
                    seg.sourceStart = min(max(rawSegment.sourceStart, sourceRange.start.seconds), sourceRange.end.seconds.nextDown)
                    try place(held, of: sourceVideo, in: video, at: cursor, lasting: length)
                    // Audio stays silent during a freeze frame.
                    for track in audio {
                        track.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: length))
                    }
                } else {
                    let range = seg.speed == 1
                        ? CMTimeRange(start: time(seg.sourceStart), duration: length)
                        : CMTimeRange(start: time(seg.sourceStart), end: time(seg.sourceStart + rawSegment.sourceDuration))
                    seg.place(source: range, at: cursor, duration: length)
                    try place(range, of: sourceVideo, in: video, at: cursor, lasting: length)
                    for (track, sourceTrack) in zip(audio, sourceAudio) {
                        let held = sourceTrack.range.map(range.intersection) ?? range
                        guard held.duration > .zero else { continue }
                        let at = cursor + stretched(held.start - range.start, by: seg.speed)
                        if !track.segments.isEmpty, track.timeRange.end < at { track.insertEmptyTimeRange(CMTimeRange(start: track.timeRange.end, end: at)) }
                        try place(held, of: sourceTrack.track, in: track, at: at, lasting: held == range ? length : stretched(held.duration, by: seg.speed))
                    }
                }
                segments.append(seg)
                cursor = until
            }
        }
        let duration = segments.map { $0.movieStart + $0.duration }.max() ?? 0
        let movieEnd = composition.duration
        var cameraTrackID: CMPersistentTrackID?
        var cameraTransform = CGAffineTransform.identity
        if let camera, let cameraVideo = try await camera.asset.loadTracks(withMediaType: .video).first,
           let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            cameraTransform = try await StudioVideoGeometry.load(from: cameraVideo).imageTransform
            let cameraDuration = try await camera.asset.load(.duration).seconds
            let cameraRange = try await cameraVideo.load(.timeRange)
            let cameraEnd = cameraRange.end
            let cameraTick = CMTime(value: 1, timescale: try await cameraVideo.load(.naturalTimeScale))
            let primarySegments = segments.filter { $0.isPrimarySource && !$0.isFreeze }
            let ranges = cameraRanges(segments: primarySegments, cameraStart: camera.start, cameraDuration: cameraDuration)
            // Where the camera has nothing (before it began, after it ended), its nearest frame is held, so its
            // bubble is there from the first frame to the last.
            var cursor = CMTime.zero
            func hold(_ cameraTime: CMTime, until end: CMTime) throws {
                guard end > cursor, cameraEnd > .zero else { return }
                let held = try still(at: cameraTime, in: cameraRange, tick: cameraTick)
                try place(held, of: cameraVideo, in: track, at: cursor, lasting: end - cursor)
                cursor = end
            }
            for range in ranges {
                try Task.checkCancellation()
                let at = time(range.movieStart), from = time(range.cameraStart)
                try hold(from, until: at)
                // Never past the camera's own end, nor the movie's.
                let until = min(time(range.movieStart + range.duration / range.speed), movieEnd)
                let start = from + (range.speed == 1 ? cursor - at : CMTimeMultiplyByFloat64(cursor - at, multiplier: range.speed))
                guard start < cameraEnd else { continue }
                let length = min(until - cursor, stretched(cameraEnd - start, by: range.speed))
                guard length > .zero else { continue }
                let held = range.speed == 1 ? length : min(CMTimeMultiplyByFloat64(length, multiplier: range.speed), cameraEnd - start)
                try place(CMTimeRange(start: start, duration: held), of: cameraVideo, in: track, at: cursor, lasting: length)
                cursor = cursor + length
            }
            if let last = ranges.last {
                try hold(time(last.cameraStart + last.duration) - cameraTick, until: movieEnd)
            }
            if !track.segments.isEmpty { cameraTrackID = track.trackID }
        }
        // A sound with nothing in what the movie keeps has no track.
        var audioTracks: [AudioTrack] = []
        for (track, sourceTrack) in zip(audio, sourceAudio) {
            if track.segments.isEmpty {
                composition.removeTrack(track)
            } else {
                audioTracks.append(AudioTrack(sound: sourceTrack.sound, trackID: track.trackID, gains: clipGains[track.trackID] ?? []))
            }
        }
        if let extTrack = externalAudioTrack {
            if extTrack.segments.isEmpty {
                composition.removeTrack(extTrack)
            } else {
                audioTracks.append(AudioTrack(sound: .recorded, trackID: extTrack.trackID, gains: clipGains[extTrack.trackID] ?? []))
            }
        }
        // One instruction over the whole movie, to the tracks' own end.
        let instruction = StudioInstruction(
            timeRange: CMTimeRange(start: .zero, end: composition.duration), trackID: video.trackID,
            extraTrackIDs: extraTrackIDs, cameraTrackID: cameraTrackID, cameraTransform: cameraTransform,
            renderer: renderer, segments: segments, transitions: transitions,
            reusesFrames: reusesFrames && transitions.isEmpty && externalSizes.isEmpty
        )
        // The recording's colors, kept: its frames come in as they are, the movie's frames are tagged alike,
        // and the compositor draws in that color space. Untagged, the movie came out lighter than the
        // recording (a gray of 111 played as 121).
        let colors = Colors(of: try await sourceVideo.load(.formatDescriptions).first)
        let videoComposition: AVVideoComposition
        if #available(macOS 26, *) {
            var configuration = AVVideoComposition.Configuration(
                customVideoCompositorClass: StudioCompositor.self, frameDuration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                instructions: [instruction], renderSize: renderer.layout.canvas
            )
            configuration.colorPrimaries = colors.primaries
            configuration.colorTransferFunction = colors.transferFunction
            configuration.colorYCbCrMatrix = colors.matrix
            videoComposition = AVVideoComposition(configuration: configuration)
        } else {
            let mutable = AVMutableVideoComposition()
            mutable.customVideoCompositorClass = StudioCompositor.self
            mutable.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
            mutable.instructions = [instruction]
            mutable.renderSize = renderer.layout.canvas
            mutable.colorPrimaries = colors.primaries
            mutable.colorTransferFunction = colors.transferFunction
            mutable.colorYCbCrMatrix = colors.matrix
            videoComposition = mutable
        }
        try Task.checkCancellation()
        return StudioComposition(
            asset: composition.copy() as? AVComposition ?? composition, videoComposition: videoComposition,
            renderer: renderer, duration: duration, colors: colors,
            audioTracks: audioTracks, segments: segments, externalSizes: externalSizes, redactionTransforms: redactionTransforms
        )
    }

    /// The color space of the movie's frames, as the AVVideoColorPropertiesKey triple: the recording's own,
    /// or Rec. 709 (ScreenCaptureKit's) where it says nothing.
    public struct Colors: Equatable, Sendable {
        public let primaries: String
        public let transferFunction: String
        public let matrix: String

        init(of format: CMFormatDescription?) {
            let extensions = format.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]
            primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String ?? AVVideoColorPrimaries_ITU_R_709_2
            transferFunction = extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String ?? AVVideoTransferFunction_ITU_R_709_2
            matrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String ?? AVVideoYCbCrMatrix_ITU_R_709_2
        }

        /// For a writer's AVVideoColorPropertiesKey.
        public var properties: [String: String] {
            [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transferFunction, AVVideoYCbCrMatrixKey: matrix]
        }
    }

    /// Stretch one tick of the input track. An output frame can span several input samples.
    private static func still(at time: CMTime, in range: CMTimeRange, tick: CMTime) throws -> CMTimeRange {
        guard tick.isNumeric, tick > .zero, range.duration >= tick else { throw StudioError.noVideo }
        let rounded = CMTimeConvertScale(time, timescale: tick.timescale, method: .roundTowardNegativeInfinity)
        return CMTimeRange(start: min(max(rounded, range.start), range.end - tick), duration: tick)
    }

    /// Inserts `range` of `source` into `track` at `at`, stretched to `length` where that is not its own.
    private static func place(
        _ range: CMTimeRange, of source: AVAssetTrack, in track: AVMutableCompositionTrack, at: CMTime, lasting length: CMTime
    ) throws {
        try track.insertTimeRange(range, of: source, at: at)
        if range.duration != length { track.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: length) }
    }

    /// How long `duration` of the recording lasts in the movie at `speed`.
    private static func stretched(_ duration: CMTime, by speed: Double) -> CMTime {
        speed == 1 ? duration : CMTimeMultiplyByFloat64(duration, multiplier: 1 / speed)
    }

    /// The pitch kept as the sounds play faster or slower: the movie's player and its export both take it.
    @_spi(StudioUI) public static let timePitch = AVAudioTimePitchAlgorithm.spectral

    /// The recording's parts between the cuts, laid end to end, each part played at a speed of its own where
    /// `speeds` say so, with optional `freezeFrames` inserted as held stills.
    static func keptSegments(
        duration: Double, cuts: [ClosedRange<Double>], speeds: [StudioProject.Speed] = [],
        freezeFrames: [StudioProject.FreezeFrame] = []
    ) -> [Segment] {
        let speeds = StudioProject.normalizedSpeeds(speeds, duration: duration)
        let freezes = freezeFrames.compactMap { $0.normalized(recordingDuration: duration) }.sorted { $0.at < $1.at }
        var nextFreeze = freezes.startIndex
        var segments: [Segment] = []
        var movie = 0.0
        func add(from start: Double, to end: Double, speed: Double) {
            let length = (end - start) / speed
            segments.append(Segment(movieStart: movie, sourceStart: start, duration: length, speed: speed))
            movie += length
        }
        func addSlice(from start: Double, to end: Double, speed: Double) {
            var cursor = start
            // A hold on a shared boundary belongs to the first kept slice reaching it.
            while nextFreeze < freezes.count, freezes[nextFreeze].at <= end + 1e-6 {
                let freeze = freezes[nextFreeze]
                nextFreeze += 1
                guard freeze.at >= start - 1e-6 else { continue }
                let at = min(max(freeze.at, cursor), end)
                if at > cursor + 1e-6 { add(from: cursor, to: at, speed: speed) }
                segments.append(Segment(movieStart: movie, sourceStart: at, duration: freeze.duration, speed: 1, isFreeze: true))
                movie += freeze.duration
                cursor = at
            }
            if end > cursor + 1e-6 { add(from: cursor, to: end, speed: speed) }
        }
        // A part between cuts, split where its speed changes.
        func keep(from start: Double, to end: Double) {
            var cursor = start
            for speed in speeds where speed.end > start && speed.start < end {
                let from = max(speed.start, start), to = min(speed.end, end)
                if from > cursor { addSlice(from: cursor, to: from, speed: 1) }
                addSlice(from: from, to: to, speed: speed.rate)
                cursor = to
            }
            if end > cursor { addSlice(from: cursor, to: end, speed: 1) }
        }
        var cursor = 0.0
        for cut in StudioProject.normalizedCuts(cuts, duration: duration) {
            if cut.lowerBound > cursor { keep(from: cursor, to: cut.lowerBound) }
            cursor = cut.upperBound
        }
        if duration > cursor { keep(from: cursor, to: duration) }
        return segments
    }

    /// Computes movie-time segments for an explicit multi-clip timeline (`project.clips`).
    @_spi(StudioUI) public static func clipSegments(clips: [StudioProject.TimelineClip], primaryDuration: Double) -> [Segment] {
        guard let normalized = StudioProject.normalizedClips(clips, primaryDuration: primaryDuration) else { return [] }
        return clipSegments(normalized: normalized)
    }

    private static func clipSegments(normalized: [StudioProject.TimelineClip]) -> [Segment] {
        var segments: [Segment] = []
        var movieCursor = 0.0
        for (index, clip) in normalized.enumerated() {
            let played = clip.playedDuration
            var overlap = 0.0
            if index > 0, let prev = segments.last, clip.transitionIn == .crossfade {
                let candidate = min(clip.transitionDuration, prev.duration * 0.45, played * 0.45)
                if candidate >= 0.05 { overlap = candidate }
            }
            let start = max(0, movieCursor - overlap)
            guard time(clip.sourceEnd).isNumeric, time(start + played).isNumeric else { return [] }
            segments.append(Segment(
                movieStart: start, sourceStart: clip.sourceStart, duration: played, speed: clip.speed,
                mediaAsset: clip.mediaAsset, clipID: clip.id
            ))
            movieCursor = start + played
        }
        return segments
    }

    /// The recording's time at the movie's `time`, through `segments` (`keptSegments`): where one part ends and
    /// the next begins, the next one's start, so a cut's end; before the movie or past it, the first part's start
    /// or the last one's end. What each frame of the movie is drawn from, and so where the playhead goes as the
    /// movie plays.
    @_spi(StudioUI) public static func sourceTime(_ time: Double, in segments: [Segment]) -> Double {
        segment(at: time, in: segments)?.sourceTime(at: time) ?? time
    }

    /// At an overlap the incoming clip owns the playhead.
    static func segment(at time: Double, in segments: [Segment]) -> Segment? {
        guard !segments.isEmpty else { return nil }
        var low = 0, high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].movieStart <= time { low = middle + 1 } else { high = middle }
        }
        return segments[max(0, low - 1)]
    }

    /// The movie's time at the recording's `time`, the other way: a time inside a cut is where the cut was left
    /// out, which `sourceTime` takes to the cut's end; before the first part kept or past the last, the movie's
    /// start or its end. Where the player goes for the playhead's place.
    @_spi(StudioUI) public static func movieTime(forSource time: Double, in segments: [Segment]) -> Double {
        guard let first = segments.first else { return 0 }
        // The last part that starts at or before `time`.
        var low = 0, high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].sourceStart <= time { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return first.movieStart }
        let segment = segments[low - 1]
        return segment.movieStart + min(time - segment.sourceStart, segment.sourceDuration) / segment.speed
    }

    /// The camera's parts beside each kept part of the recording: where each starts in the camera's movie
    /// and in the movie made, how much of the camera's movie it holds, and how much faster than recorded it plays,
    /// as the part does. Only what the camera's movie holds: nothing before it began or after it ended.
    static func cameraRanges(
        segments: [Segment], cameraStart: Double, cameraDuration: Double
    ) -> [(cameraStart: Double, movieStart: Double, duration: Double, speed: Double)] {
        segments.compactMap { segment in
            // The camera's time at the segment's start is the recording's less where the camera began.
            let from = max(segment.sourceStart - cameraStart, 0)
            let to = min(segment.sourceStart + segment.sourceDuration - cameraStart, cameraDuration)
            guard to - from > 0.001 else { return nil }
            return (from, segment.movieStart + (from - (segment.sourceStart - cameraStart)) / segment.speed, to - from, segment.speed)
        }
    }

    /// `seconds` in 6000ths of a second, to the nearest (CMTime(seconds:) rounds down: 1.78 s came out as
    /// 10679 of them).
    static func time(_ seconds: Double) -> CMTime {
        guard let ticks = CMTimeValue(exactly: (seconds * 6_000).rounded()) else { return .invalid }
        return CMTime(value: ticks, timescale: 6_000)
    }

    /// The frames this composition's compositors finished so far: drawn, handed back again unchanged, and
    /// the most asked for and not yet finished at once.
    var frameCounts: StudioInstruction.FrameCounts.Counts {
        (videoComposition.instructions.first as? StudioInstruction)?.frameCounts.counts ?? .init()
    }

    #if DEBUG
    /// Frames every Studio compositor was asked for and finished with a picture (drawn, or handed back again)
    /// so far, for scripted checks.
    public static var debugCompositorCounts: (asked: Int, drawn: Int) {
        StudioCompositor.debugCounts
    }
    #endif
}

public enum StudioError: Error, Equatable {
    case noVideo
    case renderFailed
    case readingFailed(String)
    case writingFailed(String)
}

/// The one instruction of a Studio composition: which track is the recording, the renderer, and how the
/// movie's time maps back to the recording's around the cuts.
nonisolated final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    /// The camera's track, when there is one.
    let cameraTrackID: CMPersistentTrackID?
    let cameraTransform: CGAffineTransform
    let renderer: StudioRenderer
    let segments: [StudioComposition.Segment]
    let transitions: [StudioComposition.Transition]
    /// A frame drawn as the one before it may be that one handed back again.
    let reusesFrames: Bool
    let frameCounts = FrameCounts()

    init(
        timeRange: CMTimeRange, trackID: CMPersistentTrackID, extraTrackIDs: [CMPersistentTrackID] = [],
        cameraTrackID: CMPersistentTrackID? = nil, cameraTransform: CGAffineTransform = .identity, renderer: StudioRenderer,
        segments: [StudioComposition.Segment], transitions: [StudioComposition.Transition] = [], reusesFrames: Bool = true
    ) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.cameraTrackID = cameraTrackID
        self.cameraTransform = cameraTransform
        self.renderer = renderer
        self.segments = segments
        self.transitions = transitions
        self.reusesFrames = reusesFrames
        requiredSourceTrackIDs = ([trackID] + extraTrackIDs + [cameraTrackID].compactMap(\.self)).map { NSNumber(value: $0) }
    }

    /// What the compositors did with this instruction's frames, for tests and benchmarks.
    final class FrameCounts: @unchecked Sendable {
        struct Counts: Equatable {
            var drawn = 0
            var reused = 0
            var mostInFlight = 0
        }

        private let lock = NSLock()
        private var values = Counts()

        var counts: Counts { lock.withLock { values } }

        func finished(reused: Bool) {
            lock.withLock {
                if reused { values.reused += 1 } else { values.drawn += 1 }
            }
        }

        func inFlight(_ count: Int) {
            lock.withLock { values.mostInFlight = max(values.mostInFlight, count) }
        }
    }

    /// The recording's time at the movie's `time`.
    func sourceTime(_ time: Double) -> Double {
        StudioComposition.sourceTime(time, in: segments)
    }

    /// The segment owning `movieTime`.
    func segment(at movieTime: Double) -> StudioComposition.Segment? {
        StudioComposition.segment(at: movieTime, in: segments)
    }

    /// Any transition active at `movieTime`.
    func transition(at movieTime: Double) -> StudioComposition.Transition? {
        transitions.first { $0.contains(movieTime) }
    }
}

/// Draws each frame of a Studio composition with its instruction's renderer, a few at once: a frame's picture
/// is put together on one queue and drawn on the GPU while the next is put together, and the frames are
/// finished in the order they were asked for on another. Drawn one at a time, the CPU waited for the GPU
/// and the GPU for the CPU.
///
/// Where nothing drawn changes from one frame to the next (`StudioRenderer.isStill`), with the recording's
/// frame the same one and no camera, the frame drawn last is handed back again: a recording holds one frame
/// for as long as the screen holds still, and the movie asks for sixty a second.
nonisolated final class StudioCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, .cacheIntermediates: false,
    ])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    /// The most frames asked for and not yet finished: one put together, one drawing, one waiting to be
    /// finished. More only holds more of the decoder's frames and the movie's.
    static let framesInFlight = 3

    /// The recording's frames as the decoder makes them, 4:2:0 (a byte and a half a pixel), which Core Image
    /// reads as they are: asked for in BGRA, every frame of a full-screen recording was converted into 66 MB
    /// first, and the frames read ahead took the export past a gigabyte.
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA,
        ],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    /// The movie's frames drawn straight into 4:2:0, as the encoder takes them and the player shows them:
    /// a third the size of BGRA, and nothing for the encoder to convert.
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    /// A frame drawn, kept to be handed back while nothing changes: what it was drawn for, from, and into.
    /// Holding the recording's frame keeps the decoder from filling the same buffer with another. Its buffers
    /// are only read once it is drawn.
    private struct Drawn: @unchecked Sendable {
        let instruction: StudioInstruction
        let renderContext: AVVideoCompositionRenderContext
        let source: CVPixelBuffer
        let time: StudioComposition.FrameTime
        let output: CVPixelBuffer
        let generation: Int
    }

    private let lock = NSLock()
    /// The color space of the frames drawn, read from the first one's tags in each render context.
    private var outputColorSpace: (renderContext: AVVideoCompositionRenderContext, space: CGColorSpace)?
    /// A frame that couldn't be drawn has been reported: once per compositor is enough.
    private var reportedFailure = false
    /// The frames asked for and not yet finished, by the order they came in. Whoever takes one out
    /// finishes it, once: its drawing, or cancelling.
    private var pending: [Int: AVAsynchronousVideoCompositionRequest] = [:]
    private var lastNumber = 0
    /// Moves on with each render context, so a frame drawn for the one before is never kept.
    private var generation = 0
    /// The last frame drawn: only one.
    private var last: Drawn?
    private let slots = DispatchSemaphore(value: framesInFlight)
    private let building = DispatchQueue(label: "OhMyShot.studio.compositor.build", qos: .userInitiated)
    private let finishing = DispatchQueue(label: "OhMyShot.studio.compositor.finish", qos: .userInitiated)
    private static let onFinishing = DispatchSpecificKey<Bool>()

    override init() {
        super.init()
        finishing.setSpecific(key: Self.onFinishing, value: true)
    }

    #if DEBUG
    /// Frames asked for, and finished with a picture, by every compositor so far, for scripted checks.
    nonisolated(unsafe) private static var counts = (asked: 0, drawn: 0)
    private static let countsLock = NSLock()
    static var debugCounts: (asked: Int, drawn: Int) {
        countsLock.withLock { counts }
    }
    #endif

    /// Frames asked for and not yet finished, for tests: none once every one has been.
    var pendingCount: Int { lock.withLock { pending.count } }
    /// How many times this compositor was told to cancel its frames, for tests.
    var cancelCount: Int { lock.withLock { cancels } }
    private var cancels = 0

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        lock.withLock {
            outputColorSpace = nil
            last = nil
            generation += 1
        }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        #if DEBUG
        Self.countsLock.withLock { Self.counts.asked += 1 }
        #endif
        // The decoder waits here while enough frames are on their way, as it waited for each one before.
        slots.wait()
        let (number, inFlight, generation) = lock.withLock {
            lastNumber += 1
            pending[lastNumber] = request
            return (lastNumber, pending.count, generation)
        }
        (request.videoCompositionInstruction as? StudioInstruction)?.frameCounts.inFlight(inFlight)
        building.async { [self] in build(request, number: number, generation: generation) }
    }

    /// Cancels the frames not yet finished, and returns once each has been: none is finished after.
    func cancelAllPendingVideoCompositionRequests() {
        let cancel = { [self] in
            let requests = lock.withLock {
                defer {
                    pending.removeAll()
                    last = nil
                    cancels += 1
                }
                return pending.sorted { $0.key < $1.key }.map(\.value)
            }
            for request in requests {
                slots.signal()
                request.finishCancelledRequest()
            }
        }
        // Every frame is finished on `finishing`, so one being finished now is done when this runs.
        if DispatchQueue.getSpecific(key: Self.onFinishing) == true { cancel() } else { finishing.sync(execute: cancel) }
    }

    /// Puts frame `number` together and starts drawing it, or hands back the last one drawn where it would
    /// come out the same; `finishing` finishes it. `generation` is the render context's when it was asked for.
    private func build(_ request: AVAsynchronousVideoCompositionRequest, number: Int, generation: Int) {
        guard lock.withLock({ pending[number] != nil }) else { return }
        guard let instruction = request.videoCompositionInstruction as? StudioInstruction else {
            return fail(request, number: number)
        }
        let movieTime = request.compositionTime.seconds
        let camera = instruction.cameraTrackID.flatMap { request.sourceFrame(byTrackID: $0) }.map {
            let image = CIImage(cvPixelBuffer: $0)
            return instruction.cameraTransform.isIdentity ? image : image.transformed(by: instruction.cameraTransform)
        }

        let activeTransition = instruction.transition(at: movieTime)
        if let transition = activeTransition {
            switch transition.kind {
            case .crossfade(let outgoing, let incoming):
                if let outBuf = request.sourceFrame(byTrackID: outgoing.trackID),
                   let inBuf = request.sourceFrame(byTrackID: incoming.trackID),
                   let output = request.renderContext.newPixelBuffer() {
                    let outImg = instruction.renderer.image(
                        source: CIImage(cvPixelBuffer: outBuf), camera: camera, segment: outgoing, at: movieTime
                    )
                    let inImg = instruction.renderer.image(
                        source: CIImage(cvPixelBuffer: inBuf), camera: camera, segment: incoming, at: movieTime
                    )
                    let progress = (movieTime - transition.start) / max(transition.end - transition.start, 1e-6)
                    let blended = StudioRenderer.blendCrossfade(
                        from: outImg, to: inImg, progress: progress, canvas: instruction.renderer.layout.canvas
                    )
                    renderAndFinish(
                        blended, into: output, source: inBuf, time: incoming.frameTime(at: movieTime), instruction: instruction,
                        request: request, number: number, generation: generation
                    )
                    return
                }
            case .fadeBlack:
                break
            }
        }

        guard let activeSegment = instruction.segment(at: movieTime) else { return fail(request, number: number) }
        let activeTrackID = activeSegment.trackID == kCMPersistentTrackID_Invalid ? instruction.trackID : activeSegment.trackID
        // A buffer from another track must never be drawn with the active track's redactions.
        guard let source = request.sourceFrame(byTrackID: activeTrackID) else {
            return fail(request, number: number)
        }
        let time = activeSegment.frameTime(at: movieTime)
        if activeTransition == nil, activeSegment.isPrimarySource,
           let kept = reusable(for: request, instruction: instruction, source: source, at: time) {
            finishing.async { [self] in finish(number, with: kept, reused: true) }
            return
        }
        guard let output = request.renderContext.newPixelBuffer() else { return fail(request, number: number) }
        var image = instruction.renderer.image(
            source: CIImage(cvPixelBuffer: source), camera: camera, segment: activeSegment, at: movieTime
        )
        if let activeTransition, case .fadeBlack = activeTransition.kind {
            let mid = (activeTransition.start + activeTransition.end) / 2
            let half = max((activeTransition.end - activeTransition.start) / 2, 1e-6)
            let blackness = max(0, 1 - abs(movieTime - mid) / half)
            image = StudioRenderer.applyFadeToBlack(image, blackness: blackness, canvas: instruction.renderer.layout.canvas)
        }
        renderAndFinish(
            image, into: output, source: source, time: time, instruction: instruction,
            request: request, number: number, generation: generation
        )
    }

    private func renderAndFinish(
        _ image: CIImage, into output: CVPixelBuffer, source: CVPixelBuffer, time: StudioComposition.FrameTime,
        instruction: StudioInstruction, request: AVAsynchronousVideoCompositionRequest, number: Int, generation: Int
    ) {
        let drawing: Drawing
        do {
            let task = try Self.startDrawing(
                image, into: output, canvas: instruction.renderer.layout.canvas, colorSpace: colorSpace(of: output, in: request.renderContext)
            )
            let drawn = Drawn(
                instruction: instruction, renderContext: request.renderContext, source: source, time: time, output: output, generation: generation
            )
            drawing = Drawing(task: task, drawn: drawn)
        } catch {
            return fail(request, number: number)
        }
        finishing.async { [self] in
            do {
                _ = try drawing.task.waitUntilCompleted()
            } catch {
                return fail(request, number: number)
            }
            finish(number, with: drawing.drawn, reused: false)
        }
    }

    /// Starts drawing `image`'s `canvas` into `output`, in `colorSpace`, as `CIContext.render(_:to:bounds:colorSpace:)`
    /// draws it, without waiting for the GPU.
    static func startDrawing(_ image: CIImage, into output: CVPixelBuffer, canvas: CGSize, colorSpace: CGColorSpace) throws -> CIRenderTask {
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = colorSpace
        return try context.startTask(toRender: image, from: CGRect(origin: .zero, size: canvas), to: destination, at: .zero)
    }

    /// A frame being drawn on the GPU, and what it will be once it is.
    private struct Drawing: @unchecked Sendable {
        let task: CIRenderTask
        let drawn: Drawn
    }

    /// The last frame drawn, when this one, `time` in the recording from `source`, would come out the same:
    /// the same composition and render context, the same recording's frame, no camera, and nothing else
    /// drawn changed between the two times.
    private func reusable(
        for request: AVAsynchronousVideoCompositionRequest, instruction: StudioInstruction, source: CVPixelBuffer,
        at time: StudioComposition.FrameTime
    ) -> Drawn? {
        guard instruction.reusesFrames, instruction.cameraTrackID == nil, let drawn = lock.withLock({ last }),
              drawn.instruction === instruction, drawn.renderContext === request.renderContext, drawn.source === source,
              instruction.renderer.isStill(from: drawn.time, to: time) else { return nil }
        return drawn
    }

    /// Finishes frame `number` with `drawn`'s picture, unless it was cancelled meanwhile. A frame just drawn,
    /// for the render context still current, is kept for the frames after it. On `finishing`.
    private func finish(_ number: Int, with drawn: Drawn, reused: Bool) {
        let request: AVAsynchronousVideoCompositionRequest? = lock.withLock {
            guard let request = pending.removeValue(forKey: number) else { return nil }
            if !reused, drawn.generation == generation { last = drawn }
            return request
        }
        guard let request else { return }
        // The slot first: finishing may ask for the next frame at once.
        slots.signal()
        request.finish(withComposedVideoFrame: drawn.output)
        drawn.instruction.frameCounts.finished(reused: reused)
        #if DEBUG
        Self.countsLock.withLock { Self.counts.drawn += 1 }
        #endif
    }

    /// Says why frame `number` couldn't be drawn, and finishes it with that, on `finishing`.
    private func fail(_ request: AVAsynchronousVideoCompositionRequest, number: Int) {
        report(request)
        let finish: @Sendable () -> Void = { [self] in
            guard let request = lock.withLock({ pending.removeValue(forKey: number) }) else { return }
            slots.signal()
            request.finish(with: StudioError.renderFailed)
        }
        if DispatchQueue.getSpecific(key: Self.onFinishing) == true { finish() } else { finishing.async(execute: finish) }
    }

    /// Says once why a frame couldn't be drawn.
    private func report(_ request: AVAsynchronousVideoCompositionRequest) {
        let first = lock.withLock {
            defer { reportedFailure = true }
            return !reportedFailure
        }
        guard first else { return }
        let instruction = request.videoCompositionInstruction as? StudioInstruction
        let recording = instruction.map { request.sourceFrame(byTrackID: $0.trackID) != nil } ?? false
        Log.studio.error("A Studio frame couldn't be drawn at \(request.compositionTime.seconds, format: .fixed(precision: 3), privacy: .public) s: instruction \(instruction != nil, privacy: .public), recording's frame \(recording, privacy: .public), tracks \(request.sourceTrackIDs.map(\.int32Value), privacy: .public)")
    }

    /// The color space a frame is tagged with (the composition's), the one it is drawn in.
    private func colorSpace(of buffer: CVPixelBuffer, in renderContext: AVVideoCompositionRenderContext) -> CGColorSpace {
        lock.lock()
        defer { lock.unlock() }
        if let outputColorSpace, outputColorSpace.renderContext === renderContext { return outputColorSpace.space }
        let made = CVBufferCopyAttachments(buffer, .shouldPropagate)
            .flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() } ?? Self.colorSpace
        outputColorSpace = (renderContext, made)
        return made
    }
}
