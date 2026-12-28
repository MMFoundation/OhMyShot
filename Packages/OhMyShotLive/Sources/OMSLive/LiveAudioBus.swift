import Foundation
import Synchronization

/// The program's 48 kHz mix must keep advancing while WindowServer, Core Image or a display
/// stalls. One serial worker owns both audio timelines. It never calls back into the render queue.
final class LiveAudioBus: @unchecked Sendable {
    private struct Output {
        let lease: LiveOutputLease
        let append: @Sendable (LivePCM, Double) -> Void
        var timeline: LiveTimeline

        mutating func write(_ pcm: LivePCM) {
            if let (block, time) = timeline.audio(pcm, until: lease.cutoff) { append(block, time) }
        }
    }

    let mixer = LiveMixer()
    private let queue = DispatchQueue(label: "OhMyShot.Live.Audio", qos: .userInitiated,
                                      autoreleaseFrequency: .workItem)
    private let lostFrames = Mutex(0)
    private var movie: Output?
    private var stream: Output?
    private var monitoring = false
    private var closed = false
    private var timer: DispatchSourceTimer?
    private var clock = LiveAudioClock()

    var droppedMilliseconds: Int { lostFrames.withLock { $0 / (LivePCM.rate / 1_000) } }

    deinit { timer?.cancel() }

    func monitor(_ enabled: Bool) {
        queue.async { [self] in
            guard !closed, monitoring != enabled else { return }
            monitoring = enabled
            schedule()
        }
    }

    /// The first admitted video frame establishes the sink's origin, including when it starts in
    /// the middle of a shared mix block. Its append is queued before any corresponding audio.
    func attach(_ lease: LiveOutputLease, origin: Double,
                append: @escaping @Sendable (LivePCM, Double) -> Void) {
        queue.async { [self] in
            guard !closed else { return }
            let output = Output(lease: lease, append: append, timeline: LiveTimeline(audioOrigin: origin))
            switch lease.kind {
            case .movie: movie = output
            case .stream: stream = output
            }
            schedule()
        }
    }

    /// Allow a late callback only through the original Stop instant. A delayed render worker
    /// must not add another full capture-delay wait after that deadline has already passed.
    func detach(_ lease: LiveOutputLease) async {
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard let end = lease.cutoff, contains(lease) else { return reply.resume() }
                let delay = closed ? 0 : max(0, end + LiveAudioClock.delay - LiveEngine.now)
                queue.asyncAfter(deadline: .now() + delay) { [self] in
                    defer { reply.resume() }
                    guard contains(lease) else { return }
                    mix(through: end, draining: true)
                    switch lease.kind {
                    case .movie: movie = nil
                    case .stream: stream = nil
                    }
                    schedule()
                }
            }
        }
    }

    func stopForPrivacy() {
        queue.async { [self] in
            closed = true
            stream = nil
            monitoring = false
            timer?.cancel()
            timer = nil
            // The local movie can still finish its pre-cutoff tail without advancing through sleep.
        }
    }

    private func contains(_ lease: LiveOutputLease) -> Bool {
        switch lease.kind {
        case .movie: movie?.lease === lease
        case .stream: stream?.lease === lease
        }
    }

    private func schedule() {
        guard !closed else { return }
        guard monitoring || movie != nil || stream != nil else {
            timer?.cancel()
            timer = nil
            clock = LiveAudioClock()
            return
        }
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, !self.closed, self.timer != nil else { return }
            self.mix(through: LiveEngine.now)
        }
        self.timer = timer
        timer.resume()
    }

    private func mix(through now: Double, draining: Bool = false) {
        let before = clock.skipped
        while let slice = clock.next(at: now, draining: draining) {
            let pcm = mixer.render(hostTime: slice.time, frames: slice.frames)
            movie?.write(pcm)
            stream?.write(pcm)
        }
        let skipped = clock.skipped - before
        if skipped > 0 { lostFrames.withLock { $0 += skipped } }
    }
}
