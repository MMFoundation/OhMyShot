import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

struct ReplayDisplaySelectionTests {
    private let original = DisplayIdentity(uuid: UUID(), vendor: 11, model: 22, serial: 101, isBuiltIn: false)
    private let replacement = DisplayIdentity(uuid: UUID(), vendor: 11, model: 22, serial: 102, isBuiltIn: false)

    private func display(_ id: CGDirectDisplayID, _ identity: DisplayIdentity?) -> DisplayInfo {
        DisplayInfo(id: id, name: "Monitor", frame: CGRect(x: 0, y: 0, width: 100, height: 80),
                    pixelSize: CGSize(width: 200, height: 160), backingScale: 2, maximumPotentialEDR: 1, identity: identity)
    }

    private func plan(
        _ selection: ReplayDisplaySelection, _ connected: [DisplayInfo], revision: UInt64 = 0,
        armed: Bool = true, sleeping: Bool = false, lowPower: Bool = false, allowed: Bool = true
    ) -> ReplayCapturePlan {
        ReplayCapturePlan(layout: .init(displays: connected), revision: revision, mode: .selectedDisplays, selection: selection,
                          focused: connected.first?.id, armed: armed, sleeping: sleeping, pausedForPower: lowPower, hasPermission: allowed)
    }

    @MainActor @Test func relaunchKeepsTheDeviceAndSoundButNeverFollowsAReusedNumber() throws {
        let suite = "ReplayDisplaySelectionTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let first = display(1, original)
        settings.replayTargetMode = .selectedDisplays
        settings.replayEnabled = true
        settings.replaySound = .microphone
        settings.replayMicrophoneMuted = true
        settings.recordingMicrophoneID = "test-device"
        settings.replayDisplays.toggle(first, in: .init(displays: [first]), revision: 5)
        let relaunched = SettingsStore(defaults: defaults)
        let wrong = display(1, replacement)
        let right = display(27, original)
        #expect(relaunched.replayEnabled && relaunched.replayTargetMode == .selectedDisplays)
        #expect(plan(relaunched.replayDisplays, [wrong]).pause == .disconnected)
        #expect(plan(relaunched.replayDisplays, [wrong]).displays.isEmpty)
        #expect(plan(relaunched.replayDisplays, [wrong, right]).displays == [right])
        #expect(relaunched.replaySound == .microphone && relaunched.replayMicrophoneMuted)
        #expect(relaunched.recordingMicrophoneID == "test-device")
    }

    @MainActor @Test func legacyNumbersAndUnreadableIdentitiesRequireAnExplicitChoice() throws {
        let suite = "ReplayDisplaySelectionTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "replayEnabled")
        defaults.set([1], forKey: "replayDisplayIDs")
        let first = display(1, original)
        for target in [nil, "selectedDisplays", "unknown"] as [String?] {
            defaults.set(target, forKey: "replayTargetMode")
            let settings = SettingsStore(defaults: defaults)
            #expect(settings.replayTargetMode == .selectedDisplays)
            #expect(plan(settings.replayDisplays, [first]).pause == .chooseDisplay)
        }
        defaults.set(Data([255]), forKey: "replayDisplays")
        let reopened = SettingsStore(defaults: defaults)
        #expect(plan(reopened.replayDisplays, [first]).displays.isEmpty)
        reopened.replayDisplays.toggle(first, in: .init(displays: [first]), revision: 0)
        #expect(defaults.object(forKey: "replayDisplayIDs") == nil)
        #expect(plan(reopened.replayDisplays, [first]).displays == [first])
    }

    @Test func partialDisconnectAndSelectionChangesDoNotForgetDisconnectedDevices() {
        let first = display(1, original), second = display(2, replacement)
        let third = display(3, DisplayIdentity(uuid: UUID(), vendor: 1, model: 1, serial: 0, isBuiltIn: true))
        var selected = ReplayDisplaySelection()
        for screen in [first, second] { selected.toggle(screen, in: .init(displays: [first, second]), revision: 0) }
        #expect(plan(selected, [third, second]).displays == [second])
        selected.toggle(third, in: .init(displays: [third, second]), revision: 1)
        #expect(plan(selected, [first, second, third]).displays == [first, second, third])
        selected.forgetDisconnected(in: .init(displays: [third, second]), revision: 1)
        #expect(plan(selected, [first, second, third]).displays == [second, third])
    }

    @Test func ambiguousIdentitiesCannotBecomeSafeByUnpluggingOneOfTheTwo() {
        let first = display(1, original), duplicate = display(2, original)
        let both = DisplayLayout(displays: [first, duplicate])
        var selected = ReplayDisplaySelection()
        selected.toggle(first, in: .init(displays: [first]), revision: 0)
        #expect(plan(selected, [first, duplicate]).displays.isEmpty)
        selected.validate(in: both, revision: 1)
        #expect(plan(selected, [duplicate]).pause == .chooseDisplay)
        selected.toggle(duplicate, in: both, revision: 1)
        #expect(plan(selected, [first, duplicate], revision: 1).displays == [duplicate])
        #expect(plan(selected, [first, duplicate], revision: 2).displays.isEmpty)
        #expect(ReplayDisplaySelection(stored: selected.stored).count == 0)
    }

    @Test func missingIdentityOrSerialAllowsOnlyTheCurrentExplicitSelection() {
        let noSerial = DisplayIdentity(uuid: UUID(), vendor: 11, model: 22, serial: 0, isBuiltIn: false)
        for first in [display(1, nil), display(1, noSerial)] {
            var selected = ReplayDisplaySelection()
            selected.toggle(first, in: .init(displays: [first]), revision: 0)
            #expect(plan(selected, [first]).displays == [first])
            #expect(plan(selected, [first], revision: 1).displays.isEmpty)
            #expect(ReplayDisplaySelection(stored: selected.stored).count == 0)
            selected.clearTemporaryChoices()
            #expect(plan(selected, [first]).pause == .chooseDisplay)
        }
    }

    @Test func lowPowerWakePermissionAndOffAllReevaluateTheSameChoice() {
        let first = display(1, original), other = display(1, replacement)
        var selected = ReplayDisplaySelection()
        selected.toggle(first, in: .init(displays: [first]), revision: 0)
        #expect(plan(selected, [first], lowPower: true).pause == .lowPower)
        #expect(plan(selected, [first], sleeping: true).displays.isEmpty)
        #expect(plan(selected, [first], allowed: false).pause == .permission)
        #expect(plan(selected, [first], armed: false).displays.isEmpty)
        #expect(!plan(selected, [other]).stillWants(first))
        #expect(plan(selected, [first]).stillWants(first))
        #expect(!plan(selected, [first]).stillWants(other))
    }
}
