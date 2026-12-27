import Foundation
import Testing
@testable import OMSCore

@MainActor
struct CommunityInviteTests {
    /// Keeps `count` captures on each of `days` days, from the first.
    private func keep(_ count: Int, onEachOf days: Int, in invite: CommunityInvite) {
        for offset in 0..<days {
            for minute in 0..<count {
                invite.captureKept(at: InviteFixture.day(offset).addingTimeInterval(TimeInterval(minute * 60)), calendar: InviteFixture.calendar)
            }
        }
    }

    private func twiceLaunchedInvite(defaults: UserDefaults) -> CommunityInvite {
        let invite = CommunityInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        return invite
    }

    /// The Discord-only invitation of earlier versions never asked for a star, so having seen it doesn't spend this one.
    @Test func whoeverSawTheDiscordOnlyInvitationIsAskedOnceMore() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let before = twiceLaunchedInvite(defaults: defaults)
        keep(10, onEachOf: 3, in: before)
        defaults.set(true, forKey: "communityInviteShown")

        let invite = CommunityInvite(defaults: defaults)
        invite.launched()
        #expect(invite.mayAppear(busy: false))
        invite.shown()
        let next = CommunityInvite(defaults: defaults)
        next.launched()
        #expect(!next.mayAppear(busy: false))
    }

    @Test func aNewInstallIsNotInvited() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = CommunityInvite(defaults: defaults)
        invite.launched()
        #expect(!invite.mayAppear(busy: false))
    }

    /// Captures enough over enough days, all in the first launch, still wait for a later one.
    @Test func neverAtTheFirstLaunch() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = CommunityInvite(defaults: defaults)
        invite.launched()
        keep(10, onEachOf: 3, in: invite)
        #expect(!invite.mayAppear(busy: false))
        let next = CommunityInvite(defaults: defaults)
        next.launched()
        #expect(next.mayAppear(busy: false))
    }

    @Test func manyCapturesOnOneDayAreNotEnough() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = twiceLaunchedInvite(defaults: defaults)
        keep(50, onEachOf: 1, in: invite)
        #expect(invite.captures == 50 && invite.days == 1)
        #expect(!invite.mayAppear(busy: false))
    }

    @Test func enoughDaysWithTooFewCapturesAreNotEnough() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = twiceLaunchedInvite(defaults: defaults)
        keep(3, onEachOf: 3, in: invite)
        #expect(invite.captures == 9 && invite.days == 3)
        #expect(!invite.mayAppear(busy: false))
        invite.captureKept(at: InviteFixture.day(2, hour: 18), calendar: InviteFixture.calendar)
        #expect(invite.mayAppear(busy: false))
    }

    /// Days are calendar days: just before and just after midnight are two, a morning and an evening one.
    @Test func daysAreCalendarDays() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = CommunityInvite(defaults: defaults)
        invite.captureKept(at: InviteFixture.day(0, hour: 8), calendar: InviteFixture.calendar)
        invite.captureKept(at: InviteFixture.day(0, hour: 22), calendar: InviteFixture.calendar)
        #expect(invite.days == 1)
        invite.captureKept(at: InviteFixture.day(0, hour: 23).addingTimeInterval(59 * 60), calendar: InviteFixture.calendar)
        invite.captureKept(at: InviteFixture.day(1, hour: 0).addingTimeInterval(60), calendar: InviteFixture.calendar)
        #expect(invite.days == 2)
        // A day back, as after the clock was set back, is a day of its own too.
        invite.captureKept(at: InviteFixture.day(0, hour: 12), calendar: InviteFixture.calendar)
        #expect(invite.days == 3)
    }

    @Test func nothingInProgressIsInterrupted() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = twiceLaunchedInvite(defaults: defaults)
        keep(4, onEachOf: 3, in: invite)
        #expect(!invite.mayAppear(busy: true))
        #expect(invite.mayAppear(busy: false))
    }

    /// Shown once, closed any way, it never appears again, across launches too, and stops counting.
    @Test func onceShownNeverAgain() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = twiceLaunchedInvite(defaults: defaults)
        keep(4, onEachOf: 3, in: invite)
        #expect(invite.mayAppear(busy: false))
        invite.shown()
        #expect(!invite.mayAppear(busy: false))
        let next = CommunityInvite(defaults: defaults)
        next.launched()
        keep(10, onEachOf: 5, in: next)
        #expect(next.wasShown && !next.mayAppear(busy: false))
        #expect(next.launches == 2 && next.captures == 12)
    }

    @Test func theCountsAreKeptAcrossLaunches() throws {
        let (defaults, cleanUp) = try InviteFixture.makeDefaults()
        defer { cleanUp() }
        let invite = CommunityInvite(defaults: defaults)
        invite.launched()
        keep(2, onEachOf: 2, in: invite)
        let next = CommunityInvite(defaults: defaults)
        #expect(next.launches == 1 && next.captures == 4 && next.days == 2 && !next.wasShown)
        // The last capture's day is kept as well: another on it is not a new day.
        next.captureKept(at: InviteFixture.day(1, hour: 20), calendar: InviteFixture.calendar)
        #expect(next.days == 2)
    }
}
