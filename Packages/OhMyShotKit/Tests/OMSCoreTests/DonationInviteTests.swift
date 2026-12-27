import Foundation
import Testing
@testable import OMSCore

@MainActor
struct DonationInviteTests {
    private func keep(_ count: Int, onEachOf days: Int, startingAt startDay: Int = 0, in invite: DonationInvite) {
        for offset in 0..<days {
            for minute in 0..<count {
                invite.captureKept(at: InviteFixture.day(startDay + offset).addingTimeInterval(TimeInterval(minute * 60)), calendar: InviteFixture.calendar)
            }
        }
    }

    private func eligibleInvite(defaults: UserDefaults) -> DonationInvite {
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(4, onEachOf: 5, in: invite)
        return invite
    }

    @Test func openCollectiveURLMatchesMMFoundation() {
        #expect(DonationInvite.openCollective.absoluteString == "https://opencollective.com/mmfoundation")
    }

    @Test func aNewInstallIsNotPrompted() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(0)))
    }

    @Test func manyCapturesOnTooFewDaysAreNotEnough() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(10, onEachOf: 4, in: invite)
        #expect(invite.captures == 40 && invite.days == 4)
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(4)))
    }

    @Test func enoughDaysWithTooFewCapturesAreNotEnough() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(3, onEachOf: 5, in: invite)
        #expect(invite.captures == 15 && invite.days == 5)
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(5)))
        for minute in 0..<5 {
            invite.captureKept(at: InviteFixture.day(4, hour: 18).addingTimeInterval(TimeInterval(minute * 60)), calendar: InviteFixture.calendar)
        }
        #expect(invite.captures == 20)
        #expect(invite.mayAppear(busy: false, now: InviteFixture.day(5)))
    }

    @Test func waitsForSecondLaunchOrContinuousWeekOfActiveDays() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        keep(4, onEachOf: 5, in: invite)
        #expect(invite.launches == 1 && invite.captures == 20 && invite.days == 5)
        // Only 1 launch and 5 days: wait for a relaunch or 2 more active days.
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(5)))
        // Menu-bar app left running continuously across 7 active days becomes eligible even on launch 1.
        keep(1, onEachOf: 2, startingAt: 5, in: invite)
        #expect(invite.days == 7)
        #expect(invite.mayAppear(busy: false, now: InviteFixture.day(7)))
    }

    @Test func nothingInProgressIsInterrupted() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = eligibleInvite(defaults: defaults)
        #expect(!invite.mayAppear(busy: true, now: InviteFixture.day(5)))
        #expect(invite.mayAppear(busy: false, now: InviteFixture.day(5)))
    }

    @Test func snoozeWaitsForCooldownAndRenewedUsageAcrossLaunches() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = eligibleInvite(defaults: defaults)
        #expect(invite.mayAppear(busy: false, now: InviteFixture.day(5)))

        invite.snooze(from: InviteFixture.day(5), calendar: InviteFixture.calendar)
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(5)))
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(34)))

        // Past 30 days without additional captures: still should not ambush on return.
        let reloaded = DonationInvite(defaults: defaults)
        reloaded.launched()
        #expect(!reloaded.mayAppear(busy: false, now: InviteFixture.day(40)))

        // Nine additional captures aren't enough; the tenth makes it eligible again.
        keep(9, onEachOf: 1, startingAt: 40, in: reloaded)
        #expect(!reloaded.mayAppear(busy: false, now: InviteFixture.day(41)))
        reloaded.captureKept(at: InviteFixture.day(41), calendar: InviteFixture.calendar)
        #expect(reloaded.mayAppear(busy: false, now: InviteFixture.day(41)))
    }

    @Test func dismissedNeverAppearsAgainAndStopsCounting() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = eligibleInvite(defaults: defaults)
        #expect(invite.mayAppear(busy: false, now: InviteFixture.day(5)))

        invite.dismiss()
        #expect(invite.isDismissed)
        #expect(!invite.mayAppear(busy: false, now: InviteFixture.day(100)))

        let next = DonationInvite(defaults: defaults)
        next.launched()
        keep(10, onEachOf: 5, startingAt: 10, in: next)
        #expect(next.isDismissed)
        #expect(!next.mayAppear(busy: false, now: InviteFixture.day(100)))
        #expect(next.launches == 2 && next.captures == 20)
    }

    /// Shown, it is snoozed at once: a launch that ends with it open, or as it opens, doesn't bring it back at the
    /// next. Not Now snoozes it again from then, and Don't Ask Again still dismisses it for good.
    @Test func shownItIsSnoozedUntilItIsAnswered() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = eligibleInvite(defaults: defaults)
        invite.shown(at: InviteFixture.day(5), calendar: InviteFixture.calendar)

        // The app was gone before it was answered: the next launch waits as after Not Now.
        let next = DonationInvite(defaults: defaults)
        next.launched()
        #expect(!next.mayAppear(busy: false, now: InviteFixture.day(5)))
        keep(10, onEachOf: 1, startingAt: 6, in: next)
        #expect(!next.mayAppear(busy: false, now: InviteFixture.day(34)))
        #expect(next.mayAppear(busy: false, now: InviteFixture.day(35)))

        next.shown(at: InviteFixture.day(35), calendar: InviteFixture.calendar)
        next.snooze(from: InviteFixture.day(36), calendar: InviteFixture.calendar)
        #expect(next.snoozedUntil == InviteFixture.calendar.date(byAdding: .day, value: DonationInvite.snoozeDays, to: InviteFixture.day(36)))
        next.dismiss()
        let dismissed = DonationInvite(defaults: defaults)
        #expect(dismissed.isDismissed)
        #expect(dismissed.snoozedUntil == nil)
        keep(10, onEachOf: 1, startingAt: 90, in: dismissed)
        #expect(!dismissed.mayAppear(busy: false, now: InviteFixture.day(100)))
    }
}
