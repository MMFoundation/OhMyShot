import Foundation
import Observation
import OMSCore
import OMSLive

/// One immutable authorization. A Preview edit must not change the approved public inputs.
struct LiveStreamApproval: Equatable, Sendable {
    let profile: LiveProfile
    let program: LiveScene
    let sources: Set<UUID>
    let missing: Set<UUID>
    let audio: Set<LiveAudioInput>
    let disconnected: Set<LiveAudioInput>
}

@MainActor @Observable
final class LiveStreamSession {
    enum Stage { case readingKey, attaching, attached, stopping }
    let approval: LiveStreamApproval
    let attempt: LiveStreamAttempt
    var stage = Stage.readingKey
    var hasStarted = false
    @ObservationIgnored var candidate: String?

    init(approval: LiveStreamApproval) {
        self.approval = approval
        attempt = LiveStreamAttempt(requiredSourceIDs: approval.sources)
    }
}

extension LiveStudioModel {
    var streaming: Bool { streamSession?.stage == .attached || isStoppingStream }
    var isPreparingStream: Bool { streamSession?.stage == .readingKey || streamSession?.stage == .attaching }
    var isStoppingStream: Bool { streamSession?.stage == .stopping }
    var canStopStream: Bool { !closing && streamSession != nil && !isStoppingStream }
    var awaitingFirstVideo: Bool { streamSession?.hasStarted == false && !isStoppingStream }

    var programSources: Set<UUID> {
        guard let program = desk.program.current else { return [] }
        return Set(program.layers.filter { $0.visible && $0.opacity > 0 }.map(\.sourceID))
    }

    var missingProgramSources: Set<UUID> {
        programSources.subtracting(videoStatus.shownSources.intersection(titles.keys))
    }

    private var streamApproval: LiveStreamApproval? {
        guard let program = desk.program.current else { return nil }
        let missing = missingProgramSources
        let available = programSources.subtracting(missing)
        guard !available.isEmpty else { return nil }
        return LiveStreamApproval(profile: desk.profile, program: program, sources: available, missing: missing,
                                  audio: enabledAudio, disconnected: reconnectable)
    }

    /// The sheet verifies the exact destination, and requires separate consent for known missing sources.
    /// Keep the pending attempt revocable even while a synchronous Keychain prompt is blocking a worker.
    func goLive(profile: LiveProfile, key: String, remember: Bool, acknowledgedMissing: Set<UUID> = []) {
        guard !closing, streamSession == nil, !audioBusy, work[.key] == nil, (!remember || libraryReadable),
              profile == desk.profile, let destination = profile.destination else { return }
        guard canStart, let approval = streamApproval, approval.missing == acknowledgedMissing else {
            notices[.stream] = Self.message(for: .sourceChanged)
            return
        }
        notices[.stream] = nil
        let session = LiveStreamSession(approval: approval)
        streamSession = session
        streamReport = LiveStreamReport()
        let pendingWrite = keyWrites[profile.id]?.task
        let field = Self.credentialField
        let task = Task { [weak self, secrets, hub] in
            do {
                try Task.checkCancellation()
                let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let value: String
                if key.isEmpty {
                    await pendingWrite?.value
                    try Task.checkCancellation()
                    let stored = await Task.detached {
                        LiveStreamCredential.read(secrets.secret(field, of: profile.id), for: destination)
                    }.value
                    guard let stored else { throw LiveEngineError.missingDestination }
                    value = stored
                } else {
                    value = entered
                }
                try Task.checkCancellation()
                try LivePublisher.validate(server: destination.server, key: value)
                // The last monitor frame can predate a lease revocation. Check only the Program inputs.
                let ready = await Task.detached {
                    Set(hub.frames(for: approval.sources.union(approval.missing)).keys)
                }.value
                try Task.checkCancellation()
                guard let self, streamSession === session, !closing else { return }
                // Surface pressure can briefly hide a monitor picture without invalidating its inputs.
                guard !transitioning, !audioBusy, !videoStatus.renderingFailed,
                      approval == streamApproval, ready == approval.sources else {
                    throw LiveEngineError.sourceChanged
                }
                if remember && !entered.isEmpty { session.candidate = value }
                session.stage = .attaching
                try await engine.publish(to: destination, key: value,
                                         audio: !approval.audio.isEmpty || !approval.disconnected.isEmpty,
                                         attempt: session.attempt)
                guard streamSession === session, !closing, !Task.isCancelled, session.stage == .attaching else {
                    // Stop may have won just after attachment and before this continuation resumed.
                    try? await engine.stopStreaming(attempt: session.attempt)
                    releaseStream(session)
                    return
                }
                session.stage = .attached
                setStreamWork(nil, for: session)
                updateEngine()
            } catch {
                guard let self, streamSession === session else { return }
                if !closing && !Task.isCancelled && session.stage != .stopping {
                    notices[.stream] = Self.startFailure(error)
                }
                releaseStream(session)
            }
        }
        setStreamWork(task, for: session)
    }

    /// A late source callback must not interrupt an established stream or change its missing-source cover.
    func recheckPendingStream() {
        guard let session = streamSession, awaitingFirstVideo else { return }
        let current = engine.snapshot
        if current.streamAttemptID == session.attempt.id && current.hasEverSentVideo {
            session.hasStarted = true
            return
        }
        if session.approval != streamApproval {
            notices[.stream] = Self.message(for: .sourceChanged)
            endStream()
        }
    }

    func refreshStream(_ snapshot: LiveMonitor) {
        if isPreparingStream { streamReport?.preparing() }
        guard let session = streamSession, session.stage == .attached,
              snapshot.streamAttemptID == session.attempt.id else { return }
        streamReport?.update(snapshot)
        if snapshot.streamFailed {
            notices[.stream] = Self.message(for: snapshot.streamFailure ?? .network)
            endStream()
            return
        }
        if snapshot.hasEverSentVideo { session.hasStarted = true }
        if !session.hasStarted && session.approval != streamApproval {
            notices[.stream] = Self.message(for: .sourceChanged)
            endStream()
            return
        }
        if snapshot.streamAccepted { saveAcceptedKey(for: session) }
    }

    func endStream() {
        guard let session = streamSession, session.stage != .stopping else { return }
        // Cut admission, retries and incomplete negotiation on the caller's stack, before scheduling a drain.
        engine.requestStopStreaming(attempt: session.attempt)
        session.candidate = nil
        streamReport?.finish()
        let previous = session.stage
        session.stage = .stopping
        switch previous {
        case .readingKey:
            work[.streaming]?.cancel()
            // No engine attachment is possible yet. A subsequent Go Live need not wait for this read.
            releaseStream(session)
        case .attaching:
            // The startup task owns teardown until we know whether attachment succeeded.
            work[.streaming]?.cancel()
        case .attached:
            let task = Task { [self] in
                defer { releaseStream(session) }
                do { try await engine.stopStreaming(attempt: session.attempt) }
                catch {
                    if !closing && streamSession === session && notices[.stream] == nil {
                        notices[.stream] = Self.message(for: .encoder)
                    }
                }
                let final = engine.snapshot
                if !closing && streamSession === session && final.streamAttemptID == session.attempt.id {
                    streamReport?.updateTotals(final)
                }
            }
            setStreamWork(task, for: session)
        case .stopping: break
        }
    }

    private func releaseStream(_ session: LiveStreamSession) {
        guard streamSession === session else { return }
        session.candidate = nil
        setStreamWork(nil, for: session)
        streamSession = nil
        streamReport?.finish()
        updateEngine()
    }

    /// Only the matching server's acceptance commits a new credential. Consume the candidate before
    /// scheduling the write so a reconnect or another monitor refresh cannot save it again.
    private func saveAcceptedKey(for session: LiveStreamSession) {
        let profile = session.approval.profile
        guard let key = session.candidate, let destination = profile.destination else { return }
        session.candidate = nil
        let field = Self.credentialField
        let id = UUID()
        let previous = keyWrites[profile.id]?.task
        let task = Task { [self] in
            await previous?.value
            let secrets = secrets
            do {
                try await Task.detached {
                    let stored = try LiveStreamCredential.storedValue(key: key, for: destination)
                    try secrets.setSecret(stored, field: field, of: profile.id)
                }.value
                if keyWrites[profile.id]?.id == id && failedKeyProfile == profile.id {
                    notices[.credential] = nil
                    failedKeyProfile = nil
                }
            } catch {
                if !closing && keyWrites[profile.id]?.id == id && work[.key] == nil {
                    failedKeyProfile = profile.id
                    notices[.credential] = String(localized: "The stream key couldn’t be saved. Enter it again next time.")
                }
            }
            if keyWrites[profile.id]?.id == id { keyWrites[profile.id] = nil }
        }
        keyWrites[profile.id] = (id, task)
    }

    func forgetKey(for profile: LiveProfile, removingProfile: Bool = false) {
        guard !locked, !removingProfile || desk.library.profiles.count > 1 else { return }
        perform(.key, { [self] in
            // No new stream can start while .key is held. A previously approved write must finish first.
            await keyWrites[profile.id]?.task.value
            let field = Self.credentialField
            let secrets = secrets
            let removed = await Task.detached { secrets.removeSecretIfPresent(field, of: profile.id) }.value
            guard removed else { throw LiveEngineError.missingDestination }
            if removingProfile { removeProfileAfterKeyDeletion(profile.id) }
        }, failure: String(localized: "Keychain couldn’t remove the key. The profile is unchanged."))
    }

    private static func startFailure(_ error: any Error) -> String {
        switch error {
        case LiveEngineError.missingDestination:
            String(localized: "No saved key is available for this server. Enter a stream key or check Keychain access.")
        case LivePublishError.invalidKey:
            String(localized: "Check the stream key for spaces or invalid characters.")
        case LiveEngineError.sourceChanged, LiveEngineError.noProgram:
            message(for: .sourceChanged)
        default:
            String(localized: "Couldn’t start the stream. Check the stream key, Keychain access, program and encoder.")
        }
    }

    /// Never relay descriptions supplied by a server. They may contain a credential or account name.
    static func message(for failure: LivePublishFailure) -> String {
        switch failure {
        case .rejected: String(localized: "The server rejected the stream. Check your access and stream key.")
        case .nameInUse: String(localized: "This stream is already in use. Stop the other broadcast or use a different key.")
        case .invalidApplication: String(localized: "Check the application path in the server address.")
        case .serverClosed: String(localized: "The server closed the stream.")
        case .serverError: String(localized: "The streaming server reported an error. Try again later.")
        case .protocolError: String(localized: "The server returned an unexpected RTMP response. Check the server address.")
        case .tls: String(localized: "Couldn’t verify the secure connection. Check the server name and certificate.")
        case .dns: String(localized: "Couldn’t find the streaming server. Check its name and your network.")
        case .network: String(localized: "The stream stopped. Check the server and network connection.")
        case .timeout: String(localized: "The streaming server didn’t respond in time.")
        case .stalled: String(localized: "The stream stalled. Check your upload speed or lower the bitrate.")
        case .encoder: String(localized: "The stream stopped with an encoder error.")
        case .oversizedFrame: String(localized: "A video frame is too large to stream. Lower the resolution or bitrate.")
        case .sourceChanged: String(localized: "Program or its audio changed. Review the inputs and choose Go Live again.")
        }
    }
}
