import Foundation

/// Requests that are neither a question nor a screen command: Siri's own specialties,
/// and the things Capsay remembers for you.
enum AssistantRequest: Equatable {
    /// Handed to Siri with these words.
    case siri(String)
    case runRoutine(String)
    case newRoutine(String, [String])
    case remember(String), forget(String), recall

    var isSiri: Bool { if case .siri = self { return true } else { return false } }

    private static let number = #"(?:\d+(?:\.\d+)?|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty|forty[- ]five|fifty|sixty|ninety|half an?)"#

    /// Things Siri does and Capsay does not. Apps, volume, music, dark mode, texts and the
    /// weather stay in Capsay, where they already work.
    private static let siri: [String] = [
        // Timers and alarms
        #"^(?:set|start|make|create|give me|put on|begin|add)\b.*\b(?:timer|alarm)\b"#, #"^(?:a |an |\#(number))[\w -]*\btimer\b"#, #"^(?:timer|alarm) for\b"#, #"^wake me up\b"#,
        #"^(?:cancel|stop|pause|resume|clear|delete|turn off|snooze|check) (?:the |my |all |all my )*(?:\w+ )?(?:timers?|alarms?)\b"#, #"^how (?:much time|long)(?: is)? (?:left|remaining)\b"#,
        // Reminders and calendar
        #"^(?:set |make |create |add )?(?:a )?remind(?:er)?\b"#, #"^(?:what are|what's|list|show|read)(?: me)? (?:on )?(?:my |the )(?:reminders|to-?do(?:s| list)?|tasks|grocery list|shopping list)\b"#,
        #"^add .+ to (?:my |the )(?:\w+ )?(?:list|reminders|calendar)$"#, #"^(?:what|when)(?:'s| is)? (?:is )?(?:on )?my (?:next |calendar|schedule|agenda|day\b)"#, #"^(?:what|how) (?:does|is|'s) my (?:day|week|schedule|calendar)\b"#,
        #"^what's (?:my day|my week|on my (?:calendar|schedule))\b"#, #"^(?:am i (?:free|busy)|do i have (?:any |an |a )?(?:meetings?|events?|classes|class|plans|appointments?|anything (?:on|today|tomorrow|this)))\b"#,
        #"^(?:schedule|book|set up|add|create|move|reschedule|cancel) (?:an? |the |my )?(?:new )?(?:\w+ )?(?:meeting|event|appointment|calendar event)\b"#, #"^what do i have (?:today|tomorrow|this|on|next|planned)\b"#,
        // Calls
        #"^(?:call|dial|phone|facetime|ring) (?!it\b|this\b|that\b|me a\b|the function\b)\w+"#, #"^(?:hang up|end the call|answer the (?:call|phone))\b"#,
        // Home
        #"^(?:turn|switch) (?:on|off) (?:the |my |all the |all )*(?:\w+ ){0,3}(?:lights?|lamps?|fan|heater|heat|ac|a\.c\.|air conditioning|plug|outlet|tv)\b"#, #"^(?:dim|brighten) (?:the |my )"#, #"^set (?:the |my )?(?:\w+ )?(?:thermostat|heat|temperature|lights?)\b"#,
        #"^(?:lock|unlock|open|close) (?:the |my )(?:\w+ )?(?:door|garage|gate|blinds|curtains|shades)\b"#, #"^is (?:the |my )(?:\w+ )?(?:door|garage|gate) (?:locked|open|closed|unlocked)\b"#,
        // Mac settings Capsay has no control for
        #"^(?:turn|switch) (?:on|off) (?:the |my )?(?:wi-?fi|bluetooth|do not disturb|focus|night shift|airplane mode|low power mode|true tone|airdrop|voiceover)\b"#, #"^(?:enable|disable) (?:wi-?fi|bluetooth|do not disturb|focus|night shift|low power mode|airdrop)\b"#,
        #"^(?:(?:turn|set|make|raise|lower|increase|decrease) (?:up |down )?(?:the |my )?)?(?:screen )?brightness\b"#, #"^(?:turn|make) (?:the |my )?screen (?:brighter|dimmer|up|down)\b"#, #"^(?:how much|what's my|what is my|check my) (?:battery|storage|disk space)\b"#, #"^how (?:much|full is)(?: my)? (?:battery|storage)\b"#,
        // Mail, files, devices, places
        #"^(?:do i have |have i got |are there |any |check |check for |read |show (?:me )?)(?:any |my |the )?(?:new |unread |recent )?(?:e-?mails?|mail|inbox|voicemails?)\b"#, #"^(?:find|locate|ping|where(?:'s| is)) my (?:phone|iphone|ipad|watch|airpods|mac|keys|wallet|friends?)\b"#,
        #"^(?:find|locate|look for|search for|show me) (?:my |the )?(?:\w+ ){1,5}(?:files?|documents?|pdfs?|spreadsheets?|presentations?|folders?|photos?)(?: (?:on|in) my (?:mac|computer|documents|desktop|downloads))?$"#, #"^find (?:the )?files?\b"#,
        #"^(?:get |give me )?directions (?:to|from)\b"#, #"^(?:navigate|drive|how do i get) to\b"#, #"^how (?:far|long) (?:is it )?(?:to (?:drive|walk)|from here)\b"#,
        // Shortcuts, and asking for Siri by name
        #"^(?:run|start|use) (?:the |my )?(?:shortcut\b|.+ shortcut$)"#, #"^(?:ask|tell) siri\b"#, #"^(?:hey )?siri\b"#, #"^flip a coin\b"#, #"^roll (?:a |the )?(?:die|dice)\b"#]

    static func parse(_ utterance: String, routines: [String] = []) -> AssistantRequest? {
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

        let bare = lower.replacingOccurrences(of: #"^(?:run|start|begin|activate|turn on|do|launch|go into|enter|switch to)\s+(?:the |my )?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+routine$"#, with: "", options: .regularExpression)
        if let name = routines.first(where: { !key($0).isEmpty && (key($0) == key(bare) || key($0) == key(lower)) }) { return .runRoutine(name) }
        if let g = match(#"(?:when i say|make a routine called|create a routine called|new routine called|make a routine named) (.{2,30}?)(?:,| that| which|:| you should| then)\s+(?:does |will |should )?(.+)"#) {
            let steps = g[2].components(separatedBy: CharacterSet(charactersIn: ",;")).flatMap { $0.components(separatedBy: " then ") }.flatMap(splitAnd)
                .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^(?i)(?:and|then)\s+"#, with: "", options: .regularExpression) }.filter { !$0.isEmpty }
            return .newRoutine(g[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"“”")), Array(steps.prefix(8)))
        }

        if let g = match(#"(?:remember|keep in mind|don't forget)(?: that|:|,)? (.{3,200})"#), !lower.hasPrefix("remember to "), !lower.hasPrefix("don't forget to "),
           lower.range(of: #"^remember (?:when|how|what|who|where|the time)\b"#, options: .regularExpression) == nil { return .remember(g[1]) }
        if match(#"(?:what do you (?:remember|know) about me|what (?:do|have) you remember(?:ed)?|what's in your memory|show (?:me )?your memory|what did i (?:tell|ask) you to remember)"#) != nil { return .recall }
        if let g = match(#"forget (?:that |about |what i said about )?(.{2,200})"#), !["it", "that", "about it", "this"].contains(g[1].lowercased()) { return .forget(g[1]) }

        guard siri.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) else { return nil }
        let words = text.replacingOccurrences(of: #"^(?i)(?:ask|tell) siri (?:to |for )?|^(?:hey )?siri[, ]*"#, with: "", options: .regularExpression)
        return words.isEmpty ? nil : .siri(words.prefix(1).uppercased() + words.dropFirst())
    }

    private static func splitAnd(_ s: String) -> [String] {
        s.replacingOccurrences(of: #"(?i)\s+and\s+(?=(?:open|quit|play|pause|set|turn|put|go|search|mute|start|run|type|click|tile|close|text)\b)"#, with: "\u{1}", options: .regularExpression).components(separatedBy: "\u{1}")
    }

    static func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
}
