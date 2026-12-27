import Testing

func requireEventually(
    timeout: Duration = .seconds(5), _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation,
    isolation: isolated (any Actor)? = #isolation
) async throws {
    // Count polling opportunities. Another suite can occupy the calling actor for
    // seconds while both the test and the work it observes are suspended.
    let interval = Duration.milliseconds(5)
    var remaining = timeout
    while !condition() && remaining > .zero {
        try await Task.sleep(for: interval)
        remaining -= interval
    }
    try #require(condition(), "Timed out waiting for test state", sourceLocation: sourceLocation)
}

/// Simulates work that completes only when released, even after cancellation.
@MainActor
final class TestGate {
    private(set) var arrivals = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        arrivals += 1
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        for waiter in waiting { waiter.resume() }
        waiting.removeAll()
    }
}
