// Timestamps and human date ranges, on Foundation's ISO 8601 format style.
//
// Days are UTC days: "today", "--date 2026-02-20" and "3 days ago" all start
// at 00:00 UTC, whatever the machine's time zone.

import Foundation

private let utc = TimeZone.gmt

private let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar
}()

private let timestampStyles = [
    Date.ISO8601FormatStyle(includingFractionalSeconds: true),
    Date.ISO8601FormatStyle(),
]

private let dayStyle = Date.ISO8601FormatStyle().year().month().day()

/// A parsed timestamp and the offset it was written in, so it can be shown
/// in that offset rather than in UTC
struct Timestamp {
    var date: Date
    var timeZone: TimeZone
}

/// An RFC 3339 / ISO 8601 timestamp such as `2026-02-01T10:00:00.123Z` or
/// `2026-02-01T23:30:00+05:30`
func parseTimestamp(_ s: String) -> Timestamp? {
    for style in timestampStyles {
        if let date = try? style.parse(s) {
            return Timestamp(date: date, timeZone: writtenOffset(s) ?? utc)
        }
    }
    return nil
}

/// The offset a timestamp ends with: `Z`, `±HH:MM` or `±HHMM`
private func writtenOffset(_ s: String) -> TimeZone? {
    if s.hasSuffix("Z") || s.hasSuffix("z") { return utc }
    let tail = Array(s.utf8.suffix(6))
    let digits: [UInt8]
    let sign: UInt8
    if tail.count == 6, tail[3] == UInt8(ascii: ":") {
        sign = tail[0]
        digits = [tail[1], tail[2], tail[4], tail[5]]
    } else if tail.count >= 5 {
        sign = tail[tail.count - 5]
        digits = Array(tail.suffix(4))
    } else {
        return nil
    }
    guard sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-"),
          digits.allSatisfy({ $0 >= 48 && $0 <= 57 })
    else { return nil }
    let value = digits.map { Int($0 - 48) }
    let seconds = (value[0] * 10 + value[1]) * 3600 + (value[2] * 10 + value[3]) * 60
    return TimeZone(secondsFromGMT: sign == UInt8(ascii: "-") ? -seconds : seconds)
}

/// `2026-02-01 10:00`, in the timestamp's own offset
func formatDate(_ iso: String) -> String {
    if iso.isEmpty { return "unknown" }
    guard let ts = parseTimestamp(iso) else { return prefixScalars(iso, 16) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = ts.timeZone
    let style = Date.VerbatimFormatStyle(
        format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: ts.timeZone,
        calendar: calendar
    )
    return ts.date.formatted(style)
}

// ─── Date range ─────────────────────────────────────────────────────

struct DateRange {
    var since: Date?
    var until: Date?

    var isActive: Bool { since != nil || until != nil }

    /// An unparseable timestamp is outside every active range
    func contains(_ timestamp: String) -> Bool {
        if !isActive { return true }
        guard let date = parseTimestamp(timestamp)?.date else { return false }
        if let since, date < since { return false }
        if let until, date >= until { return false }
        return true
    }
}

struct DateError: Error { var message: String }

struct ParsedDate {
    var date: Date
    /// The input named a whole day rather than a precise time
    var dateOnly: Bool
}

private func daysBefore(_ date: Date, _ days: Int) -> Date? {
    utcCalendar.date(byAdding: .day, value: -days, to: date)
}

/// Days in "N days/weeks/months ago" and "last week"; a month is 30 days
private func unitDays(_ unit: Substring, _ n: Int) -> Int? {
    let (days, overflow): (Int, Bool)
    switch unit {
    case "day": (days, overflow) = (n, false)
    case "week": (days, overflow) = n.multipliedReportingOverflow(by: 7)
    case "month": (days, overflow) = n.multipliedReportingOverflow(by: 30)
    default: return nil
    }
    return overflow ? nil : days
}

private func singular(_ unit: Substring) -> Substring {
    var unit = unit
    while unit.hasSuffix("s") { unit = unit.dropLast() }
    return unit
}

/// "3 days ago", "2 weeks ago", "1 month ago"
private func parseAgo(_ lower: String, today: Date) -> Date? {
    guard lower.hasSuffix(" ago") else { return nil }
    let parts = splitWhitespace(String(lower.dropLast(4)))
    guard parts.count == 2, let n = Int(parts[0]),
          let days = unitDays(singular(Substring(parts[1])), n)
    else { return nil }
    return daysBefore(today, days)
}

/// "last week", "last month"
private func parseLast(_ lower: String, today: Date) -> Date? {
    guard lower.hasPrefix("last "), let days = unitDays(singular(lower.dropFirst(5)), 1) else { return nil }
    return daysBefore(today, days)
}

/// `YYYY-MM-DD`; a day that does not exist (2026-02-30) is an error rather
/// than the format style's rollover into the next month
private func parseDay(_ s: String) -> Date? {
    guard let date = try? dayStyle.parse(s) else { return nil }
    let written = s.split(separator: "-").map { Int($0) }
    let actual = utcCalendar.dateComponents([.year, .month, .day], from: date)
    return written == [actual.year, actual.month, actual.day] ? date : nil
}

func parseHumanDate(_ s: String) throws(DateError) -> ParsedDate {
    let trimmed = trimWhitespace(s)
    let lower = trimmed.lowercased()
    let today = utcCalendar.startOfDay(for: Date())

    if lower == "today" || lower == "now" { return ParsedDate(date: today, dateOnly: true) }
    if lower == "yesterday", let date = daysBefore(today, 1) { return ParsedDate(date: date, dateOnly: true) }
    if let date = parseAgo(lower, today: today) { return ParsedDate(date: date, dateOnly: true) }
    if let date = parseLast(lower, today: today) { return ParsedDate(date: date, dateOnly: true) }
    if let date = parseDay(trimmed) { return ParsedDate(date: date, dateOnly: true) }
    if let ts = parseTimestamp(trimmed) { return ParsedDate(date: ts.date, dateOnly: false) }
    throw DateError(message:
        "Cannot parse date: '\(trimmed)'. Try: today, yesterday, 3 days ago, last week, or YYYY-MM-DD")
}

/// The day after a whole-day boundary, so the range includes that day
private func nextDay(_ date: Date) -> Date {
    utcCalendar.date(byAdding: .day, value: 1, to: date) ?? date
}

func buildDateRange(since: String?, until: String?, date: String?) throws(DateError) -> DateRange {
    if let date {
        let parsed = try parseHumanDate(date)
        return DateRange(since: parsed.date, until: nextDay(parsed.date))
    }
    let sinceDate = try since.map { s throws(DateError) in try parseHumanDate(s).date }
    let untilDate = try until.map { u throws(DateError) in
        let parsed = try parseHumanDate(u)
        // A whole day ("2026-02-24", "yesterday") includes that day; a
        // precise time is used as-is.
        return parsed.dateOnly ? nextDay(parsed.date) : parsed.date
    }
    return DateRange(since: sinceDate, until: untilDate)
}
