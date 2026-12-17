import Foundation

/// "Actually, open Notes instead", "no, Thursday December 17": the person is changing what they
/// asked for, not giving a new command that begins with "no" or "actually".
enum Correction {
    private static let lead = #"^(?i)(?:(?:actually|no|nope|nah|wait|sorry|oops|hold on|scratch that|not that(?: one)?|i mean|i meant|i said|rather|instead|don't do that|do not do that|cancel that|forget that)[,.!:;—-]*\s+)+"#
    private static let tail = #"(?i)[,.]?\s+(?:instead(?: of that)?|rather)\s*[.!?]*$"#

    /// "Clay a youtube video" is "play ...": the two sound alike, and only "play" fits before "a video".
    static func misheard(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)^((?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)*)(?:clay|plea|blay|flay|pray|plate|lay|pay|play)(?:\s+in)?(?=\s+(?:me\s+)?(?:a|an|the|some)\s+(?:.{0,60}?\s)?videos?\b)"#, with: "$1play", options: .regularExpression)
    }

    /// What the correction asks for, or nil when the words are not one.
    static func strip(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var rest = trimmed.replacingOccurrences(of: lead, with: "", options: .regularExpression)
        rest = rest.replacingOccurrences(of: tail, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?i)(?:do|try)\s+(?=(?:open|close|quit|play|check|show|read|search|go|text|call|find|turn|set|add)\b)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:—-"))
        guard rest != trimmed, rest.count >= 2, !SpokenAnswer.isCasual(rest), SpokenAnswer.bare(rest) == nil,
              rest.range(of: #"(?i)^(?:thanks?|thank you|problem|worries|way|more|one|idea|clue)\b"#, options: .regularExpression) == nil else { return nil }
        return rest
    }
}
