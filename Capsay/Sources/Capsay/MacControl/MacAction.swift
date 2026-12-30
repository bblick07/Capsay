import Foundation

/// One validated step. Anything the model says that does not fit exactly is rejected, never guessed at.
enum MacAction: Equatable, Sendable {
    case openApp(String)
    case browse(URL, label: String)
    case click(String)
    case type(String)
    case shortcut(Shortcut)
    case system(SystemCommand)
    /// Always confirmed before it is sent.
    case message(to: String, text: String)

    static let maxSteps = 3

    enum Failure: LocalizedError, Equatable {
        case notJSON, tooMany, unknown(String), invalid(String)
        var errorDescription: String? {
            switch self {
            case .notJSON: return "I couldn't turn that into an action."
            case .tooMany: return "That takes more than 3 steps. Try it in parts."
            case .unknown(let what): return "I can't do \"\(what)\"."
            case .invalid(let what): return what
            }
        }
    }

    /// True as soon as a reply can only be JSON, so it is not shown as text while streaming.
    static func looksLikeJSON(_ reply: String) -> Bool {
        guard let first = reply.first(where: { !$0.isWhitespace }) else { return false }
        return "{[`".contains(first)
    }

    static func parse(_ reply: String) throws -> [MacAction] {
        let objects = try objects(in: reply)
        let actions = try objects.flatMap(one)
        guard !actions.isEmpty else { throw Failure.notJSON }
        guard objects.count <= maxSteps else { throw Failure.tooMany }
        return actions
    }

    static func objects(in reply: String) throws -> [[String: Any]] {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: #"^```[a-zA-Z]*\s*|\s*```$"#, with: "", options: .regularExpression)
        }
        func decode(_ s: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(s.utf8)) }
        // The model sometimes lists objects without the surrounding brackets.
        let joined = "[" + text.replacingOccurrences(of: #"\}\s*,?\s*\{\s*"action""#, with: #"},{"action""#, options: .regularExpression) + "]"
        guard let root = decode(text) ?? decode(joined) else { throw Failure.notJSON }
        if let one = root as? [String: Any] { return [one] }
        guard let many = root as? [[String: Any]] else { throw Failure.notJSON }
        return many
    }

    private static func one(_ object: [String: Any]) throws -> [MacAction] {
        func string(_ key: String) -> String? {
            guard let value = (object[key] as? String)?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
            return value
        }
        switch object["action"] as? String {
        case "open_app":
            guard let app = string("app"), app.count <= 80, !app.contains("/") else { throw Failure.invalid("Which app?") }
            return [.openApp(app)]
        case "browser_action":
            return [try browse(url: string("url"), query: string("query"), site: string("site"))]
        case "click_ui_element":
            guard let label = string("label"), label.count <= 120 else { throw Failure.invalid("Click what?") }
            return [.click(unquote(label))]
        case "input_or_shortcut":
            var steps: [MacAction] = []
            if var text = object["text"] as? String, !text.isEmpty {
                let enter = text.hasSuffix("\n")
                while text.hasSuffix("\n") { text.removeLast() }
                text = String(text.unicodeScalars.filter { $0 == "\n" || $0.value >= 32 && $0.value != 127 })
                guard text.count <= 1000 else { throw Failure.invalid("That's too much text to type.") }
                if !text.isEmpty { steps.append(.type(unquote(text))) }
                if enter { steps.append(.shortcut(Shortcut(["enter"])!)) }
            }
            if let keys = object["shortcut"] as? [String], !keys.isEmpty {
                guard let shortcut = Shortcut(keys) else { throw Failure.unknown(keys.joined(separator: " + ")) }
                steps.append(.shortcut(shortcut))
            }
            guard !steps.isEmpty else { throw Failure.invalid("Type what?") }
            return steps
        case "send_message":
            guard let to = string("to"), to.count <= 60 else { throw Failure.invalid("Text who?") }
            let text = unquoteMessage(string("text") ?? "")
            guard text.count <= 500 else { throw Failure.invalid("That message is too long.") }
            return [.message(to: to, text: text)]
        case "system_control":
            guard let command = string("command") else { throw Failure.invalid("Which setting?") }
            // The model asks for these as settings; they are key presses.
            if let key = ["back": "[", "go back": "[", "forward": "]", "go forward": "]"][command.lowercased()], let arrow = Shortcut(["cmd", key]) { return [.shortcut(arrow)] }
            // The model writes "open downloads" as a setting.
            if command.lowercased().hasPrefix("open ") { return [.openApp(String(command.dropFirst(5)))] }
            guard let parsed = SystemCommand(command) else { throw Failure.unknown(command) }
            return [.system(parsed)]
        default:
            throw Failure.unknown(object["action"] as? String ?? "that")
        }
    }

    /// Web pages only: no file:, javascript:, or app links.
    static func browse(url: String?, query: String?, site: String?) throws -> MacAction {
        if let query = query.map(unquote) {
            let youtube = site?.lowercased() == "youtube" || url?.lowercased().contains("youtube.") == true
            var parts = URLComponents(string: youtube ? "https://www.youtube.com/results" : "https://www.google.com/search")!
            parts.queryItems = [URLQueryItem(name: youtube ? "search_query" : "q", value: query)]
            // URLQueryItem leaves "+" alone, which servers read as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return .browse(parts.url!, label: "\(youtube ? "YouTube" : "Google") search for \"\(query)\"")
        }
        guard var text = url else { throw Failure.invalid("Which page?") }
        if text.contains(" ") || !text.contains(".") { return try browse(url: nil, query: text, site: nil) }
        if !text.contains("://") {
            guard text.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:(?!\d)"#, options: .regularExpression) == nil
            else { throw Failure.invalid("I only open web pages.") }
            text = "https://" + text
        }
        guard let parsed = URL(string: text), let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parsed.host, !host.isEmpty, parsed.user == nil, parsed.password == nil
        else { throw Failure.invalid("I only open web pages.") }
        return .browse(parsed, label: host.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression))
    }

    /// Cleanup puts quotation marks around dictated phrases: type, "Buy milk."
    static func unquote(_ text: String) -> String {
        let pairs: [(Character, Character)] = [("\"", "\""), ("“", "”")]
        for (open, close) in pairs where text.count > 2 && text.first == open && text.last == close {
            let inner = text.dropFirst().dropLast()
            if !inner.contains(open), !inner.contains(close) {
                return inner.hasSuffix(".") && !inner.hasSuffix("..") ? String(inner.dropLast()) : String(inner)
            }
        }
        return text
    }

    private static func unquoteMessage(_ text: String) -> String {
        unquote(text.split(whereSeparator: { $0.isNewline || $0.unicodeScalars.contains { $0.value < 32 } }).joined(separator: " "))
    }

    /// Words that answer this step's confirmation, besides a plain yes or no.
    func topic(frontApp: String) -> SpokenAnswer.Topic {
        switch self {
        case .system(.quit(let app)): return .init(verbs: ["quit", "close"], subject: app)
        case .shortcut(let s) where s.key == "q" && s.modifiers == ["cmd"]: return .init(verbs: ["quit", "close", "press"], subject: frontApp)
        case .shortcut: return .init(verbs: ["press"], subject: "")
        case .message(let to, _): return .init(verbs: ["send", "text"], subject: to)
        case .click(let label): return .init(verbs: ["click", "press", "tap"], subject: label)
        case .type: return .init(verbs: ["type"], subject: "")
        case .openApp, .browse, .system: return .init(verbs: [], subject: "")
        }
    }

    /// Plain "click X" and "type X" need no model: instant, and never reinterpreted.
    static func direct(_ utterance: String) -> MacAction? {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[.!]+$"#, with: "", options: .regularExpression)
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
        // Anything that sounds like a second step goes to the model.
        let more = #"(,|;|\b(and|then)\b)\s*(then\s+)?(press|hit|click|tap|open|type|write|submit|send|go|search|close|select|make|play|quit|text|turn)\b"#
        if text.range(of: more, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        if text.range(of: #"(?i)^(?:click|tap|select|focus|go to)\s+(?:on\s+)?(?:the\s+)?(?:address|url) bar$"#, options: .regularExpression) != nil {
            return .shortcut(Shortcut(["cmd", "l"])!)
        }
        if let item = capture(#"^(?:please\s+)?(?:click|tap|play|open|watch|select|choose|go to)(?:\s+on)?\s+(?:the\s+)?((?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|top|last|1st|2nd|3rd|4th|5th)\s+(?:\w+\s+)?(?:video|result|link|article|post|short|story)|video number \w+|result number \w+)$"#) {
            return .click(item)
        }
        if let box = capture(#"^(?:please\s+)?(?:click|tap|select|focus|go to|use)(?:\s+on)?\s+(?:the\s+)?((?:\w+\s+){0,2}search (?:bar|box|field))$"#) { return .click(box) }
        if let label = capture(#"^(?:please\s+)?(?:click|tap)(?:\s+on)?\s+(?:the\s+)?(.{1,80}?)$"#),
           !["here", "there", "it", "that", "this"].contains(label.lowercased()) { return .click(label) }
        if let words = capture(#"^(?:please\s+)?type(?:\s+in|\s+out)?[:,]?\s+(.{1,500})$"#) { return .type(unquote(words)) }
        return nil
    }
}

struct Shortcut: Equatable, Sendable {
    let modifiers: Set<String> // cmd, shift, option, ctrl
    let key: String

    static let namedKeys: Set<String> = [
        "enter", "escape", "tab", "space", "delete", "up", "down", "left", "right", "pageup", "pagedown", "home", "end"]

    init?(_ keys: [String]) {
        var modifiers = Set<String>(), key: String?
        for raw in keys {
            let k = raw.lowercased().trimmingCharacters(in: .whitespaces)
            switch k {
            case "cmd", "command", "meta": modifiers.insert("cmd")
            case "shift": modifiers.insert("shift")
            case "opt", "option", "alt": modifiers.insert("option")
            case "ctrl", "control": modifiers.insert("ctrl")
            default:
                guard key == nil else { return nil }
                key = ["return": "enter", "esc": "escape", "backspace": "delete", "arrowup": "up", "arrowdown": "down",
                       "arrowleft": "left", "arrowright": "right", "page up": "pageup", "page down": "pagedown"][k] ?? k
            }
        }
        guard let key, Self.namedKeys.contains(key) || (key.count == 1 && key.first!.isASCII) else { return nil }
        self.modifiers = modifiers
        self.key = key
    }

    var label: String {
        let order = [("ctrl", "Control"), ("option", "Option"), ("shift", "Shift"), ("cmd", "Command")]
        return (order.filter { modifiers.contains($0.0) }.map(\.1) + [key.count == 1 ? key.uppercased() : key.capitalized])
            .joined(separator: "-")
    }
}

enum SystemCommand: Equatable, Sendable {
    case volume(Int), volumeStep(Int), mute(Bool), darkMode(Bool?), play, pause, next, previous, playVideo, pauseVideo
    case tileLeft, tileRight, note(String), reminder(String), quit(String)

    init?(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        func rest(_ word: String) -> String? {
            guard lower.hasPrefix(word + " ") || lower.hasPrefix(word + ":") else { return nil }
            let value = text.dropFirst(word.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " :<>"))
            return value.isEmpty || value.count > 500 ? nil : value
        }
        switch lower {
        case "volume up": self = .volumeStep(12)
        case "volume down": self = .volumeStep(-12)
        case "mute": self = .mute(true)
        case "unmute": self = .mute(false)
        case "dark mode on": self = .darkMode(true)
        case "dark mode off", "light mode", "light mode on": self = .darkMode(false)
        case "dark mode toggle", "toggle dark mode": self = .darkMode(nil)
        case "play", "resume", "unpause": self = .play
        case "pause", "stop": self = .pause
        case "play video", "resume video", "unpause video": self = .playVideo
        case "pause video", "stop video": self = .pauseVideo
        case "next track", "next": self = .next
        case "previous track", "previous": self = .previous
        case "tile left": self = .tileLeft
        case "tile right": self = .tileRight
        default:
            if let value = rest("volume"), let n = Int(value.replacingOccurrences(of: "%", with: "")), (0...100).contains(n) { self = .volume(n) }
            else if let value = rest("note") { self = .note(value) }
            else if let value = rest("reminder") { self = .reminder(value) }
            else if let value = rest("quit") ?? rest("close") { self = .quit(value) }
            else { return nil }
        }
    }
}
