import Foundation

/// Requests answered by macOS itself: no model and no Siri, so they are quick and nothing is invented.
enum DirectRequest: Equatable {
    enum Span: Equatable { case day(Date), week, next, days(Date, Int), find(String) }

    case startTimer(seconds: Int, label: String), alarm(When), cancelTimers, timerStatus
    case reminder(String, When?), reminders
    case agenda(Span), addEvent(String, When, minutes: Int)
    case runShortcut(String), listShortcuts
    case findFile(String), openFound(Int)
    case mail(from: String?)
    case call(String, video: Bool), directions(String)
    case battery, storage, wifi(Bool), brightness(Int?, Int) // a percentage, or a step up or down
    case playMusic(String, shuffle: Bool, smart: Bool = false, mine: Bool = false), shuffle(Bool), savePlaylist(String), nowPlaying

    /// "Take out the trash every Monday at 8": what, when and how often.
    static func reminding(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> DirectRequest? {
        let repeats = When.repeating(text), said = repeats?.rest ?? text
        var when = When.find(in: said, now: now, calendar: calendar)
        if let every = repeats?.every {
            when = when ?? When(date: calendar.startOfDay(for: now), hasTime: false, rest: said)
            when?.every = every
            // "Every weekday" said on a Friday night starts on Monday.
            while every == "weekday", let d = when?.date, calendar.isDateInWeekend(d), let next = calendar.date(byAdding: .day, value: 1, to: d) { when?.date = next }
        }
        let body = (when?.rest ?? said).split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: #"^(?i)(?:to|that|about)\s+"#, with: "", options: .regularExpression)
        return body.isEmpty ? nil : .reminder(body.prefix(1).uppercased() + body.dropFirst(), when)
    }

    static func parse(_ utterance: String, shortcuts: [String] = [], now: Date = Date(), calendar: Calendar = .current) -> DirectRequest? {
        var text = utterance.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        text = text.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?i)(?:(?:ok|okay|hey|so|now|please|alright|and)[,.]?\s+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?i)(?:can|could|would|will) you (?:please )?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i),?\s+please$"#, with: "", options: .regularExpression)
        let lower = text.lowercased()
        func match(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?i)(?:" + pattern + ")$"),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
        }
        func has(_ pattern: String) -> Bool { match(pattern) != nil }
        func mentions(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        /// The days a calendar question is about.
        func span(_ words: String) -> Span {
            let today = calendar.startOfDay(for: now), weekday = calendar.component(.weekday, from: now)
            func ahead(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today) ?? today }
            if words.contains("yesterday") { return .day(ahead(-1)) }
            if words.contains("weekend") {
                let next = words.contains("next weekend")
                return weekday == 1 && !next ? .day(today) : .days(ahead((7 - weekday) % 7 + (next && weekday != 1 ? 7 : 0)), 2)
            }
            if words.contains("next week") { return .days(ahead((9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7), 7) }
            if words.contains("week") { return .week }
            return .day(calendar.startOfDay(for: When.find(in: words, now: now, calendar: calendar)?.date ?? now))
        }
        func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

        // Shortcuts
        let bare = lower.replacingOccurrences(of: #"^(?:run|start|begin|activate|do|launch|use)\s+(?:the |my )?(?:shortcut (?:called |named )?)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+shortcut$"#, with: "", options: .regularExpression)
        if mentions(#"^(?:run|start|activate|do|use|launch)\b"#), let name = shortcuts.first(where: { AssistantRequest.key($0) == AssistantRequest.key(bare) }) { return .runShortcut(name) }
        if let g = match(#"(?:run|start|use) (?:the |my )?(?:shortcut (?:called |named )?(.+)|(.+) shortcut)"#) { return .runShortcut(g[1].isEmpty ? g[2] : g[1]) }
        if has(#"(?:what|which|list|show)(?: are| me)? ?(?:my |the )?shortcuts(?: do i have| are there)?"#) { return .listShortcuts }

        // Timers and alarms
        if has(#"(?:cancel|stop|clear|end|delete|turn off) (?:the |my |all |all my )*(?:\w+ )?(?:timers?|alarms?)"#) { return .cancelTimers }
        if has(#"how (?:much time|long)(?: is)? (?:left|remaining)(?: on (?:the |my )?(?:timer|alarm))?|(?:check|what's on) (?:the |my )?(?:timer|alarm)s?|(?:do i have |are there )?any (?:timers|alarms)(?: set| on)?|(?:what|when) (?:timers|alarms) (?:do i have|are set)"#) { return .timerStatus }
        if lower.contains("timer"), !mentions(#"\b(?:two|three|four|2|3|4|both|several) timers\b"#), mentions(#"^(?:set|start|make|create|give|put|begin|an? |\#(When.numberPattern)\b|timer|new)"#), let d = When.duration(text) {
            var label = text
            label.removeSubrange(d.range)
            label = label.replacingOccurrences(of: #"(?i)\b(?:set|start|make|create|give me|put on|begin|an?|the|new|timer|for|of|called|named|on|to|me)\b"#, with: " ", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.-"))
            return .startTimer(seconds: d.seconds, label: label)
        }
        var alarmText = text
        // Waking up means the morning unless something else is said.
        if mentions(#"^wake me"#), !mentions(#"\b(?:[ap]\.?m\b|noon|night|tonight|evening|afternoon|morning)"#) {
            alarmText = text.replacingOccurrences(of: #"(?i)\b(at|by) (\d{1,2}(?:[:.]\d{2})?)\b"#, with: "$1 $2 am", options: .regularExpression)
        }
        if mentions(#"^(?:set|create|make|put) (?:an |my |the )?alarm\b|^wake me(?: up)?\b|^alarm (?:for|at)\b"#), let w = When.find(in: alarmText.replacingOccurrences(of: #"(?i)\bfor (?=(?:six|seven|eight|nine|ten|five|four|eleven|twelve)\b)"#, with: "at ", options: .regularExpression), now: now, calendar: calendar), w.hasTime { return .alarm(w) }

        // Reminders
        if has(#"(?:what are|what's|list|show|read)(?: me)? (?:on )?(?:my |the )(?:reminders|to-?do(?:s| list)?|tasks)(?: today| for today| due today)?|(?:do i have )?any reminders(?: today)?"#) { return .reminders }
        if let g = match(#"(?:set |make |create |add )?(?:a )?remind(?:er)?(?: me)?(?: to| that| about| for)?[,:]? (.+)"#) {
            if let reminder = reminding(g[1], now: now, calendar: calendar) { return reminder }
        }

        if let g = match(#"add (.+?) to (?:my )?reminders(?: list)?"#) { return .reminder(capital(g[1]), nil) }

        // Calendar
        if has(#"(?:what(?:'s| is)|when(?:'s| is)) (?:my )?next (?:meeting|event|class|appointment|thing)(?: on my calendar)?"#) { return .agenda(.next) }
        if has(#"(?:what(?:'s| is| does) |how(?:'s| is| does) |show (?:me )?|read (?:me )?|check |do i have |what do i have |am i (?:free|busy)|any (?:meetings|events|classes|plans)).*"#),
           mentions(#"\b(?:my calendar|the calendar|my schedule|my agenda|my day|my week|my today|meetings|(?:any|my) (?:events|classes|plans)|am i (?:free|busy)|do i have (?:anything|a class|class|today|tomorrow|this|on|planned)|what do i have (?:today|tomorrow|this|on|next|planned))\b"#) {
            return .agenda(span(lower))
        }
        // Speed made up an answer to this.
        if has(#"did i have (?:anything|something|any (?:meetings|events|classes|plans)|a (?:meeting|class))(?: .+)?"#) { return .agenda(span(lower)) }
        if has(#"what (?:was|am|are) (?:i|we) supposed to (?:do|be doing|be at)(?: .+)?"#) { return .agenda(span(lower)) }
        if has(#"what (?:do i|have i|do i still) (?:have|need|got) to do(?: today| tomorrow| now| next)?"#) { return .reminders }
        // "What am I doing this weekend?" is on the calendar, not on the web.
        if let g = match(#"what (?:am i|are we) (?:doing|up to)(?: on| for)? (.+)"#), lower.contains("week") || When.find(in: g[1], now: now, calendar: calendar)?.rest.isEmpty == true { return .agenda(span(lower)) }
        if let g = match(#"(?:when|what time)(?:'s| is| do i have)? (?:my |the |our )(?:next )?(.{2,40}? ?(?:appointment|meeting|class|exam|test|game|practice|party|flight|interview|lesson|trip|birthday|recital|rehearsal|concert|dinner|lunch))"#) { return .agenda(.find(g[1].lowercased())) }
        // "What is on Thursday?", "anything happening December 17?": a day with nothing else is a calendar question.
        if let g = match(#"(?:what(?:'s| is)|is there anything|anything|what do i have) (?:on|happening|going on|planned|scheduled|in my calendar|on my calendar)(?: for| on)? (.+)"#),
           let w = When.find(in: g[1], now: now, calendar: calendar), !w.hasTime,
           w.rest.range(of: #"(?i)^(?:(?:the|this|next|for|on)\s*)*$"#, options: .regularExpression) != nil {
            return .agenda(.day(calendar.startOfDay(for: w.date)))
        }
        // "From 12 to 1" is a start and a length.
        var said = text.replacingOccurrences(of: #"(?i)\s+(?:on|to|in|onto) (?:my |the )?calendar(?: for)?\b"#, with: "", options: .regularExpression), minutes = 60
        if let regex = try? NSRegularExpression(pattern: #"(?i)\bfrom (\d{1,2})(?::(\d{2}))? ?([ap])?\.?m?\.? (?:to|until|till|-) (\d{1,2})(?::(\d{2}))? ?([ap])?\.?(?:m\b)?\.?"#),
           let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let whole = Range(m.range, in: said) {
            let g = (0..<7).map { i in Range(m.range(at: i), in: said).map { String(said[$0]) } ?? "" }
            let from = (Int(g[1]) ?? 0) % 12 * 60 + (Int(g[2]) ?? 0), to = (Int(g[4]) ?? 0) % 12 * 60 + (Int(g[5]) ?? 0), length = (to - from + 720) % 720
            minutes = length == 0 ? 60 : length
            // "From 9 to 5 pm" starts in the morning; "from 3 to 4 pm" doesn't.
            let half = g[3].isEmpty ? (g[6].isEmpty ? "" : (from < to) == (g[6].lowercased() == "p") ? " pm" : " am") : " \(g[3])m"
            said.replaceSubrange(whole, with: "at \(g[1])\(g[2].isEmpty ? "" : ":" + g[2])\(half)")
        }
        func matchSaid(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?i)(?:" + pattern + ")$"), let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)) else { return nil }
            return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: said).map { String(said[$0]) } ?? "" }
        }
        if let g = matchSaid(#"(?:add|create|schedule|put|make|set up|book)(?: an?| the)? ?(?:new )?(?:calendar )?(event|meeting|appointment)?(?: called| named| for|:)? ?(.+?)"#),
           // Adding something at a time of day can only mean the calendar.
           mentions(#"\b(?:event|meeting|appointment|calendar|schedule|book)\b"#) || mentions(#"^add\b(?!.*\b(?:to|into) (?:my|the|our|a)\b)(?!.*\b(?:timer|alarm|reminder|note)\b)"#),
           let when = When.find(in: g[2], now: now, calendar: calendar), when.hasTime {
            var body = when.rest
            // "A two hour study session"
            if let d = When.duration(body), d.range.lowerBound == body.replacingOccurrences(of: #"(?i)^an? "#, with: "", options: .regularExpression).startIndex || body[..<d.range.lowerBound].count < 3, d.seconds >= 300, d.seconds <= 43200 {
                minutes = d.seconds / 60
                body = String(body[d.range.upperBound...])
            }
            if let d = When.duration(body), let r = body.range(of: #"(?i)\bfor (?=\#(When.numberPattern)\b|half)"#, options: .regularExpression), r.upperBound <= d.range.lowerBound {
                minutes = max(5, d.seconds / 60)
                body.removeSubrange(r.lowerBound..<d.range.upperBound)
            }
            body = body.replacingOccurrences(of: #"(?i)^(?:called|named|for|an?|the)\s+|\s+(?:to|on|in)(?: my)?(?: calendar)?$"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
            if body.count < 2 { body = g[1] } // "a meeting next Wednesday at 2"
            if body.count >= 2 { return .addEvent(capital(body), when, minutes: minutes) }
        }

        // Mail, calls, places
        if let g = match(#"(?:do i have |have i got |are there |any |check |check for |read |show (?:me )?)(?:any |my |the )?(?:new |unread |recent )?(?:e-?mails?|mail|inbox)(?: from (.+?))?(?: today)?"#) { return .mail(from: g[1].isEmpty ? nil : g[1]) }
        if let g = match(#"did (.+?) (?:e-?mail) me(?: back| today)?"#) { return .mail(from: g[1]) }
        if let g = match(#"(call|dial|phone|ring|facetime) (?:up )?(.{2,40}?)(?: (?:on|using) (?:facetime|speaker(?: ?phone)?|my (?:i?phone|mac|computer)))*"#), !["it", "it a day", "this", "that", "me", "the function"].contains(g[2].lowercased()), !g[2].lowercased().hasPrefix("it ") {
            return .call(g[2], video: g[1].lowercased() == "facetime" || lower.hasSuffix("on facetime"))
        }
        if let g = match(#"(?:get |give me |show me )?directions to (.{2,80})|(?:navigate|drive|take me) to (.{2,80})"#) { return .directions(g[1].isEmpty ? g[2] : g[1]) }

        // "Open Spotify and play ..." is one request. Spotify lets other apps turn on ordinary shuffle only.
        if let r = text.range(of: #"(?i)^(?:open|launch|go to|start) (?:up )?spotify,? (?:and|then|and then) (?=(?:smart )?(?:shuffle|play|put on)\b)"#, options: .regularExpression) {
            return parse(String(text[r.upperBound...]), shortcuts: shortcuts, now: now, calendar: calendar)
        }
        if let r = text.range(of: #"(?i)^smart[ -]shuffle\b"#, options: .regularExpression), case .playMusic(let name, _, _, let mine)? = parse("shuffle" + text[r.upperBound...], shortcuts: shortcuts, now: now, calendar: calendar) {
            return .playMusic(name, shuffle: true, smart: true, mine: mine)
        }
        // Music by name. Bare "play" and "pause", and videos, are handled as commands.
        if let g = match(#"(?:turn |switch )?shuffle (on|off)|(?:turn|switch) (on|off) shuffle"#) { return .shuffle((g[1] + g[2]).lowercased() == "on") }
        if lower == "shuffle" || lower == "shuffle it" || lower == "shuffle my music" || has(#"shuffle (?:my |the |this )?(?:playlist|songs?|music|queue|album)"#) { return .shuffle(true) }
        if has(#"what(?:'s| is) (?:this song|playing|this track|the song)(?: called| right now| on spotify)?|what song is (?:this|playing)|who(?:'s| is) (?:this by|singing)"#) { return .nowPlaying }
        if let g = match(#"save (?:this|that|the) (?:playlist|album|song|artist|link|spotify link) as (?:my )?(.{2,40})|this is my (.{2,40}) playlist"#) { return .savePlaylist(g[1].isEmpty ? g[2] : g[1]) }
        if let g = match(#"(play|shuffle|put on|start playing)(?: me)?(?: my| the| some)? (.{2,70}?)(?: on spotify| in spotify)?"#),
           !mentions(#"\b(?:videos?|youtube|clip|shorts?|netflix|twitch|movie|game|result|link|article|next|previous|first|second|third|again|last (?:one|song))\b"#) {
            var name = g[2].replacingOccurrences(of: #"(?i)\s+(?:playlist|album|mix|song|radio|station)$"#, with: "", options: .regularExpression)
            name = name.replacingOccurrences(of: #"(?i)^(?:song|playlist|album)s? (?:called |named |by )?"#, with: "", options: .regularExpression)
            let generic: Set<String> = ["music", "song", "songs", "it", "that", "this", "something", "spotify", "again", "some music", "my music", "pause", "along", "dead", "with", "chess", "audio", "sound", "dumb", "playlist"]
            if name.count >= 2, !generic.contains(name.lowercased()) { return .playMusic(name, shuffle: g[1].lowercased() == "shuffle", mine: mentions(#"^(?:play|shuffle|put on|start playing)(?: me)? my\b|\bplaylist\b"#)) }
        }

        // This Mac
        if has(#"(?:how much|what's(?: my| the)?|what is(?: my| the)?|check(?: my| the)?|how's(?: my| the)?) ?(?:battery)(?: level| percentage| life)?(?: do i have)?(?: left| remaining)?|battery(?: level)?"#) { return .battery }
        if has(#"how much (?:storage|disk space|space)(?: do i have)?(?: left| free)?(?: on my mac)?|(?:check|what's) my storage"#) { return .storage }
        if let g = match(#"(?:set |turn |change |put )?(?:the |my )?(?:screen )?brightness (?:to |at )?(\d{1,3})\s*(?:%|percent)?"#), let level = Int(g[1]), level <= 100 { return .brightness(level, 0) }
        if has(#"(?:turn |make )?(?:the |my )?(?:screen )?(?:brightness up|brighter|a (?:bit|little) brighter)|(?:turn up|raise|increase) (?:the |my )?(?:screen )?brightness|brighten (?:the |my )?screen"#) { return .brightness(nil, 20) }
        if has(#"(?:turn |make )?(?:the |my )?(?:screen )?(?:brightness down|dimmer|a (?:bit|little) (?:dimmer|darker))|(?:turn down|lower|decrease) (?:the |my )?(?:screen )?brightness|dim (?:the |my )?screen"#) { return .brightness(nil, -20) }
        if let g = match(#"(?:turn|switch) (on|off) (?:the |my )?wi-?fi|(?:turn|switch) (?:the |my )?wi-?fi (on|off)"#) { return .wifi((g[1] + g[2]).lowercased() == "on") }
        if has(#"(?:enable|connect) (?:the |my )?wi-?fi"#) { return .wifi(true) }
        if has(#"(?:disable|disconnect) (?:the |my )?wi-?fi"#) { return .wifi(false) }

        // Files
        if let n = openIndex(lower) { return .openFound(n) }
        if let g = match(#"(?:find|search for|locate|look for|where(?:'s| is)|pull up) (?:me )?(?:my |the |a )?(.{2,60}?) (file|document|doc|pdf|spreadsheet|presentation|slides|folder|image|photo|screenshot)s?(?: (?:on|in) my (?:mac|computer|documents|desktop|downloads))?"#) {
            return .findFile(["word", "pdf", "excel", "new", "latest", "last"].contains(g[1].lowercased()) ? g[1] + " " + g[2] : g[1])
        }
        if let g = match(#"(?:find|locate|where(?:'s| is)) my (.{2,60}?)(?: (?:on|in) my (?:mac|computer|documents|desktop|downloads))?"#),
           g[1].range(of: #"(?i)^(?:phone|iphone|ipad|keys|wallet|airpods|car|location|friends?|watch|mac|dog|cat|mom|dad)\b|calendar|schedule"#, options: .regularExpression) == nil { return .findFile(g[1]) }
        return nil
    }

    /// "open the first file" after a file search; "open the first one" is decided by what was listed last.
    private static func openIndex(_ s: String) -> Int? {
        let words = ["first": 0, "second": 1, "third": 2, "fourth": 3, "fifth": 4, "1": 0, "2": 1, "3": 2, "one": 0, "two": 1, "three": 2]
        if ["open it", "open that", "open that one", "open the file", "open that file", "show me that file"].contains(s) { return 0 }
        guard s.range(of: #"^(?:open|show me) (?:the )?(?:first|second|third|fourth|fifth) (?:one|file|document)$|^(?:open|show me) (?:number|file) (?:\d|one|two|three)$"#, options: .regularExpression) != nil else { return nil }
        return s.split(separator: " ").reversed().compactMap { words[String($0)] }.last
    }
}
