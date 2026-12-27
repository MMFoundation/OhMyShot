/// Restarts one temporary indicator without changing the other indicators in the same window.
@MainActor
package func resetFeedback(
    replacing previous: Task<Void, Never>?, _ reset: @escaping @MainActor () -> Void
) -> Task<Void, Never> {
    previous?.cancel()
    return Task {
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled else { return }
        reset()
    }
}
