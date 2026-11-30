import Foundation

/// When the Higgsfield plan renews, relative to today.
///
/// The CLI (`higgsfield account status`) reports credits and plan but no renewal
/// date, so the day comes from the user's settings, stored as `yyyy-MM-dd`: a
/// calendar day, not an instant, so it never shifts with the time zone.
public struct HiggsfieldRenewal: Sendable, Equatable {
    public enum Urgency: Sendable, Equatable {
        case distant
        case soon
        /// The stored day is behind us: the plan renewed (or ended) and the setting is out of date.
        case past
    }

    /// A renewal this many days away or closer is highlighted.
    public static let soonThresholdDays = 14

    /// Midnight, in the calendar used to build the value, of the renewal day.
    public let date: Date
    /// Whole calendar days from today to the renewal day; negative once it has passed.
    public let daysRemaining: Int
    public let dateLabel: String
    /// Next day the monthly credit grant lands. Annual plans grant credits every month on
    /// the renewal day of the month (clamped to the month's last day), so it is derived
    /// from the stored renewal day; today counts when it is the reset day.
    public let monthlyResetDate: Date
    /// Whole calendar days from today to `monthlyResetDate`; never negative.
    public let daysUntilMonthlyReset: Int
    public let monthlyResetDateLabel: String

    public init?(storedDay: String, now: Date = Date(), calendar: Calendar = .current) {
        guard let date = Self.date(fromStoredDay: storedDay, calendar: calendar),
              let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: date).day else {
            return nil
        }
        self.date = date
        self.daysRemaining = days
        self.dateLabel = Self.displayFormatter(calendar: calendar, template: "dMMMyyyy").string(from: date)

        let today = calendar.startOfDay(for: now)
        let anchorDay = calendar.component(.day, from: date)
        let reset = Self.nextMonthlyReset(anchorDay: anchorDay, onOrAfter: today, calendar: calendar)
        self.monthlyResetDate = reset
        self.daysUntilMonthlyReset = calendar.dateComponents([.day], from: today, to: reset).day ?? 0
        self.monthlyResetDateLabel = Self.displayFormatter(calendar: calendar, template: "dMMM").string(from: reset)
    }

    public var urgency: Urgency {
        if daysRemaining < 0 { return .past }
        return daysRemaining <= Self.soonThresholdDays ? .soon : .distant
    }

    public var countdownLabel: String {
        daysRemaining < 0 ? String(localized: "date dépassée") : Self.countdown(days: daysRemaining)
    }

    public var monthlyResetCountdownLabel: String {
        Self.countdown(days: daysUntilMonthlyReset)
    }

    public var summaryLabel: String {
        "\(dateLabel) · \(countdownLabel)"
    }

    public var accessibilityLabel: String {
        String(localized: "renouvellement le \(dateLabel), \(countdownLabel), prochaine recharge mensuelle le \(monthlyResetDateLabel), \(monthlyResetCountdownLabel)")
    }

    private static func countdown(days: Int) -> String {
        switch days {
        case 0: return String(localized: "aujourd’hui")
        case 1: return String(localized: "demain")
        default: return String(localized: "dans \(days) j")
        }
    }

    // MARK: - Monthly reset

    /// First day on or after `today` whose day of month is `anchorDay`, or the month's
    /// last day when the month is shorter (a 31st anchor resets on 30 April).
    public static func nextMonthlyReset(anchorDay: Int, onOrAfter today: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: today)
        for monthOffset in 0...1 {
            guard let month = calendar.date(byAdding: .month, value: monthOffset, to: start),
                  let candidate = resetDay(anchorDay: anchorDay, inMonthOf: month, calendar: calendar) else { continue }
            if candidate >= start { return candidate }
        }
        return start
    }

    private static func resetDay(anchorDay: Int, inMonthOf month: Date, calendar: Calendar) -> Date? {
        guard let range = calendar.range(of: .day, in: .month, for: month) else { return nil }
        var components = calendar.dateComponents([.year, .month], from: month)
        components.day = min(max(anchorDay, 1), range.count)
        return calendar.date(from: components).map { calendar.startOfDay(for: $0) }
    }

    // MARK: - Stored day

    /// Parses a `yyyy-MM-dd` day; nil when empty or not a real calendar day.
    public static func date(fromStoredDay storedDay: String, calendar: Calendar = .current) -> Date? {
        let trimmed = storedDay.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else { return nil }

        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
        return calendar.startOfDay(for: date)
    }

    public static func storedDay(from date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    private static func displayFormatter(calendar: Calendar, template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        // The calendar carries the locale, so tests can pin one; the app uses the Mac's.
        formatter.locale = calendar.locale ?? .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
