import Foundation

/// "Make it 10", "no, Kendrick", "what about New York": words that only make sense after the last request.
/// The model writes out the whole request they stand for, and that goes the way of any other, so a
/// follow-up works wherever the full request would.
enum FollowUp {
    enum Kind: String, CaseIterable { case again, change, new }
    /// What was asked last, in full, and what came of it.
    struct Last { let request: String, done: String }

    private static func has(_ text: String, _ pattern: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }

    /// Words that could lean on the request before. Only saves asking the model about every plain command: it has the last word.
    static func mayBe(_ text: String) -> Bool {
        let count = text.split(whereSeparator: \.isWhitespace).count
        guard count > 0, count <= 20, SpokenAnswer.bare(text) == nil, !SpokenAnswer.isCasual(text), !has(text, #"^\W*(?:thanks|thank you|cool|nice|great|perfect|awesome)\b"#) else { return false }
        // About what is on the screen, not about what was asked.
        if QuestionKind.of(text) == .page || has(text, #"\b(?:this|these)\s+(?!one\b|instead\b|time\b|too\b|to\b|for\b|at\b|on\b|in\b)\w"#)
            || has(text, lead + #"(?:scroll|click|press|tap|select|zoom|drag|reply|go back|go to|read|summarize|close|quit)\b"#) { return false }
        return count <= 4 && !CommandRouter.isCommand(text) || Correction.strip(text) != nil
            || has(text, #"\b(?:it|its|it's|that|this|them|those|one|ones|same|another|instead|again|else|rather|also|too|as well|more|less)\b"#)
            || has(text, #"^\W*(?:(?:ok|okay|so|now)[,]?\s+)*(?:and|or|but|what about|how about|with|without|for|to|at|on|in|from|change|make|do|try|use)\b"#)
    }

    private static let lead = #"^\W*(?:(?:ok|okay|so|now|and|also|then|please|can you|could you)[,]?\s+)*"#

    /// "And open Spotify" asks for something of its own, once the "and" is gone.
    static func bare(_ text: String) -> String { text.replacingOccurrences(of: "(?i)" + lead, with: "", options: .regularExpression) }

    static func adds(_ text: String) -> Bool { has(text, #"\b(?:another|also|too|as well|both|add|second)\b"#) }

    static let prompt = """
        A person talks to a computer assistant. You get their last request, what the assistant did, and what they say next. Decide what the new words are, then write the whole request they mean. Reply with JSON: {"kind":K,"request":R}
        again: they want the same kind of thing once more for something else, and the first stays.
        change: they correct or adjust the last request, which the new one replaces.
        new: the words are complete without the last request, or ask for nothing.
        R is one full request that makes sense with nothing before it, as the person would say it. Start from the last request and swap in only what the new words change. Keep every other part: names, places, dates, times, the app. When they give a new time, day, number, size or name, it takes the place of the old one of its kind. Never add anything nobody said. For new, R is the new words as they are.
        Examples:
        Last: book a table for two at Rosa's at 7. New: "make it four people" -> {"kind":"change","request":"book a table for four at Rosa's at 7"}
        Last: book a table for two at Rosa's at 7. New: "on Sunday" -> {"kind":"change","request":"book a table for two at Rosa's on Sunday at 7"}
        Last: how tall is the Eiffel Tower. New: "and Big Ben" -> {"kind":"again","request":"how tall is Big Ben"}
        Last: email Lee that the box arrived. New: "tell Ana that too" -> {"kind":"again","request":"email Ana that the box arrived"}
        Last: book a table for two at Rosa's at 7. New: "turn off the lights" -> {"kind":"new","request":"turn off the lights"}
        Last: how tall is the Eiffel Tower. New: "wow okay" -> {"kind":"new","request":"wow okay"}
        """

    static func read(_ words: String, after last: Last, model: OllamaModel) async throws -> (kind: Kind, request: String) {
        let asIs = (Kind.new, words)
        var body: [String: Any] = [
            "model": model.name, "stream": false, "keep_alive": ActionEngine.keepAlive,
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": "Last: \(last.request.prefix(400))\nDone: \(last.done.prefix(200))\nNew: \"\(words)\""]],
            "format": ["type": "object", "properties": ["kind": ["type": "string", "enum": Kind.allCases.map(\.rawValue)], "request": ["type": "string"]], "required": ["kind", "request"]] as [String: Any],
            "options": ["num_ctx": ActionEngine.contextTokens, "num_predict": 160, "temperature": 0],
        ]
        if model.thinks { body["think"] = false }
        let (data, _) = try await OllamaClient.data(for: try OllamaClient.request("api/chat", body, timeout: 20))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let reply = (root["message"] as? [String: Any])?["content"] as? String,
              let item = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
              let kind = (item["kind"] as? String).flatMap(Kind.init), kind != .new, let request = (item["request"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              onlySaid(request, last.request + " " + last.done + " " + words), key(request) != key(words), key(request) != key(last.request) else { return asIs }
        return (kind, request)
    }

    private static func key(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "'s", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let small: Set<String> = Set("a an the to for at in on of and or is are was were be do does did that this it with from by my me i i'm im about as called set pm am o clock make get how what who when where s t m re ll".split(separator: " ").map(String.init))

    /// A name, number or place nobody said is the model's own.
    static func onlySaid(_ request: String, _ heard: String) -> Bool {
        let known = key(heard), numbers = SpokenMath.numbers(heard)
        return key(request).allSatisfy { w in
            small.contains(w) || known.contains(w) || numbers.contains(w) || SpokenMath.numbers(w).first.map(numbers.contains) == true
                || w.count > 3 && !w.contains(where: \.isNumber) && known.contains { $0.count > 3 && $0.prefix(4) == w.prefix(4) }
        }
    }
}

/// The timer, reminder or event made last, so that a change to it replaces it instead of leaving two.
@MainActor
enum Made {
    enum Kind { case timer, alarm, reminder, event }
    struct Item { let id = UUID(); let kind: Kind; let remove: () -> Void }
    static var last: Item?
}
