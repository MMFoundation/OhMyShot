import Foundation

enum InviteFixture {
    @MainActor
    static func makeDefaults() throws -> (UserDefaults, () -> Void) {
        let (defaults, suite) = try makeIsolatedDefaults()
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    /// A calendar of its own, so the days don't move with the Mac's time zone.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// Noon on 2 November 2026 and the days after it, in the test's calendar.
    static func day(_ offset: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 2 + offset, hour: hour))!
    }
}
