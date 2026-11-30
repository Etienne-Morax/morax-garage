import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("HiggsfieldRenewal")
struct HiggsfieldRenewalTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.locale = Locale(identifier: "fr_FR")
        return calendar
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func renewal(_ storedDay: String, now: Date) -> HiggsfieldRenewal? {
        HiggsfieldRenewal(storedDay: storedDay, now: now, calendar: Self.calendar)
    }

    @Test func returnsNilWhenNoDayIsStored() {
        #expect(renewal("", now: Self.date(2030, 1, 1)) == nil)
        #expect(renewal("   ", now: Self.date(2030, 1, 1)) == nil)
    }

    @Test func returnsNilWhenStoredDayIsNotACalendarDay() {
        #expect(renewal("soon", now: Self.date(2030, 1, 1)) == nil)
        #expect(renewal("2030-13-40", now: Self.date(2030, 1, 1)) == nil)
        #expect(renewal("2030-02-30", now: Self.date(2030, 1, 1)) == nil)
    }

    @Test func countsWholeCalendarDaysWhateverTheHour() {
        let lateEvening = renewal("2030-03-15", now: Self.date(2030, 3, 5, hour: 23))
        let earlyMorning = renewal("2030-03-15", now: Self.date(2030, 3, 5, hour: 1))
        #expect(lateEvening?.daysRemaining == 10)
        #expect(earlyMorning?.daysRemaining == 10)
    }

    @Test func labelsADistantRenewalWithDateAndCountdown() {
        let value = renewal("2031-03-15", now: Self.date(2030, 3, 15))
        #expect(value?.daysRemaining == 365)
        #expect(value?.dateLabel == "15 mars 2031")
        #expect(value?.countdownLabel == "dans 365 j")
        #expect(value?.urgency == .distant)
    }

    @Test func flagsARenewalInsideTheWarningWindow() {
        let edge = renewal("2030-03-15", now: Self.date(2030, 3, 1))
        let outside = renewal("2030-03-16", now: Self.date(2030, 3, 1))
        #expect(edge?.daysRemaining == HiggsfieldRenewal.soonThresholdDays)
        #expect(edge?.urgency == .soon)
        #expect(outside?.urgency == .distant)
    }

    @Test func labelsTodayAndTomorrow() {
        let today = renewal("2030-03-15", now: Self.date(2030, 3, 15, hour: 22))
        let tomorrow = renewal("2030-03-15", now: Self.date(2030, 3, 14))
        #expect(today?.countdownLabel == "aujourd’hui")
        #expect(today?.urgency == .soon)
        #expect(tomorrow?.countdownLabel == "demain")
    }

    @Test func marksAPastDateAsNeedingAnUpdate() {
        let value = renewal("2030-03-15", now: Self.date(2030, 3, 20))
        #expect(value?.daysRemaining == -5)
        #expect(value?.urgency == .past)
        #expect(value?.countdownLabel == "date dépassée")
    }

    @Test func storedDayRoundTripsThroughADate() {
        let day = Self.date(2031, 7, 4, hour: 18)
        let stored = HiggsfieldRenewal.storedDay(from: day, calendar: Self.calendar)
        #expect(stored == "2031-07-04")
        let parsed = HiggsfieldRenewal.date(fromStoredDay: stored, calendar: Self.calendar)
        #expect(parsed == Self.calendar.startOfDay(for: day))
    }

    @Test func summaryJoinsDateAndCountdown() {
        let value = renewal("2030-04-01", now: Self.date(2030, 3, 15))
        #expect(value?.summaryLabel == "1 avr. 2030 · dans 17 j")
        #expect(value?.accessibilityLabel
            == "renouvellement le 1 avr. 2030, dans 17 j, prochaine recharge mensuelle le 1 avr., dans 17 j")
    }

    // MARK: - Monthly reset

    @Test func monthlyResetFallsLaterThisMonthOnTheRenewalDay() {
        let value = renewal("2031-03-20", now: Self.date(2030, 6, 5))
        #expect(value?.monthlyResetDate == Self.calendar.startOfDay(for: Self.date(2030, 6, 20)))
        #expect(value?.daysUntilMonthlyReset == 15)
        #expect(value?.monthlyResetDateLabel == "20 juin")
        #expect(value?.monthlyResetCountdownLabel == "dans 15 j")
    }

    @Test func monthlyResetIsTodayOnTheRenewalDayOfMonth() {
        let value = renewal("2031-03-20", now: Self.date(2030, 6, 20, hour: 23))
        #expect(value?.daysUntilMonthlyReset == 0)
        #expect(value?.monthlyResetCountdownLabel == "aujourd’hui")
    }

    @Test func monthlyResetMovesToNextMonthOnceTheDayHasPassed() {
        let value = renewal("2031-03-20", now: Self.date(2030, 12, 21))
        #expect(value?.monthlyResetDate == Self.calendar.startOfDay(for: Self.date(2031, 1, 20)))
        #expect(value?.daysUntilMonthlyReset == 30)
    }

    @Test func monthlyResetClampsToTheLastDayOfShortMonths() {
        let april = renewal("2031-03-31", now: Self.date(2030, 4, 2))
        let february = renewal("2031-03-31", now: Self.date(2030, 2, 1))
        #expect(april?.monthlyResetDate == Self.calendar.startOfDay(for: Self.date(2030, 4, 30)))
        #expect(february?.monthlyResetDate == Self.calendar.startOfDay(for: Self.date(2030, 2, 28)))
    }

    @MainActor @Test func appSettingsPersistsTheRenewalDay() throws {
        let suiteName = "HiggsfieldRenewalTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.higgsfieldRenewalDay.isEmpty)
        settings.higgsfieldRenewalDay = "2031-07-04"

        #expect(AppSettings(defaults: defaults).higgsfieldRenewalDay == "2031-07-04")
    }
}
