#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// The one place SpendAI turns date wording into a half-open `[start, end)` interval in the LOCAL
/// calendar. Pure Foundation and deterministic: the on-device model never computes a boundary.
///
/// "Last week" and "past 7 days" are different things here: "last week" is the previous calendar
/// week under the Budget Settings week-start preference; "past 7 days" is a rolling window ending
/// today. Naming weekdays ("last Monday through last Friday") overrides the week-start preference.
enum SpendAIDateRangeResolver {
    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    private static let weekdayPattern = "sunday|monday|tuesday|wednesday|thursday|friday|saturday"

    /// Resolves `normalized` (already lowercased). `priorRange` is the previous turn's interval, used
    /// only to narrow a weekday span like "Monday to Friday" that carries no week of its own.
    static func resolve(
        _ normalized: String,
        now: Date,
        calendar: Calendar,
        weekStartsOnSunday: Bool,
        priorRange: DateInterval? = nil
    ) -> (DateInterval?, String) {
        if let explicit = explicitDateRange(normalized, now: now, calendar: calendar) {
            return (explicit, describe(explicit, calendar: calendar))
        }

        // A named month ("in October", "for the month of October", "last March", "February 2028").
        // After explicit day ranges (which also contain month names) and before the rolling windows.
        if let named = namedMonthRange(in: normalized, now: now, calendar: calendar) {
            return named
        }

        // Years and quarters ("this year", "last year", "year to date", "in 2025", "last quarter",
        // "Q3 2026"). Before the week/month words so "last quarter" is never read as "this quarter".
        if let yearly = yearOrQuarterRange(in: normalized, now: now, calendar: calendar) {
            return yearly
        }

        if let span = weekdaySpan(in: normalized) {
            let base: DateInterval?
            if normalized.contains("last week") {
                base = lastWeek(now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            } else if normalized.contains("this week") {
                base = DateRangeHelper.weekRangeContaining(now, weekStartsOnSunday: weekStartsOnSunday, calendar: calendar)
            } else if normalized.contains("last \(weekdayNames[span.start - 1])") || normalized.contains("last \(weekdayNames[span.end - 1])") {
                base = nil
            } else {
                base = priorRange
            }
            if let interval = weekdayInterval(start: span.start, end: span.end, within: base, now: now, calendar: calendar) {
                return (interval, describe(interval, calendar: calendar))
            }
        }

        if let weekday = singleLastWeekday(in: normalized) {
            let day = mostRecentWeekday(weekday, before: now, calendar: calendar)
            let interval = DateRangeHelper.dayRangeContaining(day, calendar: calendar)
            return (interval, describe(interval, calendar: calendar))
        }

        if normalized.contains("yesterday") {
            let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
            return (DateRangeHelper.dayRangeContaining(yesterday, calendar: calendar), "yesterday")
        }
        if normalized.contains("today") {
            return (DateRangeHelper.dayRangeContaining(now, calendar: calendar), "today")
        }
        if containsAny(normalized, ["past two weeks", "last two weeks", "past 2 weeks", "last 2 weeks", "last 14 days", "past 14 days", "two weeks ago", "2 weeks ago"]) {
            return (rollingDays(14, endingAt: now, calendar: calendar), "the past 14 days")
        }
        if let days = explicitDayCount(normalized) {
            return (rollingDays(days, endingAt: now, calendar: calendar), "the past \(days) days")
        }
        // "past 3 months", "last two weeks", "last 2 years": a rolling window ending today, inclusive. The
        // count is explicit, so this is never a guess; the label says exactly what was used.
        if let (count, unit) = explicitRollingCount(normalized) {
            let startOfToday = calendar.startOfDay(for: now)
            let endExclusive = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
            let component: Calendar.Component = unit == "year" ? .year : (unit == "month" ? .month : .weekOfYear)
            if let back = calendar.date(byAdding: component, value: -count, to: startOfToday),
               let start = calendar.date(byAdding: .day, value: 1, to: back) {
                return (DateInterval(start: start, end: endExclusive), "the past \(count) \(unit)\(count == 1 ? "" : "s")")
            }
        }
        if containsAny(normalized, ["past week", "last 7 days", "past 7 days"]) {
            return (rollingDays(7, endingAt: now, calendar: calendar), "the past 7 days")
        }
        if normalized.contains("this week") {
            return (DateRangeHelper.weekRangeContaining(now, weekStartsOnSunday: weekStartsOnSunday, calendar: calendar), "this week")
        }
        if normalized.contains("last week") {
            if let interval = lastWeek(now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday) {
                return (interval, "last week")
            }
            return (nil, "all time")
        }
        if normalized.contains("this month") {
            return (DateRangeHelper.monthRangeContaining(now, calendar: calendar), "this month")
        }
        if normalized.contains("last month") {
            return (DateRangeHelper.lastMonthRange(relativeTo: now, calendar: calendar), "last month")
        }
        return (nil, "all time")
    }

    // MARK: - Years and quarters

    private static let quarterWords: [String: Int] = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4]

    private static func calendarYear(_ year: Int, calendar: Calendar) -> DateInterval? {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return nil }
        return DateInterval(start: start, end: end)
    }

    private static func quarter(_ number: Int, of year: Int, calendar: Calendar) -> DateInterval? {
        guard (1...4).contains(number),
              let start = calendar.date(from: DateComponents(year: year, month: (number - 1) * 3 + 1, day: 1)),
              let end = calendar.date(byAdding: .month, value: 3, to: start) else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// Year- and quarter-sized periods. Nothing is invented: an explicit year always wins, and a bare
    /// quarter number ("Q3") with no year means the most recent such quarter that has begun.
    static func yearOrQuarterRange(in normalized: String, now: Date, calendar: Calendar) -> (DateInterval, String)? {
        let currentYear = calendar.component(.year, from: now)
        let currentQuarter = (calendar.component(.month, from: now) - 1) / 3 + 1
        let whole = NSRange(normalized.startIndex..., in: normalized)
        func firstGroups(_ pattern: String) -> [String?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: normalized, range: whole) else { return nil }
            return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: normalized).map { String(normalized[$0]) } }
        }

        // Explicit quarter: "Q3 2026", "q2", "third quarter of 2025", "the 2nd quarter".
        var quarterNumber: Int?
        var quarterYear: Int?
        if let g = firstGroups(#"\bq([1-4])\b(?:\s*(?:of\s+)?(\d{4}))?"#) {
            quarterNumber = g[1].flatMap { Int($0) }; quarterYear = g[2].flatMap { Int($0) }
        } else if let g = firstGroups(#"\b(first|second|third|fourth|1st|2nd|3rd|4th)\s+quarter\b(?:\s*(?:of\s+)?(\d{4}))?"#) {
            quarterNumber = g[1].flatMap { quarterWords[$0] }; quarterYear = g[2].flatMap { Int($0) }
        }
        if let number = quarterNumber {
            let year = quarterYear ?? (number <= currentQuarter ? currentYear : currentYear - 1)
            if let interval = quarter(number, of: year, calendar: calendar) { return (interval, "Q\(number) \(year)") }
            return nil
        }

        if containsAny(normalized, ["last quarter", "previous quarter", "prior quarter", "past quarter"]) {
            let previous = currentQuarter == 1 ? 4 : currentQuarter - 1
            let year = currentQuarter == 1 ? currentYear - 1 : currentYear
            if let interval = quarter(previous, of: year, calendar: calendar) { return (interval, "last quarter") }
        }
        if containsAny(normalized, ["this quarter", "current quarter"]) || normalized.range(of: #"\bquarter\b"#, options: .regularExpression) != nil {
            return (DateRangeHelper.quarterRangeContaining(now, calendar: calendar), "this quarter")
        }

        // "year to date", "ytd", "so far this year".
        if containsAny(normalized, ["year to date", "year-to-date", "ytd", "so far this year", "this year so far", "since january"]) {
            let startOfYear = calendar.date(from: DateComponents(year: currentYear, month: 1, day: 1)) ?? now
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            return (DateInterval(start: startOfYear, end: tomorrow), "year to date")
        }
        if containsAny(normalized, ["this year", "current year", "this calendar year"]) {
            return calendarYear(currentYear, calendar: calendar).map { ($0, "this year") }
        }
        if containsAny(normalized, ["last year", "previous year", "prior year", "past year"]) && !normalized.contains("last year's") {
            return calendarYear(currentYear - 1, calendar: calendar).map { ($0, "last year") }
        }
        if normalized.contains("last year's") {
            return calendarYear(currentYear - 1, calendar: calendar).map { ($0, "last year") }
        }

        // An explicit year needs a lead-in so a check number or an amount ("check 2025") isn't read as one.
        if let g = firstGroups(#"(?<![\d$#./,-])\b(?:in|for|during|throughout|of|year|during the year)\s+((?:19|20)\d{2})\b(?![\d/.,-]\d)"#),
           let year = g[1].flatMap({ Int($0) }) {
            return calendarYear(year, calendar: calendar).map { ($0, String(year)) }
        }
        return nil
    }

    /// Wording that clearly names a period this resolver could not turn into dates — so the caller can
    /// ask instead of silently answering for all time. Called only after `resolve` returned no range.
    static func unresolvedPeriodPhrase(_ normalized: String) -> String? {
        let units = "year|years|quarter|quarters|month|months|week|weeks|day|days|decade|semester|season|summer|winter|spring|fall|autumn|weekend|fortnight|holiday|holidays"
        let patterns = [
            #"\b(?:last|past|previous|prior|next|this|current)\s+(?:\d+\s+)?(?:\#(units))\b"#,
            #"\b\d+\s+(?:\#(units))\s+ago\b"#,
            #"\bsince\s+[a-z0-9]+"#,
            #"\bbetween\s+[a-z0-9/]+\s+and\s+[a-z0-9/]+"#,
            #"\b(?:19|20)\d{2}\b(?=\s*(?:to|through|-)\s*(?:19|20)\d{2})"#,
            #"\bfiscal\b"#,
        ]
        for pattern in patterns {
            if let range = normalized.range(of: pattern, options: .regularExpression) { return String(normalized[range]) }
        }
        return nil
    }

    // MARK: - Named months

    private static let monthWord = "(january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec)"

    /// Words that, directly before a month name, make it a period ("in October", "just October",
    /// "the month of October", "last October"). "may" and "march" are also ordinary English words, so
    /// they are only ever read as months after one of these lead-ins or with a year.
    private static let monthLeadIns = "last|this|in|for|during|of|within|just|only|about|throughout"

    /// The whole of a named month as a half-open interval at local start-of-day, labelled "October 2026".
    ///
    /// Year rule (nothing is invented): an explicit year wins. Otherwise a bare month means the most
    /// recent such month that has begun — so "October" asked in October 2026 is October 2026, and
    /// "December" asked in January 2027 is December 2026. "last <month>" means the most recent one
    /// strictly BEFORE the current month ("last October" in October 2026 is October 2025); "this
    /// <month>" means this calendar year's.
    static func namedMonthRange(in normalized: String, now: Date, calendar: Calendar) -> (DateInterval, String)? {
        let whole = NSRange(normalized.startIndex..., in: normalized)
        // A month followed by a day number is a DAY ("october 5"), left to the explicit-date parser.
        let tail = "\\b\\.?(?:,?\\s+(?:of\\s+)?(\\d{4}))?(?!\\s*\\d)"

        var leadIn: String?
        var token: String?
        var yearText: String?

        let led = "\\b(\(monthLeadIns))\\s+(?:the\\s+)?(?:month\\s+of\\s+)?\(monthWord)\(tail)"
        if let regex = try? NSRegularExpression(pattern: led),
           let match = regex.firstMatch(in: normalized, range: whole) {
            func group(_ i: Int) -> String? { Range(match.range(at: i), in: normalized).map { String(normalized[$0]) } }
            leadIn = group(1); token = group(2); yearText = group(3)
        } else {
            let bare = "\\b\(monthWord)\(tail)"
            if let regex = try? NSRegularExpression(pattern: bare),
               let match = regex.firstMatch(in: normalized, range: whole) {
                func group(_ i: Int) -> String? { Range(match.range(at: i), in: normalized).map { String(normalized[$0]) } }
                token = group(1); yearText = group(2)
            }
        }
        guard let token, let monthIndex = monthPrefixes.firstIndex(where: { token.hasPrefix($0) }) else { return nil }
        // "may" / "march" with no lead-in and no year are ordinary words.
        if leadIn == nil, yearText == nil, ["may", "mar", "march"].contains(token) { return nil }

        let month = monthIndex + 1
        let currentYear = calendar.component(.year, from: now)
        let currentMonth = calendar.component(.month, from: now)
        let year: Int
        if let yearText, let explicit = Int(yearText) {
            year = explicit
        } else if leadIn == "last" {
            year = month < currentMonth ? currentYear : currentYear - 1
        } else if leadIn == "this" {
            year = currentYear
        } else {
            year = month <= currentMonth ? currentYear : currentYear - 1
        }
        guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "MMMM yyyy"
        return (DateInterval(start: start, end: end), formatter.string(from: start))
    }

    private static let monthToken = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
    private static let monthPrefixes = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// True when the wording gives a from/to pair of calendar dates ("September 1 to September 15",
    /// "between sep 3 and sep 7", "9/1 through 9/15").
    static func hasExplicitDateRange(_ normalized: String, now: Date, calendar: Calendar) -> Bool {
        explicitDateRange(normalized, now: now, calendar: calendar) != nil
    }

    /// An explicit date range, inclusive of both named days, as a half-open interval. Dates without a
    /// year use `now`'s year.
    static func explicitDateRange(_ normalized: String, now: Date, calendar: Calendar) -> DateInterval? {
        let connector = "\\s*(?:through|thru|to|until|till|-|–|—|and)\\s*"
        let year = calendar.component(.year, from: now)

        let named = "\\b\(monthToken)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?\(connector)(?:\\b\(monthToken)\\.?\\s+)?(\\d{1,2})(?:st|nd|rd|th)?\\b"
        if let regex = try? NSRegularExpression(pattern: named),
           let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) {
            func text(_ index: Int) -> String? { Range(match.range(at: index), in: normalized).map { String(normalized[$0]) } }
            if let firstMonth = text(1), let firstDay = text(2).flatMap({ Int($0) }), let lastDay = text(4).flatMap({ Int($0) }),
               let firstIndex = monthPrefixes.firstIndex(where: { firstMonth.hasPrefix($0) }) {
                let lastIndex = text(3).flatMap { name in monthPrefixes.firstIndex(where: { name.hasPrefix($0) }) } ?? firstIndex
                return interval(year: year, fromMonth: firstIndex + 1, day: firstDay, toMonth: lastIndex + 1, day: lastDay, calendar: calendar)
            }
        }

        let numeric = "\\b(\\d{1,2})/(\\d{1,2})(?:/(\\d{2,4}))?\(connector)(\\d{1,2})/(\\d{1,2})(?:/(\\d{2,4}))?\\b"
        if let regex = try? NSRegularExpression(pattern: numeric),
           let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) {
            func number(_ index: Int) -> Int? { Range(match.range(at: index), in: normalized).flatMap { Int(normalized[$0]) } }
            if let m1 = number(1), let d1 = number(2), let m2 = number(4), let d2 = number(5) {
                func fullYear(_ value: Int?) -> Int { value.map { $0 < 100 ? 2000 + $0 : $0 } ?? year }
                return interval(year: fullYear(number(3)), fromMonth: m1, day: d1, toMonth: m2, day: d2, toYear: fullYear(number(6)), calendar: calendar)
            }
        }
        return nil
    }

    private static func interval(year: Int, fromMonth: Int, day fromDay: Int, toMonth: Int, day toDay: Int, toYear: Int? = nil, calendar: Calendar) -> DateInterval? {
        guard (1...12).contains(fromMonth), (1...12).contains(toMonth),
              let start = calendar.date(from: DateComponents(year: year, month: fromMonth, day: fromDay)),
              let last = calendar.date(from: DateComponents(year: toYear ?? year, month: toMonth, day: toDay)),
              calendar.component(.day, from: start) == fromDay, calendar.component(.day, from: last) == toDay,
              last >= start,
              let end = calendar.date(byAdding: .day, value: 1, to: last) else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// True when the wording names two weekdays joined like "Monday to Friday".
    static func containsWeekdaySpan(_ normalized: String) -> Bool {
        weekdaySpan(in: normalized) != nil
    }

    static func lastWeek(now: Date, calendar: Calendar, weekStartsOnSunday: Bool) -> DateInterval? {
        let currentWeek = DateRangeHelper.weekRangeContaining(now, weekStartsOnSunday: weekStartsOnSunday, calendar: calendar)
        guard let start = calendar.date(byAdding: .day, value: -7, to: currentWeek.start),
              let end = calendar.date(byAdding: .day, value: -7, to: currentWeek.end) else { return nil }
        return DateInterval(start: start, end: end)
    }

    // MARK: - Weekdays

    private static func weekdaySpan(in normalized: String) -> (start: Int, end: Int)? {
        let pattern = "(\(weekdayPattern))\\s*(?:through|thru|to|until|till|-|–|—)\\s*(?:(?:last|this past|past)\\s+)?(\(weekdayPattern))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
              let first = Range(match.range(at: 1), in: normalized),
              let second = Range(match.range(at: 2), in: normalized),
              let startIndex = weekdayNames.firstIndex(of: String(normalized[first])),
              let endIndex = weekdayNames.firstIndex(of: String(normalized[second]))
        else { return nil }
        return (startIndex + 1, endIndex + 1)
    }

    private static func singleLastWeekday(in normalized: String) -> Int? {
        let pattern = "last\\s+(\(weekdayPattern))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
              let range = Range(match.range(at: 1), in: normalized),
              let index = weekdayNames.firstIndex(of: String(normalized[range]))
        else { return nil }
        return index + 1
    }

    /// The latest date with `weekday` (1 = Sunday) strictly before today: on a Monday, "last Monday"
    /// is seven days back, never today.
    private static func mostRecentWeekday(_ weekday: Int, before now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        let todayWeekday = calendar.component(.weekday, from: today)
        var daysBack = (todayWeekday - weekday + 7) % 7
        if daysBack == 0 { daysBack = 7 }
        return calendar.date(byAdding: .day, value: -daysBack, to: today) ?? today
    }

    private static func weekdayInterval(start startWeekday: Int, end endWeekday: Int, within base: DateInterval?, now: Date, calendar: Calendar) -> DateInterval? {
        let span = (endWeekday - startWeekday + 7) % 7

        if let base {
            var cursor = calendar.startOfDay(for: base.start)
            while cursor < base.end {
                if calendar.component(.weekday, from: cursor) == startWeekday {
                    let lastDay = calendar.date(byAdding: .day, value: span, to: cursor) ?? cursor
                    let end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
                    return DateInterval(start: cursor, end: min(end, base.end))
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
            return nil
        }

        let lastDay = mostRecentWeekday(endWeekday, before: now, calendar: calendar)
        guard let start = calendar.date(byAdding: .day, value: -span, to: lastDay),
              let end = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return nil }
        return DateInterval(start: start, end: end)
    }

    // MARK: - Helpers

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }

    private static func explicitDayCount(_ normalized: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:past|last)\s+(\d+)\s+days"#) else { return nil }
        let range = NSRange(normalized.startIndex..., in: normalized)
        guard let match = regex.firstMatch(in: normalized, range: range),
              let numberRange = Range(match.range(at: 1), in: normalized) else { return nil }
        return Int(normalized[numberRange])
    }

    private static let countWords: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                                                    "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    /// "(past|last) N (weeks|months|years)" where N is a digit string or a number word 1–12 (up to 60 for digits).
    private static func explicitRollingCount(_ normalized: String) -> (Int, String)? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:past|last)\s+(\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+(weeks?|months?|years?)\b"#) else { return nil }
        let range = NSRange(normalized.startIndex..., in: normalized)
        guard let match = regex.firstMatch(in: normalized, range: range),
              let n = Range(match.range(at: 1), in: normalized), let u = Range(match.range(at: 2), in: normalized) else { return nil }
        let token = String(normalized[n])
        guard let count = Int(token) ?? countWords[token], (1...60).contains(count) else { return nil }
        var unit = String(normalized[u]); if unit.hasSuffix("s") { unit.removeLast() }
        return (count, unit)
    }

    /// A rolling `days`-day window ending today, inclusive, half-open in the local calendar.
    static func rollingDays(_ days: Int, endingAt referenceDate: Date, calendar: Calendar) -> DateInterval {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let endExclusive = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        let start = calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: startOfToday) ?? startOfToday
        return DateInterval(start: start, end: endExclusive)
    }

    /// "Sep 21 through Sep 25" for a multi-day interval, "Sep 21" for a single day.
    static func describe(_ interval: DateInterval, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "MMM d"
        let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
        let first = formatter.string(from: interval.start)
        let last = formatter.string(from: max(lastDay, interval.start))
        return first == last ? first : "\(first) through \(last)"
    }
}
#endif
