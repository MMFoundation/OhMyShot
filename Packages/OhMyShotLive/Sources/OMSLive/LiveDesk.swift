import Foundation

/// Only layouts and output profiles survive a relaunch. Neither source handles, file paths, window titles,
/// audio permissions, stream keys nor the on-air selection are part of this document.
public struct LiveLibrary: Codable, Equatable, Sendable {
    public var scenes: [LiveScene]
    public var profiles: [LiveProfile]
    public var previewID: UUID
    public var profileID: UUID

    public init(scene: LiveScene, profile: LiveProfile) {
        scenes = [scene]
        profiles = [profile]
        previewID = scene.id
        profileID = profile.id
    }

    public var isValid: Bool {
        let sceneIDs = Set(scenes.map(\.id))
        let profileIDs = Set(profiles.map(\.id))
        guard sceneIDs.count == scenes.count, profileIDs.count == profiles.count,
              sceneIDs.contains(previewID), profileIDs.contains(profileID),
              profiles.allSatisfy(\.isValid) else { return false }
        return scenes.allSatisfy { scene in
            !scene.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && scene.name.count <= 80
                && Set(scene.layers.map(\.id)).count == scene.layers.count
                && scene.layers.allSatisfy(Self.isValid)
        }
    }

    private static func isValid(_ layer: LiveLayer) -> Bool {
        func unitRect(_ rect: CGRect) -> Bool {
            rect.size.width > 0 && rect.size.height > 0 && rect.minX >= 0 && rect.minY >= 0 &&
                rect.maxX <= 1.000001 && rect.maxY <= 1.000001
        }
        return unitRect(layer.frame) && unitRect(layer.crop) && (0...1).contains(layer.opacity)
    }
}

/// The output owns an immutable snapshot of the last take. Even editing or deleting its original scene
/// cannot change what leaves the Mac. Source IDs are never reused for a different capture.
public struct LiveProgram: Sendable, Equatable {
    public private(set) var current: LiveScene?
    public private(set) var previous: LiveScene?
    public private(set) var started: Double = 0
    public private(set) var duration: Double = 0

    public init() {}

    public func visibleSources(preview: LiveScene) -> Set<UUID> {
        let scenes = [preview, current, previous].compactMap { $0 }
        return Set(scenes.flatMap { $0.layers.filter { $0.visible && $0.opacity > 0 }.map(\.sourceID) })
    }

    public func progress(at now: Double) -> Double {
        guard previous != nil, duration > 0, now.isFinite else { return 1 }
        return max(0, min(1, (now - started) / duration))
    }

    /// Cut is always available for an immediate change, even during a dissolve.
    @discardableResult
    public mutating func take(_ scene: LiveScene, duration seconds: Double, at now: Double) -> Bool {
        guard now.isFinite, seconds.isFinite, seconds >= 0 else { return false }
        guard seconds == 0 || progress(at: now) == 1 else { return false }
        previous = seconds > 0 && current != scene ? current : nil
        current = scene
        duration = previous == nil ? 0 : seconds
        started = now
        return true
    }

    public mutating func settle(at now: Double) {
        if previous != nil, progress(at: now) == 1 { previous = nil }
    }
}

public struct LiveDesk: Sendable {
    public private(set) var library: LiveLibrary
    public private(set) var program = LiveProgram()

    public init?(library: LiveLibrary) {
        guard library.isValid else { return nil }
        self.library = library
    }

    public var preview: LiveScene { library.scenes.first { $0.id == library.previewID }! }
    public var profile: LiveProfile { library.profiles.first { $0.id == library.profileID }! }

    public var referencedSources: Set<UUID> {
        let scenes = library.scenes + [program.current, program.previous].compactMap { $0 }
        return Set(scenes.flatMap { $0.layers.map(\.sourceID) })
    }

    public mutating func select(_ id: UUID) {
        if library.scenes.contains(where: { $0.id == id }) { library.previewID = id }
    }

    public mutating func saveScene(_ scene: LiveScene) {
        var updated = library
        if let index = updated.scenes.firstIndex(where: { $0.id == scene.id }) {
            updated.scenes[index] = scene
        } else {
            updated.scenes.append(scene)
        }
        updated.previewID = scene.id
        if updated.isValid { library = updated }
    }

    public mutating func duplicateScene(name: String) {
        var copy = LiveScene(name: name)
        copy.layers = preview.layers.map { old in
            var layer = old
            layer.id = UUID()
            return layer
        }
        saveScene(copy)
    }

    public mutating func removePreview() {
        guard library.scenes.count > 1 else { return }
        let target = library.previewID
        library.scenes.removeAll { $0.id == target }
        library.previewID = library.scenes[0].id
    }

    public mutating func selectProfile(_ id: UUID) {
        if library.profiles.contains(where: { $0.id == id }) { library.profileID = id }
    }

    public func accepts(_ profile: LiveProfile) -> Bool {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return profile.isValid && !library.profiles.contains {
            $0.id != profile.id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }
    }

    public func availableProfileName(_ base: String) -> String {
        let root = String(base.prefix(70))
        var name = root
        var suffix = 1
        while library.profiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            suffix += 1
            name = "\(root) \(suffix)"
        }
        return name
    }

    public mutating func saveProfile(_ profile: LiveProfile) {
        guard accepts(profile) else { return }
        if let index = library.profiles.firstIndex(where: { $0.id == profile.id }) {
            library.profiles[index] = profile
        } else {
            library.profiles.append(profile)
        }
        library.profileID = profile.id
    }

    public mutating func removeProfile(_ id: UUID? = nil) {
        guard library.profiles.count > 1 else { return }
        let target = id ?? library.profileID
        library.profiles.removeAll { $0.id == target }
        if target == library.profileID { library.profileID = library.profiles[0].id }
    }

    @discardableResult
    public mutating func take(duration: Double, at now: Double) -> Bool {
        let snapshot = preview
        return program.take(snapshot, duration: duration, at: now)
    }

    public mutating func settle(at now: Double) { program.settle(at: now) }
}
