import Foundation

/// Rewrites near-exact matches of the user's terms to their exact spelling:
/// "swift ui" -> "SwiftUI", "m l x" -> "MLX". Only case, spacing, hyphens and
/// dots may differ, so ordinary words are never replaced by guesswork.
struct VocabularyCorrector {
    private let rules: [(NSRegularExpression, String)]

    init(terms: [String]) {
        rules = terms.sorted { $0.count > $1.count }.compactMap { term in
            let characters = term.filter { $0.isLetter || $0.isNumber }
            guard characters.count >= 2 else { return nil }
            let body = characters.map { NSRegularExpression.escapedPattern(for: String($0)) }
                .joined(separator: #"[\s.\-]?"#)
            // A plain short word ("Us") must not swallow spaces between letters of other words,
            // which the word boundaries guarantee.
            guard let regex = try? NSRegularExpression(
                pattern: #"(?<![\p{L}\p{N}])"# + body + #"(?![\p{L}\p{N}])"#, options: [.caseInsensitive])
            else { return nil }
            return (regex, NSRegularExpression.escapedTemplate(for: term))
        }
    }

    func apply(_ text: String) -> String {
        rules.reduce(text) { current, rule in
            rule.0.stringByReplacingMatches(
                in: current, range: NSRange(current.startIndex..., in: current), withTemplate: rule.1)
        }
    }
}
