import Foundation

/// Finds a spoken date or time ("tomorrow at 6", "in 20 minutes", "Friday at 3:30 p.m.") and
/// returns it with the words that are left.
struct When: Equatable {
    var date: Date
    var hasTime: Bool
    var rest: String
    /// "Every Monday" is "week", "every day" is "day"; "other week" is every second one.
    var every: String?

    /// "Every Monday at 8": what repeats, and the words without it.
    static func repeating(_ text: String) -> (every: String, rest: String)? {
        guard let r = text.range(of: #"(?i)\b(?:every (?:single |other )?(?:day|morning|afternoon|evening|night|weekday|week|month|year|(?=(?:sun|mon|tues|wednes|thurs|fri|satur)day\b))|(?:daily|weekly|monthly|yearly)\b)"#, options: .regularExpression) else { return nil }
        let said = text[r].lowercased()
        let part = ["morning", "afternoon", "evening", "night"].first { said.contains($0) }
        let bare = ["every", "single", "other"].contains { said.trimmingCharacters(in: .whitespaces).hasSuffix($0) }
        let every = said.contains("month") ? "month" : said.contains("year") ? "year" : said.contains("weekday") ? "weekday" : said.contains("week") || bare ? "week" : "day"
        return ((said.contains("other") && every != "weekday" ? "other " : "") + every, text.replacingCharacters(in: r, with: part.map { $0 == "night" ? "at night" : "in the \($0)" } ?? ""))
    }

    private static let numbers: [String: Double] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40,
        "forty-five": 45, "forty five": 45, "twenty-five": 25, "twenty five": 25, "fifty": 50, "sixty": 60, "ninety": 90]
    static let numberPattern = #"(?:\d+(?:\.\d+)?|forty[- ]five|twenty[- ]five|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|ninety)"#
    private static let days = ["sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7]
    private static let months = ["january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8, "september": 9, "october": 10, "november": 11, "december": 12]

    static func number(_ s: String) -> Double? { Double(s) ?? numbers[s.lowercased()] }

    /// "10 minutes", "an hour and a half", "1 hour 20 minutes", "half an hour".
    static func duration(_ text: String) -> (seconds: Int, range: Range<String.Index>)? {
        if let r = text.range(of: #"(?i)\b(?:\#(numberPattern) )?hours? and a half\b|\b(?:an|one) and a half hours\b|\bhalf (?:an )?hour\b"#, options: .regularExpression) {
            let s = text[r].lowercased()
            if s.hasPrefix("half") { return (1800, r) }
            return (Int(min(s.split(separator: " ").first.flatMap { number(String($0)) } ?? 1, 10_000) * 3600) + 1800, r) // a huge number would crash
        }
        guard let regex = try? NSRegularExpression(pattern: #"(?i)\b(\#(numberPattern))[ -]?(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?)\b"#) else { return nil }
        var total = 0.0, first: Range<String.Index>?, last: Range<String.Index>?
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(m.range, in: text), let nr = Range(m.range(at: 1), in: text), let ur = Range(m.range(at: 2), in: text), let n = number(String(text[nr])) else { continue }
            if let last, !["", "and"].contains(text[last.upperBound..<whole.lowerBound].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ,"))) { break }
            let u = text[ur].lowercased()
            total += n * (u.hasPrefix("s") ? 1 : u.hasPrefix("m") ? 60 : u.hasPrefix("h") ? 3600 : u.hasPrefix("d") ? 86400 : 604800)
            if first == nil { first = whole }
            last = whole
        }
        guard total > 0, total < 3.2e9, let first, let last else { return nil }
        return (Int(total), first.lowerBound..<last.upperBound)
    }

    static func find(in text: String, now: Date = Date(), calendar: Calendar = .current) -> When? {
        var rest = text
        // "Half past six" and "quarter to seven".
        if let regex = try? NSRegularExpression(pattern: #"(?i)\b(?:at )?(?:a )?(half past|quarter past|quarter after|quarter to|quarter of|quarter till) (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b"#),
           let m = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let whole = Range(m.range, in: rest), let k = Range(m.range(at: 1), in: rest), let n = Range(m.range(at: 2), in: rest), let h = number(String(rest[n])).map({ Int($0) }) {
            let kind = rest[k].lowercased()
            let before = !kind.hasPrefix("half") && !kind.hasSuffix("past") && !kind.hasSuffix("after")
            rest.replaceSubrange(whole, with: "at \(before ? (h + 10) % 12 + 1 : h):\(kind.hasPrefix("half") ? "30" : before ? "45" : "15")")
        }
        func take(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "(?i)" + pattern),
                  let m = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let whole = Range(m.range, in: rest) else { return nil }
            let groups = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: rest).map { String(rest[$0]) } ?? "" }
            rest.replaceSubrange(whole, with: " ")
            return groups
        }
        func tidy(_ s: String) -> String {
            s.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: #"\s+([,.?!])"#, with: "$1", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
        }
        if let r = rest.range(of: #"(?i)\bin (?=\#(numberPattern)\b|half)"#, options: .regularExpression) {
            let tail = String(rest[r.upperBound...])
            if let d = duration(tail), d.range.lowerBound == tail.startIndex {
                // Days and weeks name a day; smaller units name a moment.
                return When(date: now.addingTimeInterval(Double(d.seconds)), hasTime: d.seconds % 86400 != 0, rest: tidy(rest[..<r.lowerBound] + " " + tail[d.range.upperBound...]))
            }
        }
        var day: Date?, defaultHour: Int?
        let today = calendar.startOfDay(for: now)
        func ahead(_ n: Int) -> Date? { calendar.date(byAdding: .day, value: n, to: today) }
        if take(#"\b(?:on )?(?:the )?day after tomorrow\b"#) != nil { day = ahead(2) }
        else if take(#"\btomorrow\b"#) != nil { day = ahead(1) }
        else if take(#"\btonight\b"#) != nil { day = today; defaultHour = 20 }
        else if take(#"\btoday\b"#) != nil { day = today }
        else if take(#"\bnext week\b"#) != nil { day = ahead(7) }
        else if let g = take(#"\b(?:on )?(?:the )?(?:(january|february|march|april|may|june|july|august|september|october|november|december) (\d{1,2})(?:st|nd|rd|th)?|(\d{1,2})(?:st|nd|rd|th)? of (january|february|march|april|may|june|july|august|september|october|november|december))\b"#),
                let n = Int(g[2].isEmpty ? g[3] : g[2]), (1...31).contains(n) {
            // A named date wins over the weekday said with it ("Thursday, December 17").
            _ = take(#"\b(?:on |this |next )?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday),?\s*(?:the )?"#)
            var c = calendar.dateComponents([.year], from: now)
            c.month = months[(g[1].isEmpty ? g[4] : g[1]).lowercased()]; c.day = n
            if let d = calendar.date(from: c) { day = d < today ? calendar.date(byAdding: .year, value: 1, to: d) : d }
        } else if let g = take(#"\b(?:on |this |next |by )?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#) {
            let n = (days[g[1].lowercased()]! - calendar.component(.weekday, from: now) + 7) % 7
            day = ahead(n == 0 ? 7 : n)
            _ = take(#"^\W*the (?:\d{1,2})(?:st|nd|rd|th)\b"#) // "Thursday the 17th"
        } else if let g = take(#"\b(?:on|by|for) the (\d{1,2})(?:st|nd|rd|th)\b"#), let n = Int(g[1]), (1...31).contains(n) {
            // The next month that has such a day.
            day = calendar.component(.day, from: now) == n ? today : calendar.nextDate(after: today, matching: DateComponents(day: n), matchingPolicy: .strict)
        }
        var hour: Int?, minute = 0
        if let g = take(#"\b(?:at |by |around )?(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?)(?![a-z])"#), let h = Int(g[1]), (1...12).contains(h) {
            hour = h % 12 + (g[3].lowercased().hasPrefix("p") ? 12 : 0)
            minute = Int(g[2]) ?? 0
        } else if take(#"\b(?:at |by )?noon\b"#) != nil { hour = 12 }
        else if take(#"\b(?:at |by )?midnight\b"#) != nil { hour = 0; day = calendar.date(byAdding: .day, value: 1, to: day ?? today) }
        else if let g = take(#"\b(?:at|by|around|for) (\d{1,2})(?:[:.](\d{2}))?(?: o'?clock)?\b(?! (?:seconds?|minutes?|hours?|days?|weeks?|percent|%))"#), let h = Int(g[1]), (0...23).contains(h) {
            minute = Int(g[2]) ?? 0
            hour = guess(h, minute, day: day, now: now, evening: defaultHour == 20, calendar: calendar)
        } else if let g = take(#"\b(?:at|by|around) (one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?: (thirty|fifteen|forty-five|forty five|o'?clock))?\b"#), let h = number(g[1]) {
            minute = Int(number(g[2]) ?? 0)
            hour = guess(Int(h), minute, day: day, now: now, evening: defaultHour == 20, calendar: calendar)
        }
        if take(#"\bin the morning\b|\bthis morning\b|\bmorning\b"#) != nil { if hour == nil { defaultHour = 9 } else if hour! >= 12 { hour! -= 12 } }
        else if take(#"\bin the afternoon\b|\bthis afternoon\b|\bafternoon\b"#) != nil { if hour == nil { defaultHour = 15 } else if hour! < 12 { hour! += 12 } }
        else if take(#"\bin the evening\b|\bthis evening\b|\bat night\b|\bevening\b"#) != nil { if hour == nil { defaultHour = 18 } else if hour! < 12 { hour! += 12 } }
        guard day != nil || hour != nil || defaultHour != nil else { return nil }
        var base = day ?? today
        if let h = hour ?? defaultHour {
            base = calendar.date(bySettingHour: h, minute: minute, second: 0, of: base) ?? base
            if day == nil, base <= now { base = calendar.date(byAdding: .day, value: 1, to: base) ?? base } // "at 6" already past means tomorrow
        }
        return When(date: base, hasTime: hour != nil || defaultHour != nil, rest: tidy(rest))
    }

    /// "at 6" without a.m. or p.m.: the next one, and never the small hours.
    private static func guess(_ h: Int, _ m: Int, day: Date?, now: Date, evening: Bool, calendar: Calendar) -> Int {
        if h > 12 || h == 0 { return h }
        let am = h % 12, pm = am + 12
        if evening { return pm }
        if let day, !calendar.isDate(day, inSameDayAs: now) { return h < 7 || h == 12 ? pm : am }
        let current = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        return am >= 7 && am * 60 + m > current ? am : pm
    }
}
