import AppKit
import OMSCore
import Testing
@testable import OMSUI

struct ReplayPresentationTests {
    @Test func statusDescribesTheVisibleReplayAndMicrophoneState() {
        var state = ReplayStatusHUD.State(isActive: true, durationLabel: "45s")
        let active = String(localized: "Instant Replay active, keeping last \(state.durationLabel)", bundle: .module)
        let paused = String(localized: "Replay paused", bundle: .module)
        let saving = String(localized: "Saving replay…", bundle: .module)
        let microphone = String(localized: "Microphone", bundle: .module)
        #expect(state.accessibilityLabel == active)
        state.isSaving = true
        state.microphoneState = .active
        #expect(state.accessibilityLabel.contains(active))
        #expect(state.accessibilityLabel.contains(saving))
        #expect(state.accessibilityLabel.contains(microphone))
        #expect(state.accessibilityLabel.contains(String(localized: "On", bundle: .module)))
        state.isPaused = true
        state.microphoneState = .muted
        #expect(!state.accessibilityLabel.contains(active))
        #expect(state.accessibilityLabel.contains(paused))
        #expect(state.accessibilityLabel.contains(saving))
        #expect(state.accessibilityLabel.contains(String(localized: "Muted", bundle: .module)))
        state.microphoneState = .hidden
        state.isSaving = false
        #expect(state.accessibilityLabel == paused)
        state.position = .off
        #expect(state.accessibilityLabel.isEmpty)
        state.position = .topLeft
        state.isActive = false
        #expect(state.accessibilityLabel.isEmpty)
    }

    @Test(arguments: ReplayHUDPosition.allCases)
    func toastPlacementRespectsCustomInsetAndClearsTheHUD(_ position: ReplayHUDPosition) {
        let visible = CGRect(x: -1900, y: 42, width: 1440, height: 900)
        let size = CGSize(width: 392, height: 68)
        let base = ReplayStatusHUD.origin(for: size, in: visible, position: position, inset: 27)
        let plain = ReplaySaveToast.origin(for: size, in: visible, position: position, hudVisibleInSameCorner: false, inset: 27)
        let offset = ReplaySaveToast.origin(for: size, in: visible, position: position, hudVisibleInSameCorner: true, inset: 27)
        #expect(plain == base)
        #expect(offset.x == base.x)
        let bottom = position == .bottomLeft || position == .bottomRight
        #expect(offset.y - base.y == (bottom ? ReplayStatusHUD.toastClearance : -ReplayStatusHUD.toastClearance))
    }

    @Test func replacingAHoveredToastLeavesDismissalPausedUntilThePointerLeaves() {
        let model = ReplaySaveToastModel()
        var delays: [Duration?] = []
        model.onDismissDelayChanged = { delays.append($0) }
        model.present(.init(title: "First", subtitle: ""), hold: .seconds(3))
        model.setHovering(true)
        model.present(.init(title: "Next", subtitle: ""), hold: .seconds(4))
        #expect(delays == [.seconds(3), nil, nil])
        model.setHovering(false)
        #expect(delays == [.seconds(3), nil, nil, .milliseconds(1600)])
        model.setHovering(true)
        model.endPresentation()
        let beforeFade = delays
        model.setHovering(true)
        model.setHovering(false)
        #expect(delays == beforeFade)
        model.present(.init(title: "After hiding", subtitle: ""), hold: .seconds(5))
        #expect(delays == beforeFade + [.seconds(5)])
    }

    @Test func failedCopyReplacesAnEarlierSuccessAndNewClipsStartClean() {
        let model = ReplaySaveToastModel()
        let first = ReplaySaveToast.Content(title: "First", subtitle: "")
        let next = ReplaySaveToast.Content(title: "Next", subtitle: "")
        var attempts: [UUID] = []
        model.onCopy = { id in
            attempts.append(id)
            return attempts.count == 1
        }
        model.present(first, hold: .seconds(3))
        model.setHovering(true)
        model.copy(first.id)
        #expect(model.copyState == .copied)
        model.copy(first.id)
        #expect(model.copyState == .failed)
        model.present(next, hold: .seconds(3))
        model.copy(first.id)
        #expect(model.copyState == .ready)
        model.copy(next.id)
        #expect(model.copyState == .failed)
        #expect(attempts == [first.id, first.id, next.id])
    }
}
