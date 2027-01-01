import Foundation

/// Holidays worked out from the calendar. Asked for Easter's date, both models made one up.
enum Holidays {
    private static let fixed = ["christmas eve": (12, 24), "christmas": (12, 25), "christmas day": (12, 25), "new year's eve": (12, 31), "new years eve": (12, 31),
                                "new year's day": (1, 1), "new years day": (1, 1), "new years": (1, 1), "new year's": (1, 1), "new year": (1, 1),
                                "halloween": (10, 31), "valentine's day": (2, 14), "valentines day": (2, 14)]
    private static let american = ["independence day": (7, 4), "the fourth of july": (7, 4), "fourth of july": (7, 4), "4th of july": (7, 4), "veterans day": (11, 11), "juneteenth": (6, 19)]
    /// Month, weekday (1 is Sunday) and which one; -1 is the last.
    private static let moving = ["thanksgiving": (11, 5, 4), "mother's day": (5, 1, 2), "mothers day": (5, 1, 2), "father's day": (6, 1, 3), "fathers day": (6, 1, 3),
                                 "labor day": (9, 2, 1), "memorial day": (5, 2, -1), "martin luther king day": (1, 2, 3), "mlk day": (1, 2, 3), "presidents day": (2, 2, 3), "presidents' day": (2, 2, 3)]

    static func date(_ name: String, in year: Int, american us: Bool) -> Date? {
        let calendar = Calendar(identifier: .gregorian)
        func day(_ month: Int, _ day: Int) -> Date? { calendar.date(from: DateComponents(year: year, month: month, day: day)) }
        // "January 20th", "the 4th of July"
        let plain = name.replacingOccurrences(of: #"^the |(?<=\d)(?:st|nd|rd|th)\b|,| of(?= )"#, with: "", options: .regularExpression).split(separator: " ").map(String.init)
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        if plain.count == 2, let m = months.firstIndex(of: plain[0]) ?? months.firstIndex(of: plain[1]), let d = Int(plain[0]) ?? Int(plain[1]), (1...31).contains(d) {
            return day(m + 1, d).flatMap { calendar.component(.month, from: $0) == m + 1 ? $0 : nil }
        }
        if let (m, d) = fixed[name] ?? (us ? american[name] : nil) { return day(m, d) }
        if us, let (m, weekday, nth) = moving[name] {
            return calendar.date(from: DateComponents(year: year, month: m, weekday: weekday, weekdayOrdinal: nth))
        }
        guard let shift = ["easter": 0, "easter sunday": 0, "good friday": -2, "easter monday": 1, "ash wednesday": -46][name] else { return nil }
        // The Gregorian calendar's own rule for Easter Sunday.
        let a = year % 19, b = year / 100, c = year % 100, h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7, m = (a + 11 * h + 22 * l) / 451, n = h + l - 7 * m + 114
        return day(n / 31, n % 31 + 1).flatMap { calendar.date(byAdding: .day, value: shift, to: $0) }
    }

    /// The next one, today included.
    static func next(_ name: String, after now: Date, american us: Bool = Locale.current.region?.identifier == "US") -> Date? {
        let calendar = Calendar(identifier: .gregorian), today = calendar.startOfDay(for: now), year = calendar.component(.year, from: now)
        return [year, year + 1].compactMap { date(name, in: $0, american: us) }.first { $0 >= today }
    }

    /// "When is Easter?", "what day is Thanksgiving next year", "what day does Christmas fall on in 2030".
    static func answer(_ text: String, now: Date, american us: Bool = Locale.current.region?.identifier == "US") -> String? {
        let pattern = #"^(?:when(?:'s| is| does| was)?|what (?:day|date)(?: of the week)?(?:'s| is| does| was| will)?(?: the)?|what(?:'s| is) the date (?:of|for)) (.+?)(?: (?:fall|land|come|be)(?: on)?)?,?(?: (this year|next year|(?:in )?\d{4}))?(?: on)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern), let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let name = Range(m.range(at: 1), in: text).map({ String(text[$0]) }) else { return nil }
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let found: Date?
        switch Range(m.range(at: 2), in: text).map({ String(text[$0]) }) {
        case nil: found = next(name, after: now, american: us)
        case "this year"?: found = date(name, in: year, american: us)
        case "next year"?: found = date(name, in: year + 1, american: us)
        case let said?: found = Int(said.suffix(4)).flatMap { date(name, in: $0, american: us) }
        }
        return found.map { "\($0.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))." }
    }
}
