import Foundation
import Observation

/// Persists user-created custom capture shortcuts in `UserDefaults`, in display order.
@MainActor
@Observable
public final class CustomCaptureShortcutStore {
    public private(set) var shortcuts: [CustomCaptureShortcut]

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let shortcuts = "customCaptureShortcuts"
    }

    public enum MoveDirection: Sendable {
        case up
        case down
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcuts = defaults.data(forKey: Key.shortcuts)
            .flatMap { try? JSONDecoder().decode([CustomCaptureShortcut].self, from: $0) } ?? []
    }

    public func shortcut(id: UUID) -> CustomCaptureShortcut? {
        shortcuts.first { $0.id == id }
    }

    /// Adds a new custom shortcut or replaces an existing one with the same `id`.
    /// Returns the stored version, or nil if encoding failed and the list stayed unchanged.
    @discardableResult
    public func save(_ shortcut: CustomCaptureShortcut) -> CustomCaptureShortcut? {
        var cleaned = shortcut
        cleaned.pruneInapplicableOverrides()
        var updated = shortcuts
        if let index = updated.firstIndex(where: { $0.id == cleaned.id }) {
            updated[index] = cleaned
        } else {
            updated.append(cleaned)
        }
        return persist(updated) ? cleaned : nil
    }

    /// Creates a copy of the shortcut with a new identifier right after the original.
    @discardableResult
    public func duplicate(id: UUID) -> CustomCaptureShortcut? {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return nil }
        let source = shortcuts[index]
        var copy = source
        copy.id = UUID()
        let baseName = source.displayTitle
        copy.name = String(localized: "\(baseName) Copy", bundle: .module)
        var updated = shortcuts
        updated.insert(copy, at: index + 1)
        return persist(updated) ? copy : nil
    }

    public func remove(id: UUID) {
        guard shortcuts.contains(where: { $0.id == id }) else { return }
        persist(shortcuts.filter { $0.id != id })
    }

    @discardableResult
    public func move(id: UUID, direction: MoveDirection) -> Bool {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return false }
        let target: Int = switch direction {
        case .up: index - 1
        case .down: index + 1
        }
        guard shortcuts.indices.contains(target) else { return false }
        var updated = shortcuts
        updated.swapAt(index, target)
        return persist(updated)
    }

    @discardableResult
    private func persist(_ updated: [CustomCaptureShortcut]) -> Bool {
        guard let data = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(data, forKey: Key.shortcuts)
        shortcuts = updated
        return true
    }
}
