import Foundation

/// Decides, from the words alone, whether something is a request to do something on the Mac.
///
/// It leans towards yes. Calling a question a command only means the larger model answers it;
/// calling a command a question would send it to a model that cannot act but says it did.
enum CommandRouter {
    private static let lead = #"^(?:(?:ok|okay|hey|now|so|and|then|please|alright|just|also|um|uh|actually|capsay)[,.]?\s+)*"#
    private static let filler = #"(?:(?:please|maybe|just|possibly|kindly|quickly|also|now|perhaps|then)\s+)*"#
    private static let ask = #"(?:(?:can|could|would|will)\s+you\s+|i\s+(?:want|need)\s+(?:you\s+)?to\s+|i(?:'d|\s+would)\s+like\s+(?:you\s+)?to\s+|go\s+ahead\s+and\s+|let's\s+|try\s+to\s+)?"#
    private static let verbs = [
        "open", "launch", "start", "run", "fire up", "bring up", "pull up", "load", "switch", "go", "take me", "navigate", "visit", "quit", "close", "exit", "kill",
        "click", "tap", "press", "hit", "select", "choose", "check", "uncheck", "tick", "type", "write", "enter", "fill", "insert", "paste", "copy", "cut", "undo", "redo", "save",
        "search", "google", "look up", "find", "play", "pause", "unpause", "resume", "stop", "shuffle", "skip", "next", "previous", "mute", "unmute", "silence",
        "volume", "turn", "set", "make", "raise", "lower", "increase", "decrease", "quieter", "louder", "dim", "dark mode", "light mode", "toggle", "enable", "disable",
        "put", "move", "snap", "tile", "resize", "minimize", "maximize", "hide", "scroll", "refresh", "reload", "reopen", "new tab", "new window", "back", "forward",
        "text", "message", "send", "reply", "call", "email", "tell", "ask", "let", "remind", "reminder", "note", "take", "add", "create", "schedule",
        "delete", "remove", "empty", "clear", "trash", "download", "upload", "share", "submit", "log", "sign", "focus", "screenshot", "use", "do it", "do that", "try again", "again"]
    /// Starts like a command but is talk: "tell me a joke", "write a poem", "find the area of a circle".
    private static let talk = [
        #"^(?:tell|give|teach|show|ask)\s+me\b"#, #"^(?:let\s+me|let's\s+(?:talk|discuss|say|chat))\b"#,
        #"^(?:write|make|create|give)\s+(?:me\s+)?(?:up\s+)?(?:a|an|some|the|another|two|three)\s+(?:\w+\s+){0,3}(?:poem|joke|story|haiku|song|limerick|essay|list|summary|sentence|paragraph|function|script|code|program|email|letter|riddle|rhyme|recipe|plan)\b"#,
        #"^(?:find|set)\s+(?:the\s+)?(?:area|sum|value|derivative|square root|average|difference)\b"#]
    private static let speaking = #"^(?:explain|describe|summari[sz]e|translate|help|define|list|name|compare|recommend|suggest|give|tell|teach|answer|repeat|say|spell|clarify|elaborate|think|believe|imagine|guess|know|understand|hear|see|remember|talk|speak|recite|count|calculate|convert|solve|compute|be|explain|rephrase|paraphrase|simplify|proofread|brainstorm|come up with|walk me)\b"#
    /// About something Capsay did, which only the action model's history knows.
    private static let about = #"^(?:did|have|were|are)\s+(?:you|it|that)\s+(?:do|done|doing|send|sent|open|opened|finish|finished|work|type|typed|click|clicked|quit|able)\b|^(?:did|has)\s+(?:it|that)\s+(?:work|go|send)"#

    /// "Did you do it?" - answered from the record, never by a model.
    static func asksWhatHappened(_ utterance: String) -> Bool {
        matches(utterance.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines), about)
    }

    static func isCommand(_ utterance: String) -> Bool {
        let text = utterance.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if matches(text, about) { return true }
        let body = text.replacingOccurrences(of: lead + ask + filler, with: "", options: .regularExpression)
        if talk.contains(where: { matches(body, $0) }) { return false }
        // "Could you ..." is a request to act unless what follows is plainly talking.
        if matches(text, lead + #"(?:can|could|would|will)\s+you\b"#), !matches(body, speaking) { return true }
        return matches(body, "^(?:" + verbs.map(NSRegularExpression.escapedPattern).joined(separator: "|") + #")\b"#)
    }

    /// Asks to send something other than words, which has no tool.
    static func sendsFile(_ utterance: String) -> Bool {
        matches(utterance.lowercased(), #"\b(?:send|text|message|share|email|forward)\b.*\b(?:screenshots?|photos?|pictures?|pics?|images?|files?|videos?|documents?|pdfs?|attachments?)\b"#)
            && !matches(utterance.lowercased(), #"^\W*(?:what|how|why|when|who|where|is|are|do|does)\b|\b(?:saying|says|that says)\b"#)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Everyday one-step commands that need no model: instant, and exactly what was said.
enum QuickCommand {
    static func parse(_ utterance: String, appExists: (String) -> Bool) -> MacAction? {
        // "Go back", "hit the back arrow on the top left": the browser's (and Finder's) own shortcut.
        if utterance.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(?:(?:yes|yeah|no|ok|okay|like|just|please|now|and|can you|could you)[, ]+)*(?:go back(?: (?:a|one) page)?|(?:hit|click|press|tap) (?:the )?back (?:arrow|button)|(?:hit|press) back)(?:[,.]? (?:the arrow )?(?:at|on|in) (?:the |my )?(?:top left(?: corner)?|screen|browser|top))?[.!]?$"#, options: .regularExpression) != nil, let back = Shortcut(["cmd", "["]) { return .shortcut(back) }
        if utterance.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(?:(?:yes|yeah|no|ok|okay|like|just|please|now|and|can you|could you)[, ]+)*(?:go forward(?: (?:a|one) page)?|(?:hit|click|press|tap) (?:the )?forward (?:arrow|button)|(?:hit|press) forward)(?:[,.]? (?:the arrow )?(?:at|on|in) (?:the |my )?(?:top left(?: corner)?|screen|browser|top))?[.!]?$"#, options: .regularExpression) != nil, let forward = Shortcut(["cmd", "]"]) { return .shortcut(forward) }
        // "Closed tab", "close the tap": still the tab. Left to the model, it asks to quit the browser.
        if utterance.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(?:(?:ok|okay|now|please|and|can you|could you)[, ]+)*(?:close[ds]?|clothes|exit|x out(?: of)?) (?:(?:this|the|that|my) )?(?:current )?(?:tab|tap|tabs)(?: please)?[.!]?$"#, options: .regularExpression) != nil,
           let close = Shortcut(["cmd", "w"]) { return .shortcut(close) }
        if let direct = MacAction.direct(utterance) { return direct }
        if let listed = PhraseBook.match(utterance) { return listed }
        var text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[.!]+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?i)(?:(?:ok|okay|now|please|hey)[,]?\s+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?:,?\s+(?:please|for me|real quick))+\??$"#, with: "", options: .regularExpression)
        if let range = text.range(of: #"^(?i)(?:can|could|would|will) you (?:please )?"#, options: .regularExpression) {
            text.removeSubrange(range)
            if text.hasSuffix("?") { text.removeLast() }
        }
        // "Go to YouTube on Opera GX": the page opens in the browser either way.
        // A click keeps it: the browser has to come forward before anything can be clicked.
        if text.range(of: #"(?i)^(?:please\s+)?(?:click|tap|press|select|choose)\b"#, options: .regularExpression) == nil {
            text = text.replacingOccurrences(of: #"(?i)\s+(?:on|in|using)\s+(?:opera(?: gx)?|safari|(?:google )?chrome|firefox|arc|edge|(?:the|my) browser)$"#, with: "", options: .regularExpression)
        }
        let lower = text.lowercased()
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
        if let n = capture(#"^(?:(?:set|turn|put)\s+)?(?:the\s+|my\s+)?volume\s+(?:up\s+|down\s+)?(?:to\s+|at\s+)?(\d{1,3})\s*(?:%|percent)?$"#),
           let value = Int(n), value <= 100 { return .system(.volume(value)) }
        let phrases: [String: MacAction] = [
            "mute": .system(.mute(true)), "mute my mac": .system(.mute(true)), "mute the sound": .system(.mute(true)), "unmute": .system(.mute(false)),
            "unmute my mac": .system(.mute(false)), "volume up": .system(.volumeStep(12)), "turn it up": .system(.volumeStep(12)), "volume down": .system(.volumeStep(-12)),
            "turn it down": .system(.volumeStep(-12)), "turn the volume up": .system(.volumeStep(12)), "turn the volume down": .system(.volumeStep(-12)),
            "pause": .system(.pause), "unpause": .system(.play), "unpause the music": .system(.play), "unpause it": .system(.play), "resume": .system(.play), "pause it": .system(.pause),
            "pause the video": .system(.pauseVideo), "pause video": .system(.pauseVideo), "stop the video": .system(.pauseVideo), "unpause the video": .system(.playVideo),
            "unpause video": .system(.playVideo), "resume the video": .system(.playVideo), "resume video": .system(.playVideo), "play the video": .system(.playVideo), "play video": .system(.playVideo), "continue the video": .system(.playVideo),
            "pause the music": .system(.pause), "pause music": .system(.pause), "play music": .system(.play), "resume the music": .system(.play),
            "skip": .system(.next), "skip this song": .system(.next), "skip the song": .system(.next), "next song": .system(.next), "next track": .system(.next),
            "previous song": .system(.previous), "previous track": .system(.previous), "dark mode": .system(.darkMode(true)), "turn on dark mode": .system(.darkMode(true)),
            "dark mode on": .system(.darkMode(true)), "turn off dark mode": .system(.darkMode(false)), "light mode": .system(.darkMode(false)),
            "switch to light mode": .system(.darkMode(false)), "switch to dark mode": .system(.darkMode(true)), "tile left": .system(.tileLeft), "tile right": .system(.tileRight),
            "put this on the left": .system(.tileLeft), "put this on the right": .system(.tileRight), "put this window on the left": .system(.tileLeft), "put this window on the right": .system(.tileRight)]
        if let action = phrases[lower] { return action }
        // "Pause the YouTube video", "stop YouTube", "resume this video on YouTube".
        let video = #"(?:(?:the|this|that|my) )?(?:youtube(?: video)?|video(?: (?:on|in) youtube)?)"#
        if lower.range(of: "^(?:pause|stop) \(video)$", options: .regularExpression) != nil { return .system(.pauseVideo) }
        if lower.range(of: "^(?:play|resume|unpause|continue) \(video)$", options: .regularExpression) != nil { return .system(.playVideo) }
        let keys: [String: [String]] = [
            "new tab": ["cmd", "t"], "open a new tab": ["cmd", "t"], "open new tab": ["cmd", "t"], "close this tab": ["cmd", "w"], "close the tab": ["cmd", "w"], "close tab": ["cmd", "w"],
            "reopen the last tab": ["cmd", "shift", "t"], "reopen that tab": ["cmd", "shift", "t"], "new window": ["cmd", "n"], "open a new window": ["cmd", "n"],
            "press escape": ["escape"], "press enter": ["enter"], "hit enter": ["enter"], "press return": ["enter"], "refresh": ["cmd", "r"], "refresh the page": ["cmd", "r"],
            "reload the page": ["cmd", "r"], "undo": ["cmd", "z"], "undo that": ["cmd", "z"], "copy this": ["cmd", "c"], "copy that": ["cmd", "c"], "paste": ["cmd", "v"],
            "paste it": ["cmd", "v"], "save": ["cmd", "s"], "save this": ["cmd", "s"], "close this down": ["cmd", "w"], "close it down": ["cmd", "w"], "close down": ["cmd", "w"],
            "closest down": ["cmd", "w"], "close this": ["cmd", "w"], "close it": ["cmd", "w"], "close that": ["cmd", "w"], "close this window": ["cmd", "w"],
            "close the window": ["cmd", "w"], "close window": ["cmd", "w"], "close this page": ["cmd", "w"], "close the page": ["cmd", "w"], "scroll down": ["pagedown"], "scroll up": ["pageup"], "next tab": ["ctrl", "tab"]]
        if let k = keys[lower], let shortcut = Shortcut(k) { return .shortcut(shortcut) }
        // "Go to my first tab" (often heard as "step" or "tap"): Command-1 to 8, the last is Command-9.
        if let which = capture(#"^(?:go (?:back )?to|switch to|open)\s+(?:my|the)\s+(first|second|third|fourth|fifth|sixth|seventh|eighth|last|1st|2nd|3rd|4th|5th|6th|7th|8th)\s+(?:tab|step|tap|tabs)$"#) {
            let order = ["first": "1", "1st": "1", "second": "2", "2nd": "2", "third": "3", "3rd": "3", "fourth": "4", "4th": "4", "fifth": "5", "5th": "5",
                         "sixth": "6", "6th": "6", "seventh": "7", "7th": "7", "eighth": "8", "8th": "8", "last": "9"]
            if let n = order[which.lowercased()], let shortcut = Shortcut(["cmd", n]) { return .shortcut(shortcut) }
        }
        if let host = capture(#"^(?:go to|open|visit|pull up)\s+((?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/\S*)?)$"#) {
            return try? MacAction.browse(url: host.lowercased(), query: nil, site: nil)
        }
        if let query = capture(#"^search(?: up)?\s+(.{2,120}?)\s+on youtube$"#), !hasSecondStep(query) { return try? MacAction.browse(url: nil, query: MacAction.unquote(query), site: "youtube") }
        if let words = capture(#"^(?:(?:make|take|create|add|write)(?: me)? a (?:quick )?note(?:(?: saying| that says| that|:)|(?= ))|note to self[,:]?|(?:jot|write|note) down(?: that|:)?|jot(?: that|:)?)\s+(.{2,500})$"#),
           // "Write down this address": what is meant is on the screen, not in the words.
           words.range(of: #"(?i)^(?:in|on|to|for|about|called|named)\b|\b(?:this|these|those|on (?:the|my) screen)\b"#, options: .regularExpression) == nil { return .system(.note(words)) }
        if let query = capture(#"^search up\s+(.{2,120})$"#), !hasSecondStep(query) { return try? MacAction.browse(url: nil, query: MacAction.unquote(query), site: "google") }
        for site in ["youtube", "google"] {
            if let query = capture("^(?:open|go to)\\s+\(site)\\s+and\\s+(?:then\\s+)?search(?:\\s+up)?(?:\\s+for)?\\s+(.{2,120})$"), !hasSecondStep(query) {
                return try? MacAction.browse(url: nil, query: MacAction.unquote(query), site: site)
            }
        }
        if lower == "open my email" || lower == "check my email" { return .openApp("Mail") }
        if let query = capture(#"^search youtube for\s+(.{2,120})$"#), !hasSecondStep(query) { return try? MacAction.browse(url: nil, query: MacAction.unquote(query), site: "youtube") }
        if let query = capture(#"^(?:google|search google for|search for)\s+(.{2,120})$"#), !hasSecondStep(query), !["this", "that", "it", "these", "them"].contains(query.lowercased()) { return try? MacAction.browse(url: nil, query: MacAction.unquote(query), site: "google") }
        if let sent = tells(text) ?? opensChat(text) { return sent }
        if let app = capture(#"^(?:open up|open|launch|start|switch(?: back)? to|go (?:back )?to|bring up|pull up)\s+(?:(?:the|my)\s+)?(.{2,40}?)(?:\s+app)?$"#), !hasSecondStep(app),
           appExists(app) || ActionExecutor.folder(app) != nil || ActionExecutor.sites[app.lowercased().filter { $0.isLetter || $0.isNumber }] != nil { return .openApp(AppFinder.correctedName(app) ?? app) }
        if let app = capture(#"^(?:quit|exit|close|shut down)\s+(?:out of\s+)?(?:the\s+)?(.{2,40}?)(?:\s+app)?$"#), !hasSecondStep(app),
           app.range(of: #"(?i)^(?:this|that|it|tab|window|page|everything|all)\b"#, options: .regularExpression) == nil, appExists(app) {
            return .system(.quit(AppFinder.correctedName(app) ?? app))
        }
        // One click needs no model: some (Gemma E4B) ask "which one?" instead of passing the name on.
        if lower.range(of: #"^select (?:all|everything)(?: (?:the )?text)?$"#, options: .regularExpression) != nil, let all = Shortcut(["cmd", "a"]) {
            return .shortcut(all)
        }
        if let label = capture(#"^(?:click|tap|select)\s+(?:on\s+)?(?:the\s+)?(.{2,60}?)(?:\s+(?:button|link|tab))?$"#), !hasSecondStep(label) {
            return .click(MacAction.unquote(label))
        }
        return nil
    }

    /// "Search X on YouTube and click the first video": both steps, so the second is never dropped.
    static func searchThenClick(_ utterance: String) -> [MacAction]? {
        let pattern = #"^(?i)(?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)*(?:search(?: up)?|look up)\s+(?:(youtube)\s+for\s+(.{2,120}?)|(?:for\s+)?(.{2,120}?)\s+on\s+(youtube))[,]?\s+(?:and\s+(?:then\s+)?|then\s+)(?:click|play|open|watch|select|tap)(?:\s+on)?\s+(?:the\s+)?((?:first|second|third|fourth|fifth|top|last)\s+(?:video|one|result)|(?:a|any)\s+video)[.!?]?$"#
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: utterance, range: NSRange(utterance.startIndex..., in: utterance)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: utterance).map { String(utterance[$0]) } }
        guard let query = group(2) ?? group(3), var item = group(5)?.lowercased(),
              let search = try? MacAction.browse(url: nil, query: query, site: "youtube") else { return nil }
        item = item.replacingOccurrences(of: #"\s(?:one|result)$"#, with: " video", options: .regularExpression)
        return [search, .click(item)]
    }

    /// "Tell Mom I'll be home by six", "let my sister know I'm late": a text. Speed once made it a reminder.
    static func tells(_ text: String) -> MacAction? {
        let who = #"((?:my )?(?:mom|mum|dad|mother|father|brother|sister|wife|husband|boss|roommate|girlfriend|boyfriend|son|daughter|aunt|uncle|grandma|grandpa)|(?-i:[A-Z])[\w'-]+(?: (?-i:[A-Z])[\w'-]+)?)"#
        for pattern in ["(?i)^let \(who) know (?:that )?(.{2,300})$", "(?i)^tell \(who) (?:that )?((?:i|i'm|i'll|i've|i'd|we|we're|we'll|it's|it|the|my|happy|good|thanks|thank|yes|no|not|don't|he|she|they)\\b.{1,300})$"] {
            guard let regex = try? NSRegularExpression(pattern: pattern), let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let to = Range(m.range(at: 1), in: text), let words = Range(m.range(at: 2), in: text) else { continue }
            guard !["siri", "claude", "capsay", "chatgpt", "alexa", "gemini", "me", "us"].contains(text[to].lowercased()), !hasSecondStep(String(text[words])) else { return nil }
            let said = String(text[words])
            return .message(to: String(text[to]), text: said.prefix(1).uppercased() + said.dropFirst())
        }
        return nil
    }

    /// "Open my messages with Sam", "pull up Sam's texts": that person's conversation, with nothing written in it.
    /// Both models went looking for a file, a web page, or only got as far as the app.
    static func opensChat(_ text: String) -> MacAction? {
        for pattern in [#"^(?i)(?:open(?: up)?|show(?: me)?|pull up|bring up|go (?:back )?to|take me to|let me see|see|view|find|switch to) (?:me )?(?:my |the |our )?(?:last |latest |recent )?(?:text |i)?(?:messages?|texts?|chats?|convo|conversation|thread|text thread|message thread) (?:with|from|to) ((?!(?:my |the )?(?:today|yesterday|last|this|that|work|class|school|group|everyone|people|him|her|them|siri|claude|capsay|chatgpt|gemini|copilot|ai)\b)[\p{L}][\p{L}'’.-]*(?: (?!(?:and|on|in|about|from|then|at|or|please|app)\b)[\p{L}][\p{L}'’.-]*){0,2})$"#, #"^(?i)(?:open(?: up)?|show(?: me)?|pull up|bring up|go (?:back )?to|take me to|let me see|see|view|find|switch to) (?:up )?(?!(?:my|the|our) (?:text |i)?(?:messages?|texts?|chats?|convo|conversation|thread|text thread|message thread)$)((?!(?:my |the )?(?:today|yesterday|last|this|that|work|class|school|group|everyone|people|him|her|them|siri|claude|capsay|chatgpt|gemini|copilot|ai)\b)[\p{L}][\p{L}'’.-]*(?: (?!(?:and|on|in|about|from|then|at|or|please|app)\b)[\p{L}][\p{L}'’.-]*){0,2})['’]s? (?:text |i)?(?:messages?|texts?|chats?|convo|conversation|thread|text thread|message thread)$"#] {
            if let m = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let who = Range(m.range(at: 1), in: text) {
                return .message(to: String(text[who]), text: "")
            }
        }
        return nil
    }

    /// "Put Safari on the left and Notes on the right": each window is brought forward and then moved.
    static func sideBySide(_ utterance: String, appExists: (String) -> Bool) -> [MacAction]? {
        let text = utterance.replacingOccurrences(of: #"^(?i)(?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)+|(?i)[,]?\s*(?:please)?[.!?]*$"#, with: "", options: .regularExpression)
        let app = #"(?:the |my )?(.{2,30}?)(?: window)?"#, on = #" (?:on|to|at) the "#
        func groups(_ pattern: String) -> [String]? {
            guard let r = try? NSRegularExpression(pattern: "(?i)^(?:(?:put|move|place|have|snap|tile|open|show|split(?: the)? screen(?: with| between)?) )?" + pattern + "$"),
                  let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: text).map { String(text[$0]) } }
        }
        let between = #"(?:,| and|, and)(?: put| move)? "#, side = "(left|right)(?: side)?(?: of (?:the|my) screen)?"
        var pair: (left: String, right: String)?
        if let g = groups(app + on + side + between + app + on + side), g.count == 4, g[1].lowercased() != g[3].lowercased() {
            pair = g[1].lowercased() == "left" ? (g[0], g[2]) : (g[2], g[0])
        } else if let g = groups(app + " and " + app + " (?:side by side|next to each other)"), g.count == 2 { pair = (g[0], g[1]) }
        guard let pair, appExists(pair.left), appExists(pair.right) else { return nil }
        return [.openApp(AppFinder.correctedName(pair.left) ?? pair.left), .system(.tileLeft), .openApp(AppFinder.correctedName(pair.right) ?? pair.right), .system(.tileRight)]
    }

    /// "Play a Minecraft video": search YouTube for it and click the first one.
    static func playVideo(_ utterance: String) -> [MacAction]? {
        if PhraseBook.tidy(utterance).range(of: #"^(?:play|watch|put on) (?:a|some|any) videos?$"#, options: .regularExpression) != nil {
            return playVideo("play a YouTube video")
        }
        let pattern = #"^(?i)(?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)*(?:play|watch|put on|show)(?:\s+me)?\s+(?:a|an|some|any)\s+(?:(.{2,80}?)\s+videos?|videos?\s+(?:about|of|on)\s+(.{2,80}?))(?:\s+on\s+youtube)?(?:\s+please)?[.!?]?$"#
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: utterance, range: NSRange(utterance.startIndex..., in: utterance)),
              let range = Range(m.range(at: 1), in: utterance) ?? Range(m.range(at: 2), in: utterance) else { return nil }
        // "Play a YouTube video": any one, not a search for the word.
        if utterance[range].lowercased() == "youtube", let home = try? MacAction.browse(url: "https://www.youtube.com", query: nil, site: nil) {
            return [home, .click("first video")]
        }
        guard let search = try? MacAction.browse(url: nil, query: String(utterance[range]), site: "youtube") else { return nil }
        return [search, .click("first video")]
    }

    /// "Watch Captain Sparklez Hunger Games on YouTube": that one, not just a page of results.
    static func watchOnYouTube(_ utterance: String) -> [MacAction]? {
        let pattern = #"^(?i)(?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)*(?:play|watch|put on)(?:\s+me)?\s+(?!(?:(?:a|the|this|that|my)\s+)?videos?\s+on\b|(?:it|this|that)\s+on\b)(.{2,100}?)\s+on\s+youtube(?:\s+please)?[.!?]?$"#
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: utterance, range: NSRange(utterance.startIndex..., in: utterance)),
              let range = Range(m.range(at: 1), in: utterance),
              let search = try? MacAction.browse(url: nil, query: String(utterance[range]), site: "youtube") else { return nil }
        return [search, .click("first video")]
    }

    private static func hasSecondStep(_ text: String) -> Bool {
        text.range(of: #"(?i)(,|\band\b|\bthen\b)\s*(then\s+)?(press|hit|click|tap|open|type|write|submit|send|go|search|close|select|make|play|quit|text|turn|delete|remove|copy|cut|paste|move|drag|save|rename|replace|scroll|read|tell|take|print|share|email|call|find|show)\b"#, options: .regularExpression) != nil
    }
}
