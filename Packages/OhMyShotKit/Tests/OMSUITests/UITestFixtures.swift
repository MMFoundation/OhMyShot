import Foundation
import Testing
@testable import OMSUI

/// Owned by one Swift Testing suite instance, which is fresh for each test case.
@MainActor
final class UITestPreferences {
    private var domains: [String: UserDefaults] = [:]

    func make() throws -> UserDefaults {
        let name = "OMSUITests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        domains[name] = defaults
        return defaults
    }

    isolated deinit {
        for (name, defaults) in domains { defaults.removePersistentDomain(forName: name) }
    }
}

@MainActor
func requireEventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    // Count chances to observe the result. Another suite can occupy the main actor for seconds.
    for _ in 0..<600 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition(), sourceLocation: sourceLocation)
}

extension HistoryActions {
    static var inert: Self {
        Self(
            restore: { _ in }, copy: { _ in }, save: { _ in }, open: { _ in }, annotate: { _ in }, reveal: { _ in },
            recognizeText: { _ in }, pin: { _ in }, moveToTrash: { _ in }
        )
    }
}
