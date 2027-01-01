import Foundation

/// Questions the offline model must not answer from memory.
enum QuestionKind: Equatable {
    case live      // weather, scores, prices, news: look it up
    case page      // "what does it say?": read what is in front
    case clock(String)
    case ordinary

    static func of(_ utterance: String, now: Date = Date()) -> QuestionKind {
        let text = utterance.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .?!\n"))
            .replacingOccurrences(of: #"^(?:(?:ok|okay|hey|so|and|now|well|um|uh|please)[,.]?\s+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:can|could|would) you (?:please )?(?:tell me |look up |find out )?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:tell me|do you know|i want to know) "#, with: "", options: .regularExpression)
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

        // A place needs a time zone lookup; the Mac only knows its own clock.
        if has(#"^what(?:'s| is)? (?:the )?time(?: is it)?(?: right now| now)?$|^what time is it(?: right now| now)?$"#) {
            return .clock("It's \(now.formatted(date: .omitted, time: .shortened)).")
        }
        if has(#"^what(?:'s| is)? (?:the )?(?:date|day)(?: is it)?(?: today)?$|^what(?:'s| is) today(?:'s date)?$|^what (?:day|date) is it(?: today)?$|^what(?:'s| is) today's date$"#) {
            return .clock("It's \(now.formatted(.dateTime.weekday(.wide).month(.wide).day().year())).")
        }
        if has(#"^(?:so )?what does (?:it|this|that|the (?:page|screen|site|website|article|result|answer|first result|top result)|this (?:page|article|site)|my screen|google) say\b"#)
            || has(#"^read (?:me )?(?:it|this|that|the (?:page|screen|article|answer|result)|this (?:page|article)|my screen)(?: to me| out loud| aloud)?$"#)
            || has(#"^what(?:'s| is) (?:on|this on) (?:my|the|this) (?:screen|page)|^what am i looking at|^what(?:'s| is) (?:this|the) (?:page|article|site|website) about"#)
            || has(#"^(?:summari[sz]e|explain|describe) (?:this|the|my) (?:page|article|screen|site|website)|^see my screen$|^do you see (?:it|this|that|my screen)$"#)
            || has(#"^(?:according to|based on|on) (?:this|the) (?:page|article|screen|site)\b"#)
            || aboutScreen(text)
            || has(#"^translate (?:this|the) (?:page|article|site|website)\b"#)
            || (wantsWholePage(text) && has(#"^(?!how (?:do|can|to)\b).*\b(?:this|the|my) (?:whole |entire |full )?(?:page|article|site|website|document|pdf|blog post)\b"#))
            || has(#"^(?:you )?(?:see|look at|check out|check) (?:my|the|this) screen\b|^what (?:do|can) you see\b|^see (?:this|that|it)$|^(?:do|can) you see (?:my screen|this|that|it|what i'm|what i am)\b"#)
            || has(#"^what(?:'s| is) (?:this|that|in this|in that) (?:picture|image|photo|chart|graph|diagram|video|map|meme)\b|^describe (?:this|that|the) (?:picture|image|photo|chart|graph|diagram|video)\b"#)
            // Messages and email on screen: "what did my dad send me?", "read my last text".
            || has(#"^what (?:did|does|has) (?!(?:you|i|we|u|they|it)\b)(?:my |the )?[a-z]+(?: (?:and |& )?[a-z]+){0,2} (?:send|sent|text|texted|say|said|write|wrote|email|emailed|reply|replied|ask|asked)\b"#)
            || has(#"^(?:read|what(?:'s| is| are| was| were)) (?:me )?(?:my |the |this |that )?(?:last |latest |new |newest |recent |unread )?(?:message|messages|text|texts|email|emails|reply|dm|dms)\b"#)
            || has(#"^who (?:just )?(?:texted|messaged|emailed|wrote to|replied to) me\b|^did (?:my )?[a-z]+(?: [a-z]+)? (?:text|message|email|reply|write)(?: to)? me\b"#) {
            return .page
        }
        if let days = daysUntil(text, now: now) { return .clock(days) }
        if let day = Holidays.answer(text, now: now) { return .clock(day) }
        if let time = clockMath(text, now: now) { return .clock(time) }
        // "What does this mean?", "who is this?": whatever is in front.
        if has(#"^(?:what(?:'s| is| does| are) (?:this|these)(?: mean| about| say)?|who(?:'s| is| are) (?:this|these)|(?:explain|summari[sz]e|describe|define) (?:this|these)|(?:quiz|test) me on (?:this|these|it)|(?:what(?:'s| is) the )?answer (?:to |for )?(?:this|(?:question |number |problem )+(?:\d+|one|two|three|four|five))|how do (?:i|you) (?:spell|say|pronounce) this)$"#) { return .page }
        // How things work, the past, and definitions do not change from day to day.
        if has(#"^(?:how (?:do|does|did|is .* made|to)|why (?:do|does|did|is|are) (?!it )|define|what (?:is|are) (?:a|an)\b|what (?:causes|does .* mean)|explain|who (?:was|wrote|invented|discovered)|when (?:was|did))"#),
           !has(#"\b(?:today|right now|currently|tonight|this (?:week|morning|afternoon|evening|weekend)|latest)\b"#) { return .ordinary }
        let live = [
            #"\b(?:weather|forecast|do i need (?:an umbrella|a jacket|a coat))\b"#, #"\b(?:temperature|how (?:hot|cold|warm)) (?:is it|will it|in|outside|today|right now|tomorrow)\b|\bwhat(?:'s| is) the temperature(?:$| (?:in|outside|today|right))"#,
            #"\b(?:is it|will it|is it going to|gonna) (?:rain|snow|be (?:sunny|cold|hot|warm|windy))\b|\b(?:raining|snowing) (?:in|today|outside|right now)\b"#,
            #"\b(?:stocks?|shares?) (?:price|at|worth|doing|trading)\b|\b(?:how(?:'s| is| are)|what(?:'s| is)) (?:the )?[\w&.' ]{2,30} (?:stock|shares)\b|\b(?:stock|share) price\b|\bprice of\b|\bhow much (?:is|does) (?:a |an |the )?(?:bitcoin|ethereum|gold|gas|\w+ (?:stock|share|ticket)s?)\b|\bexchange rate\b|\btrading at\b"#,
            #"\b(?:the |what(?:'s| is) the )?score (?:of|in|for)\b|\bwho (?:won|is winning|'s winning|plays|is playing)\b|\b(?:game|match) (?:tonight|today|score)\b|\bstandings\b"#,
            #"\b(?:latest|breaking|today's|recent|current) (?:news|headlines?|events?|update|version|price|score)\b|\bin the news\b|\bthe news\b"#,
            #"\b(?:current|currently the|new) (?:president|prime minister|ceo|mayor|governor|champion|king|pope|world record)\b|\bwho(?:'s| is) the (?:president|prime minister|ceo|mayor|governor)\b"#,
            #"\b(?:open|closed) (?:right now|now|today)\b|\bwhat time (?:does|do|is) .+ (?:open|close|start|play|game|on)\b|\bhours (?:of|for)\b|\btraffic\b|\bflight status\b|\bshowtimes?\b"#,
            #"\bwhat time is it in\b|\btime in [a-z]+$"#, #"\b(?:right now|tonight|this weekend)\b"#, #"\b(?:when does|when is) .+ (?:come out|release|released|on sale|next)\b|\brelease date\b"#]
        return live.contains(where: has) ? .live : .ordinary
    }

    /// "How long until 5 pm" and "what time will it be in 3 hours": both models got these wrong.
    static func clockMath(_ text: String, now: Date) -> String? {
        if let r = text.range(of: #"^(?:how (?:long|much time|many (?:hours|minutes))(?: (?:is|are) (?:it|there|left))?|how much longer) (?:until|till|til|to|before) "#, options: .regularExpression),
           let when = When.find(in: "at " + text[r.upperBound...].replacingOccurrences(of: #"^at "#, with: "", options: .regularExpression), now: now), when.hasTime,
           when.rest.range(of: #"^(?:at)?$"#, options: .regularExpression) != nil {
            let minutes = Int((when.date.timeIntervalSince(now) / 60).rounded(.up)), h = minutes / 60, m = minutes % 60
            guard minutes > 0, h < 48 else { return nil }
            let parts = [h > 0 ? "\(h) hour\(h == 1 ? "" : "s")" : nil, m > 0 ? "\(m) minute\(m == 1 ? "" : "s")" : nil].compactMap { $0 }
            return parts.joined(separator: " and ") + "."
        }
        if let r = text.range(of: #"^what time (?:will|would) it be in "#, options: .regularExpression), let d = When.duration(String(text[r.upperBound...])), d.seconds < 172_800,
           text[r.upperBound...].distance(from: text[r.upperBound...].startIndex, to: text.endIndex) > 0, d.range.upperBound == String(text[r.upperBound...]).endIndex {
            let then = now.addingTimeInterval(Double(d.seconds)), tomorrow = !Calendar.current.isDate(then, inSameDayAs: now)
            return "\(then.formatted(date: .omitted, time: .shortened))\(tomorrow ? " on \(then.formatted(.dateTime.weekday(.wide)))" : "")."
        }
        return nil
    }

    /// "How many days until Christmas" or "until March 3rd".
    static func daysUntil(_ text: String, now: Date = Date()) -> String? {
        guard let lead = text.range(of: #"^how (?:many days|long) (?:(?:are (?:there )?|is it |left )+)?(?:until|till|til|to) "#, options: .regularExpression) else { return nil }
        let name = String(text[lead.upperBound...])
        if let target = Holidays.next(name, after: now) {
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: target).day ?? 0
            return days == 0 ? "That's today." : "\(days) day\(days == 1 ? "" : "s"), on \(target.formatted(.dateTime.weekday(.wide).month(.wide).day()))."
        }
        let parts = name.replacingOccurrences(of: #"(?<=\d)(?:st|nd|rd|th)$"#, with: "", options: .regularExpression).split(separator: " ")
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        guard parts.count == 2, let month = months.firstIndex(of: String(parts[0])), let day = Int(parts[1]), (1...31).contains(day) else { return nil }
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        let date = DateComponents(month: month + 1, day: day)
        guard let target = calendar.dateComponents([.month, .day], from: today) == date ? today
                : calendar.nextDate(after: today, matching: date, matchingPolicy: .strict),
              let days = calendar.dateComponents([.day], from: today, to: target).day else { return nil }
        let when = target.formatted(.dateTime.weekday(.wide).month(.wide).day())
        return days == 0 ? "That's today." : "\(days) day\(days == 1 ? "" : "s"), on \(when)."
    }

    /// "What are the definitions I need, based on my screen?": the screen is named after the question.
    static func aboutScreen(_ utterance: String) -> Bool {
        utterance.replacingOccurrences(of: #"(?i)^(?:(?:ok|okay|hey|so|and|now|well|um|uh|please|(?:can|could|would) you|tell me)[,.]?\s+)+"#, with: "", options: .regularExpression)
            .range(of: #"(?i)^(?!how (?:do|can|to)\b)(?:what|which|who|where|when|why|how|is|are|does|do|define|explain|summari[sz]e|list|give|help|read|describe|answer|solve)\b.*\b(?:(?:based on|according to|from|on|in|using|off(?: of)?) (?:my|this) (?:screen|page|pdf|document|article|site|website|guide|slide|slides|assignment)|(?:based on|according to|from|on) the (?:screen|page|pdf|document|article|guide))\b"#, options: .regularExpression) != nil
    }

    /// A summary of all of it, including what has not been scrolled to.
    static func wantsWholePage(_ utterance: String) -> Bool {
        func has(_ pattern: String) -> Bool { utterance.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        return !has(#"\b(?:screen|messages|texts|emails|dms)\b"#)
            && has(#"\b(?:summar\w*|tl;?dr|gist|main (?:points?|ideas?)|takeaways?|key points?|(?:whole|entire|full|rest of (?:the|this)) (?:page|article|thing|site|website|document|post|pdf)|all of (?:this|the) (?:page|article|document)|(?:page|article|site|website|document|pdf) about)\b"#)
    }

    /// Asks for things on screen to be defined or worked out: a longer answer, partly from what the model knows.
    static func wantsDetail(_ utterance: String) -> Bool {
        utterance.range(of: #"(?i)\b(?:define|definitions?|explain|meaning|mean|solve|answers?)\b"#, options: .regularExpression) != nil
    }

    /// A screen question a picture answers better than the window's text.
    static func wantsPicture(_ utterance: String) -> Bool {
        utterance.range(of: #"(?i)\b(?:screen|see|look|looking|picture|image|photo|chart|graph|diagram|video|map|meme|colou?r)\b"#,
                         options: .regularExpression) != nil
    }

    /// What to type into a search engine.
    static func searchWords(_ utterance: String) -> String {
        let trimmed = utterance.trimmingCharacters(in: CharacterSet(charactersIn: " .?!\n"))
        let cut = trimmed.replacingOccurrences(
            of: #"(?i)^(?:(?:ok|okay|hey|so|and|now|well|um|uh|please)[,.]?\s+)*(?:(?:can|could|would) you (?:please )?(?:tell me |look up |find out )?|tell me |do you know |i want to know )?"#,
            with: "", options: .regularExpression)
        return cut.isEmpty ? trimmed : cut
    }
}
