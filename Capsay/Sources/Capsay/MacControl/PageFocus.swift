import Foundation

/// Picks the part of a page a question is about. The model reads about 300 tokens a second, so a
/// full page is several seconds of silence; the lines that share the question's words, what
/// surrounds them and the top of the page usually hold the answer. Whenever that is unclear,
/// the whole page is used.
enum PageFocus {
    static let limit = 2400, most = 5200

    /// What was sent last, so a follow-up about the same page adds to it: the model has already read that part.
    struct Sent { let page: String; let text: String }

    static func excerpt(_ page: String, question: String, after last: Sent?) -> String {
        let wanted = pick(page, question: question)
        guard let last, last.page == page else { return wanted }
        if last.text == page || wanted == page { return page }
        let more = units(wanted).filter { !last.text.contains($0) }
        if more.isEmpty { return last.text }
        let joined = last.text + "\n\nMore of the same page:\n" + more.joined(separator: "\n")
        return joined.count > most ? page : joined
    }

    static func pick(_ page: String, question: String) -> String {
        guard page.count > limit + 400 else { return page }
        let q = question.lowercased().replacingOccurrences(of: "’", with: "'")
        func has(_ pattern: String) -> Bool { q.range(of: pattern, options: .regularExpression) != nil }
        // These need the whole page: steps and reasons are spread over it. In a chat the newest message is at the end, whatever its words.
        if QuestionKind.wantsDetail(question)
            || has(#"\b(?:summar\w*|translate|read|list|all|every\w*|each|whole|entire|compare|how many|main points?|key points?|tl;?dr|about|last|latest|recent\w*|new|newest|said|sen[dt]|text\w*|messages?|repl\w+|respond\w*|e-?mails?|how (?:do|to|can|would|should|does|did)|why|steps?|instructions?|can (?:it|this|i|you|they)|options?|features?|differen\w*|requirements?|need(?:ed|s)? to)\b"#) { return page }
        let parts = units(page)
        let want = keywords(q)
        var kept = Set<Int>(), used = 0
        func keep(_ i: Int, upTo cap: Int) {
            guard parts.indices.contains(i), !kept.contains(i), used + parts[i].count + 1 <= cap else { return }
            kept.insert(i)
            used += parts[i].count + 1
        }
        if want.isEmpty {
            // "What's on my screen?": the top says what it is. Anything vaguer gets the whole page.
            guard has(#"\b(?:on|see) (?:my |the |this )?(?:screen|page)\b|\blooking at\b"#) else { return page }
        } else {
            let hits = parts.indices.map { i in (i, want.intersection(keywords(parts[i].lowercased())).count) }.filter { $0.1 > 0 }
            guard !hits.isEmpty else { return page }
            for i in parts.indices { if used + parts[i].count > 400 { break }; keep(i, upTo: 400) }
            for (i, _) in hits.sorted(by: { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }) {
                for near in [i, i + 1, i - 1, i + 2, i + 3] { keep(near, upTo: limit) }
            }
        }
        for i in parts.indices { keep(i, upTo: limit) }
        return kept.sorted().map { parts[$0] }.joined(separator: "\n")
    }

    /// The page's lines, long ones cut at a space so one line can't take all the room.
    private static func units(_ text: String) -> [String] {
        text.split(separator: "\n").flatMap { line -> [String] in
            guard line.count > 220 else { return [String(line)] }
            var out: [String] = [], now = ""
            for word in line.split(separator: " ") {
                if now.count + word.count > 160 { out.append(now); now = "" }
                now += (now.isEmpty ? "" : " ") + word
            }
            return now.isEmpty ? out : out + [now]
        }
    }

    private static let common: Set<String> = ["the", "and", "for", "you", "what", "whats", "which", "who", "whos", "when", "whens", "where", "wheres", "why", "how",
        "does", "did", "was", "are", "were", "has", "have", "had", "will", "would", "could", "should", "can", "this", "that", "these", "those", "there", "here",
        "with", "from", "screen", "page", "see", "say", "tell", "show", "look", "looking", "now", "right", "please", "it", "its", "any", "get", "got", "much", "many",
        "just", "current", "currently", "hey", "okay", "mine", "your", "yours", "them", "they", "his", "her", "she", "him", "our", "not", "but", "out", "one", "is", "my"]

    /// Words worth matching, without plural endings.
    private static func keywords(_ text: String) -> Set<String> {
        var out = Set<String>()
        for word in text.replacingOccurrences(of: "'", with: "").split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        where word.count >= 3 && !common.contains(word) {
            out.insert(word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word)
        }
        return out
    }

    /// The reply says the answer isn't there. After an excerpt, that may only mean it was left out.
    static func saysMissing(_ reply: String) -> Bool {
        reply.range(of: #"(?i)\b(?:(?:don['’]?t|do not|doesn['’]?t|does not|can['’]?t|cannot|isn['’]?t|is not|not|no)\b.{0,40}\b(?:see|show\w*|mention\w*|list\w*|visible|find|specif\w*|say|provided|available|information|include\w*|there|on (?:the|your) screen))\b"#,
                    options: .regularExpression) != nil
    }
}
