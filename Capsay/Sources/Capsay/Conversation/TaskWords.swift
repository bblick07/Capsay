import Foundation

/// What someone says while a task is running: a change to it, another job for afterwards, or
/// nothing to do with Capsay. The model decides, from the task and the words; "stop" never waits for it.
enum TaskWords: String, CaseIterable, Sendable {
    case change, after, other, unsure

    static let prompt = """
    A computer assistant is in the middle of a task when its microphone hears something. Decide what the words are:
    change: they correct, narrow, answer or redirect the task that is running, or ask to do it differently.
    after: they ask the assistant for something more, once the task is done: a new job, a question for it, or the next step.
    other: they ask the assistant for nothing. People talking to each other or on the phone, small talk, "sounds good, see you then", \
    and lines from a video, a show or a song, even one the task is playing.
    unsure: they ask the assistant for something, but it could be either a change or a new job.
    Words like "then", "after that", "when you're done", "also" and "next" mean after, even when the new job is about the same thing. \
    Words like "actually", "no", "wait", "instead", "not that one" and "make it" mean change. A request that has nothing to do with \
    the task is after, even with no such word.
    Examples, for the running task "Order a large cheese pizza":
    "make that a medium" is change. "with mushrooms too" is change. "no, from the other place" is change.
    "then play a movie" is after. "and dim the lights" is after. "how long is the drive to Boston" is after. "start a new note called groceries" is after.
    "did you walk the dog" is other. "okay talk to you tomorrow" is other.
    If the words name something to do that the running task is not doing, they are after, never change.
    """

    static func question(_ words: String, goal: String, doing: String, waiting: [String]) -> String {
        "Task running: \(goal)\nRight now: \(doing)" + (waiting.isEmpty ? "" : "\nAlready waiting: " + waiting.joined(separator: "; ")) + "\nHeard: \"\(words)\""
    }

    static let rewritePrompt = """
    You update a job for a computer assistant after the microphone heard the user say something while it was running. The microphone often mishears, so the words may be nonsense. Reply with ONE JSON object.
    "a_means": what the user most likely wants changed or added, in a few plain words, or "nonsense" if the words make no sense as something to change, add or do in this job.
    "b_job": the whole new job as one short instruction, in the user's words. Keep every part the user didn't change, and take out what they want skipped. Never add anything the user didn't say. For nonsense, the job as it was.
    """

    /// "open Photos and search for beach" and "no, mountains" become "open Photos and search for mountains".
    /// "Search for Boston", "no, Chicago" -> "search for Chicago".
    static func swapped(_ goal: String, _ words: String) -> String? {
        let new = words.replacingOccurrences(of: #"(?i)^\W*(?:(?:no|wait|sorry|actually|oops|i (?:mean|meant)|make (?:it|that)|not that)\b\W*)+"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        guard !new.isEmpty, new.split(separator: " ").count <= 4, new.count < words.count, let m = try? NSRegularExpression(pattern: #"(?i)^(.*\b(?:for|up|about|called|named)\s+)((?:[\w\'’.-]+\s?){1,3})$"#).firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)),
              let keep = Range(m.range(at: 1), in: goal), let old = Range(m.range(at: 2), in: goal), goal[old].contains(where: \.isNumber) == new.contains(where: \.isNumber) else { return nil }
        return goal[keep] + new
    }

    /// Words that make no sense for the job, mostly misheard ones, leave it exactly as it was.
    static func rewrite(_ goal: String, with words: String, model: OllamaModel) async throws -> String? {
        let o = try await PageSearch.ask(rewritePrompt, "Job: \(goal)\nHeard: \"\(words)\"",
            ["type": "object", "properties": ["a_means": ["type": "string"], "b_job": ["type": "string"]], "required": ["a_means", "b_job"]], model: model, tokens: 200)
        guard let means = o["a_means"] as? String, let job = o["b_job"] as? String else { return nil }
        if means.range(of: "nonsense", options: .caseInsensitive) != nil { return goal }
        let text = job.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"\u{201C}\u{201D}")))
            // "... and don't send it to anyone": what isn't wanted is left out, not kept as a step.
            .replacingOccurrences(of: #"(?i)[,;]?\s+(?:(?:and|then|but)\s+)*(?:don't|don’t|do not)\s+(?:send|text|share|message)\b[^,;.]*"#, with: "", options: .regularExpression)
        // "Skip that and open TextEdit" came back word for word: skipping isn't part of the new job.
            .replacingOccurrences(of: #"(?i)^\W*(?:skip|forget|never ?mind|cancel|stop|drop)(?: (?:that|it|this|about (?:that|it)))?\s*(?:,|\band\b|\bthen\b)\s*(?:(?:and|then|just|instead)\s+)*(?=\w+ \w)"#, with: "", options: .regularExpression)
        // "No, Chicago" understood, and the job still written out with Boston: what it understood goes along.
        if text.lowercased() == goal.lowercased(), !means.contains("\n"), (3...120).contains(means.count) {
            // "Search for Fenway Park, but Wrigley Field" kept both names, and the old one was searched again.
            if let new = swapped(goal, words) { return new }
            // "Location" for "no, Chicago": then the person's own words say it better.
            let said = Set(words.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 })
            if words.count < 60, said.isDisjoint(with: means.lowercased().split { !$0.isLetter && !$0.isNumber }) { return "\(goal). Correction: \(words)" }
            return "\(goal), but \(means.prefix(1).lowercased() + means.dropFirst())" }
        return text.isEmpty || text == goal || text.contains("\n") || text.count > goal.count + words.count + 40 ? nil : text
    }

    static func sort(_ words: String, goal: String, doing: String, waiting: [String], model: OllamaModel) async throws -> TaskWords {
        var body: [String: Any] = [
            "model": model.name, "stream": false, "keep_alive": ActionEngine.keepAlive,
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": question(words, goal: goal, doing: doing, waiting: waiting)]],
            "format": ["type": "object", "properties": ["kind": ["type": "string", "enum": allCases.map(\.rawValue)]], "required": ["kind"]] as [String: Any],
            // The same context size as every other request, or Ollama loads the model again.
            "options": ["num_ctx": ActionEngine.contextTokens, "num_predict": 20, "temperature": 0],
        ]
        if model.thinks { body["think"] = false }
        let (data, _) = try await OllamaClient.data(for: try OllamaClient.request("api/chat", body, timeout: 20))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = (root["message"] as? [String: Any])?["content"] as? String,
              let kind = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["kind"] as? String else { return .unsure }
        return TaskWords(rawValue: kind) ?? .unsure
    }

    /// The answer to "Now, or after this?"
    static func answer(_ words: String) -> TaskWords? {
        func has(_ pattern: String) -> Bool { words.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        guard words.split(separator: " ").count <= 6 else { return nil }
        if has(#"\b(?:after|later|next|then|when (?:it's|you're) done|queue)\b"#) { return .after }
        if has(#"\b(?:now|right away|change it|instead|this one)\b"#) { return .change }
        return nil
    }

    /// "Then text Sam" waits as "text Sam".
    static func job(_ words: String) -> String {
        let trimmed = words.replacingOccurrences(of: #"^(?i)\W*(?:(?:and|then|also|next|okay|ok|after (?:that|this)|when (?:you're|you are|that's|it's) (?:done|finished)(?: with (?:that|this))?)\b[\s,]*)+"#, with: "", options: .regularExpression)
        return trimmed.isEmpty ? words : trimmed
    }
}
