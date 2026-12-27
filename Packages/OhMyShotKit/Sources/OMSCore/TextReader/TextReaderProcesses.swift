import Darwin
import Dispatch
import Foundation
import Synchronization

final class TextReaderProcesses: Sendable {
    static let shared = TextReaderProcesses()

    static let defaultIdleTimeout: Duration = .seconds(120)
    static let defaultVLMIdleTimeout: Duration = .seconds(60)
    static let defaultMaxIdleWorkers = 2

    private struct Entry {
        var process: Process?
        var worker: TextReaderWorker?
        // The job owns its input and admission across retries. Only a final failure hands them to the exit handler.
        var finishOnExit = false
        var pendingVLMWrite: (@Sendable () -> Void)?
        let temporaryInput: URL?
        let cancel: @Sendable () -> Void
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var idleWorkers: [TextReaderWorker] = []
        var vlm: String?
        // A retiring process can still hold the weights after the next job has been admitted.
        var vlmWorker: TextReaderWorker?
        var waiting: [(id: String, continuation: CheckedContinuation<Void, Error>)] = []
        var shuttingDown = false

        mutating func removeIdleVLMWorkers(into retired: inout [TextReaderWorker]) {
            idleWorkers.removeAll { worker in
                guard worker.snapshot.vlmLoaded else { return false }
                retired.append(worker)
                return true
            }
        }

        mutating func writeVLMIfReady() {
            guard let id = vlm, let entry = entries[id], !entry.finishOnExit,
                  let write = entry.pendingVLMWrite, let worker = entry.worker, worker.activeJobID == id,
                  vlmWorker == nil || vlmWorker === worker else { return }
            vlmWorker = worker
            entries[id]?.pendingVLMWrite = nil
            write()
        }
    }

    private let state = Mutex(State())
    private let currentPressure: @Sendable () -> MemoryPressure
    private let idleTimeout: Duration
    private let vlmIdleTimeout: Duration
    private let maxIdleWorkers: Int
    private let pressureSource: (any DispatchSourceMemoryPressure)?

    init(
        currentPressure: @escaping @Sendable () -> MemoryPressure = MemoryPressure.current,
        idleTimeout: Duration = TextReaderProcesses.defaultIdleTimeout,
        vlmIdleTimeout: Duration = TextReaderProcesses.defaultVLMIdleTimeout,
        maxIdleWorkers: Int = TextReaderProcesses.defaultMaxIdleWorkers,
        monitorsSystemPressure: Bool = true
    ) {
        self.currentPressure = currentPressure
        self.idleTimeout = idleTimeout
        self.vlmIdleTimeout = vlmIdleTimeout
        self.maxIdleWorkers = max(0, maxIdleWorkers)
        if monitorsSystemPressure {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
            self.pressureSource = source
            source.setEventHandler { [weak self] in
                self?.evictIdleWorkers()
            }
            source.resume()
        } else {
            self.pressureSource = nil
        }
    }

    deinit {
        pressureSource?.cancel()
    }

    var idleWorkerCount: Int {
        state.withLock { $0.idleWorkers.count }
    }

    func register(_ id: String, temporaryInput: URL?, cancel: @escaping @Sendable () -> Void) throws {
        let registered = state.withLock { state in
            guard !state.shuttingDown else { return false }
            state.entries[id] = Entry(temporaryInput: temporaryInput, cancel: cancel)
            return true
        }
        if !registered {
            if let temporaryInput { try? FileManager.default.removeItem(at: temporaryInput) }
            throw CancellationError()
        }
    }

    func admitVLM(_ id: String, until deadline: ContinuousClock.Instant) async throws -> MemoryPressure {
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            reject(id, with: TextReaderTool.Failure.timedOut)
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock { state in
                    if Task.isCancelled || state.shuttingDown {
                        continuation.resume(throwing: CancellationError())
                    } else if ContinuousClock.now >= deadline {
                        continuation.resume(throwing: TextReaderTool.Failure.timedOut)
                    } else if state.vlm == nil {
                        state.vlm = id
                        continuation.resume()
                    } else {
                        state.waiting.append((id, continuation))
                    }
                }
            }
        } onCancel: {
            self.reject(id, with: CancellationError())
        }
        try Task.checkCancellation()
        return currentPressure()
    }

    private func reject(_ id: String, with error: any Error) {
        state.withLock { state in
            guard let index = state.waiting.firstIndex(where: { $0.id == id }) else { return }
            state.waiting.remove(at: index).continuation.resume(throwing: error)
        }
    }

    func launch(_ process: Process, for id: String) throws {
        try state.withLock { state in
            guard !state.shuttingDown else { throw CancellationError() }
            try process.run()
            state.entries[id]?.process = process
        }
    }

    private static func eligible(
        _ worker: TextReaderWorker, snapshot: TextReaderWorker.Snapshot, helper: URL,
        priority: QualityOfService, resources: ActiveResources, vlmKey: String?
    ) -> Bool {
        snapshot.isReusable && (!snapshot.vlmLoaded || vlmKey.map(snapshot.loadedKeys.contains) == true)
            && worker.helper == helper && worker.resources === resources && worker.priority.rawValue >= priority.rawValue
    }

    /// Checks out a compatible warm idle worker for `job`, preferring workers that already hold its requested packs.
    /// Enforces that pure non-VLM jobs never borrow a VLM-loaded worker and that at most one VLM worker exists.
    func checkoutWorker(
        for job: TextReaderWire.Job,
        id: String,
        helper: URL,
        priority: QualityOfService,
        resources: ActiveResources
    ) throws -> TextReaderWorker? {
        let canReuse = job.keepAlive == true && maxIdleWorkers > 0
        guard canReuse || job.vlm != nil else { return nil }
        let targetHelper = helper.standardizedFileURL
        let vlmKey = job.vlm.map { "vlm:\($0)" }
        let result: (worker: TextReaderWorker?, retired: [TextReaderWorker]) = try state.withLock { state in
            guard !state.shuttingDown, state.entries[id] != nil else { throw CancellationError() }
            var retired: [TextReaderWorker] = []
            var bestIndex: Int?
            var bestScore = Int.min
            var bestLastUsed: ContinuousClock.Instant?

            var index = 0
            while canReuse, index < state.idleWorkers.count {
                let candidate = state.idleWorkers[index]
                let snap = candidate.snapshot
                guard snap.isReusable else {
                    retired.append(state.idleWorkers.remove(at: index))
                    continue
                }
                defer { index += 1 }
                guard Self.eligible(
                    candidate, snapshot: snap, helper: targetHelper, priority: priority, resources: resources, vlmKey: vlmKey
                ) else { continue }

                let score = Self.affinityScore(of: snap, for: job)
                if bestIndex == nil || score > bestScore || (score == bestScore && snap.lastUsed > (bestLastUsed ?? snap.lastUsed)) {
                    bestIndex = index
                    bestScore = score
                    bestLastUsed = snap.lastUsed
                }
            }

            let worker = bestIndex.map { state.idleWorkers.remove(at: $0) }
            if let worker {
                worker.cancelIdleTimer()
                worker.activeJobID = id
                state.entries[id]?.worker = worker
            }
            // This job can load the VLM even if it borrowed a lightweight worker or runs only once.
            if job.vlm != nil { state.removeIdleVLMWorkers(into: &retired) }
            return (worker, retired)
        }
        for worker in result.retired { worker.retireGracefully() }
        return result.worker
    }

    func launchWorker(_ worker: TextReaderWorker, for id: String) throws {
        try state.withLock { state in
            guard !state.shuttingDown, state.entries[id] != nil else { throw CancellationError() }
            try worker.process.run()
            worker.activeJobID = id
            state.entries[id]?.worker = worker
        }
    }

    /// Keep the replacement on stdin until any previous VLM process has really exited. The job's deadline
    /// and cancellation handler remain active while waiting, and the actual write runs outside the lock.
    func writeJob(
        _ line: Data, for job: TextReaderWire.Job, to worker: TextReaderWorker,
        sink: AsyncStream<TextReaderWorker.Event>.Continuation
    ) {
        let write: @Sendable () -> Void = { worker.write(line, closeAfter: job.keepAlive != true, sink: sink) }
        guard job.vlm != nil else { return write() }
        state.withLock { state in
            state.entries[job.id]?.pendingVLMWrite = write
            state.writeVLMIfReady()
        }
    }

    /// Detaches a reused worker that died before producing any output so the caller can retry on a fresh worker
    /// without losing its registration, temporary input file, or VLM admission slot.
    func detachFailedWorker(_ worker: TextReaderWorker, for id: String) {
        state.withLock { state in
            worker.activeJobID = nil
            if state.entries[id]?.worker === worker {
                state.entries[id]?.worker = nil
                state.entries[id]?.pendingVLMWrite = nil
            }
        }
        worker.stop()
    }

    /// Returns a healthy persistent worker to the idle pool (releasing the job's registration and VLM slot atomically
    /// so queued waiters immediately reuse it), or retires it when ineligible or under memory pressure.
    func parkOrRetire(
        _ worker: TextReaderWorker,
        for id: String,
        job: TextReaderWire.Job,
        answer: TextReaderWire.Answer
    ) {
        let now = ContinuousClock.now
        let vlmLoaded = answer.vlmLoaded == true
        let vlmUsed = answer.vlmUsed == true || (vlmLoaded && {
            if case .warmVLM = job.mode { return true }
            if case .vlm = job.mode { return true }
            return false
        }())
        worker.updateAfterJob(
            loadedKeys: Self.loadedKeys(for: job, answer: answer),
            vlmLoaded: vlmLoaded,
            vlmUsed: vlmUsed,
            now: now
        )
        let pressure = max(currentPressure(), job.pressure ?? .normal)
        let outcome: (temporaryInput: URL?, retired: [TextReaderWorker]) = state.withLock { state in
            worker.activeJobID = nil
            let snap = worker.snapshot
            if !snap.vlmLoaded, state.vlmWorker === worker { state.vlmWorker = nil }
            var ttl = idleTimeout
            if snap.vlmLoaded {
                let vlmDeadline = (snap.lastVLMUsed ?? now) + vlmIdleTimeout
                ttl = min(ttl, vlmDeadline - now)
            }
            var retired: [TextReaderWorker] = []
            if pressure == .normal, !state.shuttingDown, maxIdleWorkers > 0, snap.isReusable, ttl > .zero {
                if snap.vlmLoaded { state.removeIdleVLMWorkers(into: &retired) }
                while state.idleWorkers.count >= maxIdleWorkers {
                    retired.append(state.idleWorkers.removeFirst())
                }
                state.idleWorkers.append(worker)
                worker.scheduleIdleRetirement(after: ttl) { [weak self] expired in
                    self?.retireIdleWorker(expired)
                }
            } else {
                retired.append(worker)
            }
            let file = finishLocked(&state, id: id)
            return (file, retired)
        }

        if let file = outcome.temporaryInput { try? FileManager.default.removeItem(at: file) }
        for doomed in outcome.retired { doomed.retireGracefully() }
        if pressure > .normal {
            evictIdleWorkers()
        }
    }

    /// The exit may race ahead of this handoff. Either side can finish the job, under the same lock.
    func stopWorker(_ worker: TextReaderWorker, for id: String) {
        let file: URL? = state.withLock { state in
            guard state.entries[id]?.worker === worker else { return nil }
            guard worker.activeJobID == id else { return finishLocked(&state, id: id) }
            state.entries[id]?.finishOnExit = true
            state.entries[id]?.pendingVLMWrite = nil
            return nil
        }
        worker.stop()
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func workerDidExit(_ worker: TextReaderWorker) {
        let file: URL? = state.withLock { state in
            state.idleWorkers.removeAll { $0 === worker }
            if state.vlmWorker === worker {
                state.vlmWorker = nil
                state.writeVLMIfReady()
            }
            guard let id = worker.activeJobID else { return nil }
            worker.activeJobID = nil
            guard let entry = state.entries[id], entry.worker === worker, entry.finishOnExit else { return nil }
            return finishLocked(&state, id: id)
        }
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func hasWarmWorker(
        loadedKey: String,
        helper: URL,
        priority: QualityOfService = .userInitiated,
        resources: ActiveResources = .shared
    ) -> Bool {
        let targetHelper = helper.standardizedFileURL
        return state.withLock { state in
            state.idleWorkers.contains { worker in
                let snap = worker.snapshot
                return snap.loadedKeys.contains(loadedKey) && Self.eligible(
                    worker, snapshot: snap, helper: targetHelper, priority: priority,
                    resources: resources, vlmKey: loadedKey.hasPrefix("vlm:") ? loadedKey : nil
                )
            }
        }
    }

    func evictIdleWorkers() {
        let workers = state.withLock { state -> [TextReaderWorker] in
            let current = state.idleWorkers
            state.idleWorkers.removeAll()
            return current
        }
        for worker in workers {
            worker.retireGracefully()
        }
    }

    func finished(_ id: String) {
        let file = state.withLock { state in finishLocked(&state, id: id) }
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func terminateAll() {
        pressureSource?.cancel()
        let (entries, idle) = state.withLock { state -> ([Entry], [TextReaderWorker]) in
            state.shuttingDown = true
            for waiter in state.waiting { waiter.continuation.resume(throwing: CancellationError()) }
            state.waiting.removeAll()
            let entries = Array(state.entries.values)
            state.entries.removeAll()
            state.vlm = nil
            var idle = state.idleWorkers
            if let resident = state.vlmWorker, resident.activeJobID == nil, !idle.contains(where: { $0 === resident }) {
                idle.append(resident)
            }
            state.vlmWorker = nil
            state.idleWorkers.removeAll()
            return (entries, idle)
        }
        for worker in idle {
            worker.killImmediately()
        }
        for entry in entries {
            if let worker = entry.worker {
                worker.killImmediately()
            } else if let process = entry.process, process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
            }
            if let file = entry.temporaryInput { try? FileManager.default.removeItem(at: file) }
            entry.cancel()
        }
    }

    func retireIdleWorker(_ worker: TextReaderWorker) {
        let removed: Bool = state.withLock { state in
            guard let index = state.idleWorkers.firstIndex(where: { $0 === worker }) else { return false }
            state.idleWorkers.remove(at: index)
            return true
        }
        if removed {
            worker.retireGracefully()
        }
    }

    private func finishLocked(_ state: inout State, id: String) -> URL? {
        if state.vlm == id {
            if state.waiting.isEmpty {
                state.vlm = nil
            } else {
                let next = state.waiting.removeFirst()
                state.vlm = next.id
                next.continuation.resume()
            }
        }
        return state.entries.removeValue(forKey: id)?.temporaryInput
    }

    private static func affinityScore(of snapshot: TextReaderWorker.Snapshot, for job: TextReaderWire.Job) -> Int {
        var score = 0
        // A matching resident VLM takes precedence over any combination of smaller packs.
        if snapshot.vlmLoaded { return Int.max }
        if let formula = job.formula, snapshot.loadedKeys.contains("formula:\(formula)") { score += 60 }
        if let formulas = job.formulas, snapshot.loadedKeys.contains("formula:\(formulas)") { score += 40 }
        if let pack = job.pack, snapshot.loadedKeys.contains("pack:\(pack)") { score += 35 }
        if let layoutPack = job.formulas ?? job.vlm, snapshot.loadedKeys.contains("layout:\(layoutPack)") { score += 25 }
        if job.mode == .text, snapshot.loadedKeys.contains("vision") { score += 10 }
        return score
    }

    private static func loadedKeys(for job: TextReaderWire.Job, answer: TextReaderWire.Answer) -> Set<String> {
        var keys: Set<String> = []
        if let pack = job.pack { keys.insert("pack:\(pack)") }
        if let formula = job.formula {
            keys.insert("formula:\(formula)")
            if case .warmFormula = job.mode { keys.insert("layout:\(formula)") }
        }
        if let formulas = job.formulas {
            keys.insert("layout:\(formulas)")
            if let found = answer.formulas, !found.isEmpty { keys.insert("formula:\(formulas)") }
        }
        if let vlm = job.vlm {
            if job.formulas == nil, job.mode == .elements || job.mode == .text {
                keys.insert("layout:\(vlm)")
            }
            if answer.vlmLoaded == true || answer.vlmUsed == true {
                keys.insert("vlm:\(vlm)")
            }
        }
        if job.mode == .text { keys.insert("vision") }
        return keys
    }
}
