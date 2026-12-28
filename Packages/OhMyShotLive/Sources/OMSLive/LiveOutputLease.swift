import Foundation
import Synchronization

/// A single Go Live authorization. The UI creates it before any asynchronous credential lookup.
/// Cancel can revoke a token even when publish() has not yet reached the engine.
public final class LiveStreamAttempt: Sendable {
    public let requiredSourceIDs: Set<UUID>
    public var id: UUID { lease.id }
    let lease = LiveOutputLease(.stream)

    /// Pass the exact visible inputs approved by the operator. Direct clients can omit this check.
    public init(requiredSourceIDs: Set<UUID> = []) {
        self.requiredSourceIDs = requiredSourceIDs
    }
}

/// One identity and one capture boundary per sink, shared by the video and audio workers.
/// The engine gate serializes attachment and revocation. Neither worker owns the Stop clock.
final class LiveOutputLease: Sendable {
    enum Kind: Sendable { case movie, stream }
    let id = UUID()
    let kind: Kind
    private struct State {
        var claimed = false
        var cutoff: Double?
        var finishing: Task<Void, any Error>?
    }

    private let state = Mutex(State())

    init(_ kind: Kind) { self.kind = kind }

    var cutoff: Double? { state.withLock { $0.cutoff } }

    func claim() throws {
        try state.withLock { state in
            guard state.cutoff == nil else { throw CancellationError() }
            guard !state.claimed else { throw LiveEngineError.alreadyRunning }
            state.claimed = true
        }
    }

    /// The caller may still be waiting on a credential. Once claimed, only the engine holding
    /// this lease may stop it, even if a late callback still has the public attempt token.
    func cancelPreparation(at instant: Double) {
        state.withLock { state in
            guard !state.claimed, state.cutoff == nil else { return }
            state.cutoff = instant
        }
    }

    /// Repeated Stop, close during a drain, and a canceled startup must never extend a cutoff.
    @discardableResult
    func stop(at instant: Double) -> Bool {
        state.withLock { state in
            if let earlier = state.cutoff {
                state.cutoff = min(earlier, instant)
                return false
            }
            state.cutoff = instant
            return true
        }
    }

    /// Multiple callers observe the same drain and the same finalization result.
    func finishOnce(_ action: @escaping @Sendable () async throws -> Void) async throws {
        let work = state.withLock { state in
            if let work = state.finishing { return work }
            let work = Task { try await action() }
            state.finishing = work
            return work
        }
        try await work.value
    }
}
