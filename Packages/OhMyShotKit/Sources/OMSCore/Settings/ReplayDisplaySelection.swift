import CoreGraphics
import Foundation

/// A choice survives renumbering and disconnection. An unidentifiable display can only be chosen
/// explicitly for the current arrangement, never restored by its old number or its name.
public struct ReplayDisplaySelection: Equatable, Sendable {
    public private(set) var remembered: Set<DisplayIdentity> = []
    private var temporary: [CGDirectDisplayID: DisplayInfo] = [:]
    private var revision: UInt64?

    public init() {}

    init(stored: Data?) {
        if let stored, let saved = try? JSONDecoder().decode(Set<DisplayIdentity>.self, from: stored) {
            remembered = saved.filter(\.canRemember)
        }
    }

    var stored: Data? { try? JSONEncoder().encode(remembered) }
    public var count: Int { remembered.count + temporary.count }
    public var hasTemporaryChoice: Bool { !temporary.isEmpty }

    public func connected(in layout: DisplayLayout, revision: UInt64) -> [DisplayInfo] {
        layout.displays.filter { display in
            if self.revision == revision, temporary[display.id] == display { return true }
            guard let identity = display.identity, remembered.contains(identity) else { return false }
            return !identity.isAmbiguous(in: layout)
        }
    }

    /// Once two screens claim the same identity, even unplugging one cannot tell us which one remains.
    /// Forget the ambiguous choice so that a later single match cannot silently arm the wrong screen.
    public mutating func validate(in layout: DisplayLayout, revision: UInt64) {
        if self.revision != revision { clearTemporaryChoices() }
        remembered = remembered.filter { !$0.isAmbiguous(in: layout) }
    }

    public mutating func clearTemporaryChoices() {
        temporary.removeAll()
        revision = nil
    }

    public mutating func toggle(_ display: DisplayInfo, in layout: DisplayLayout, revision: UInt64) {
        guard layout.display(id: display.id) == display else { return }
        validate(in: layout, revision: revision)
        if let identity = display.identity, identity.canRemember, !identity.isAmbiguous(in: layout) {
            if !remembered.insert(identity).inserted { remembered.remove(identity) }
        } else {
            self.revision = revision
            if temporary.removeValue(forKey: display.id) == nil { temporary[display.id] = display }
        }
    }

    public mutating func forgetDisconnected(in layout: DisplayLayout, revision: UInt64) {
        validate(in: layout, revision: revision)
        remembered.formIntersection(layout.displays.compactMap(\.identity))
    }
}

private extension DisplayIdentity {
    // The UUID of two identical external displays without serials can be the same.
    var canRemember: Bool { isBuiltIn || (serial != 0 && serial != .max) }

    func isAmbiguous(in layout: DisplayLayout) -> Bool {
        let matching = layout.displays.compactMap(\.identity).filter {
            $0.uuid == uuid || (!isBuiltIn && !$0.isBuiltIn && $0.vendor == vendor && $0.model == model && $0.serial == serial)
        }
        return matching.count > 1
    }
}

/// The same eligibility rules apply at launch, on each configuration change and after asynchronous preparation.
public struct ReplayCapturePlan: Equatable, Sendable {
    public enum Pause: Equatable, Sendable { case lowPower, chooseDisplay, disconnected, permission }

    public let displays: [DisplayInfo]
    public let pause: Pause?

    public init(
        layout: DisplayLayout, revision: UInt64, mode: ReplayTargetMode, selection: ReplayDisplaySelection,
        focused: CGDirectDisplayID?, armed: Bool, sleeping: Bool, pausedForPower: Bool, hasPermission: Bool
    ) {
        if !armed || sleeping { displays = []; pause = nil; return }
        if !hasPermission { displays = []; pause = .permission; return }
        if pausedForPower { displays = []; pause = .lowPower; return }
        switch mode {
        case .activeDisplay:
            displays = (focused.flatMap { layout.display(id: $0) } ?? layout.primary).map { [$0] } ?? []
        case .primaryDisplay:
            displays = layout.primary.map { [$0] } ?? []
        case .selectedDisplays:
            displays = selection.connected(in: layout, revision: revision)
        }
        pause = displays.isEmpty ? (mode == .selectedDisplays && selection.count == 0 ? .chooseDisplay : .disconnected) : nil
    }

    public func stillWants(_ display: DisplayInfo) -> Bool {
        displays.contains { $0.id == display.id && $0.identity == display.identity }
    }
}
