import AppKit

@MainActor
final class OverlayPanelLifecycle {
    typealias Sleep = @MainActor (Duration) async throws -> Void
    typealias Refresh = @MainActor (Set<CGDirectDisplayID>, UInt64) -> Void

    private let delay: Duration
    private let sleep: Sleep
    private var refreshTask: Task<Void, Never>?
    private var scheduledRefreshID: UUID?
    private(set) var invalidatedDisplayIDs: Set<CGDirectDisplayID> = []
    private(set) var revision: UInt64 = 0

    var hasScheduledRefresh: Bool { refreshTask != nil }

    init(delay: Duration, sleep: @escaping Sleep) {
        self.delay = delay
        self.sleep = sleep
    }

    isolated deinit {
        refreshTask?.cancel()
    }

    func invalidate(displays: [CGDirectDisplayID]) {
        revision &+= 1
        invalidatedDisplayIDs.formUnion(displays)
    }

    func didRefresh(revision refreshedRevision: UInt64) {
        guard revision == refreshedRevision else { return }
        invalidatedDisplayIDs.removeAll()
    }

    func cancelScheduledRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        scheduledRefreshID = nil
    }

    func scheduleRefresh(isActive: @escaping @MainActor () -> Bool, refresh: @escaping Refresh) {
        guard !isActive(), !invalidatedDisplayIDs.isEmpty else { return }
        cancelScheduledRefresh()
        let refreshID = UUID()
        scheduledRefreshID = refreshID
        let delay = delay
        let sleep = sleep
        refreshTask = Task { @MainActor [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.scheduledRefreshID == refreshID else { return }
            self.refreshTask = nil
            self.scheduledRefreshID = nil
            guard !isActive() else { return }
            refresh(self.invalidatedDisplayIDs, self.revision)
        }
    }
}
