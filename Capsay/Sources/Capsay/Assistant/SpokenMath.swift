import Foundation

/// "1 over x" -> \frac{1}{x}: turns a spoken formula into the LaTeX Desmos takes when pasted.
/// Anything it doesn't fully understand is refused, so words are never graphed as letters.
enum SpokenMath {
    /// The formula in "graph ... (in Desmos)" and the like, as LaTeX; nil when the words aren't that.
    static func request(_ utterance: String, onDesmos: Bool = false, last: String? = nil) -> String? {
        var text = utterance.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)^(?:(?:ok|okay|now|please|hey|and|can you|could you)[,]?\s+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i),?\s+please$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:open|go to|pull up)\s+desmos\s+(?:and\s+(?:then\s+)?|then\s+)"#, with: "", options: .regularExpression)
        // Speech recognition writes "Desmos" as "dismos", "Des Moines" and the like.
        text = text.replacingOccurrences(of: #"(?i)\b((?:in|on|using|into|to|open|go to|pull up)\s+)(?:d[ei][sz] ?m[aou]s{1,2}e?|des ?moines|dismiss)(?=$|\s+(?:and|then)\b)"#, with: "$1desmos", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:open|go to|pull up)\s+desmos\s+(?:and\s+(?:then\s+)?|then\s+)"#, with: "", options: .regularExpression)
        let named = text.range(of: #"(?i)\bdesmos\b"#, options: .regularExpression) != nil
        text = text.replacingOccurrences(of: #"(?i)\s+(?:in|on|using|into|to)\s+desmos$"#, with: "", options: .regularExpression)
        let verbs = named || onDesmos ? "graph|plot|type(?: in)?|enter|put(?: in)?|add" : "graph|plot"
        guard let lead = text.range(of: "(?i)^(?:\(verbs))\\s+", options: .regularExpression) else { return nil }
        let formula = String(text[lead.upperBound...])
            .replacingOccurrences(of: #"(?i)^(?:(?:the|a|an)\s+)?(?:(?:function|equation|graph|line|curve)\s+(?:of\s+)?)?"#, with: "", options: .regularExpression)
        return latex(formula, last: last)
    }

    /// `last` is what "that" or "it" stands for: the formula graphed before.
    static func latex(_ spoken: String, last: String? = nil) -> String? {
        var s = " " + spoken.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        for (pattern, symbol) in words { s = s.replacingOccurrences(of: pattern, with: symbol, options: .regularExpression) }
        let earlier = last.map { $0.replacingOccurrences(of: #"^y="#, with: "", options: .regularExpression) }
        if earlier != nil { s = s.replacingOccurrences(of: #"\b(?:that|it|this)\b"#, with: " § ", options: .regularExpression) }
        guard var parser = Parser(s, earlier: earlier), let result = parser.equation(), parser.done else { return nil }
        // A lone number or letter is more likely a misheard word than something to graph.
        return result.count > 1 ? result : nil
    }

    private static let words: [(String, String)] = [
        (#"\bthe (?=absolute|square root|sine|cosine|tangent|natural|log|derivative)"#, ""), // "y equals the square root of x"
        (#"\b(?:raised )?to the power(?: of)?\b"#, " ^ "), (#"\b(?:raised )?to the\b"#, " ^ "), (#"\bpower\b"#, " "),
        (#"\bsquare root(?: of)?\b"#, " sqrt "), (#"√"#, " sqrt "), (#"\bdivided by\b|\bover\b|÷"#, " / "),
        (#"\bmultiplied by\b|\btimes\b|×|·"#, " * "), (#"\bplus\b"#, " + "), (#"\bminus\b|\bnegative\b|−"#, " - "),
        (#"\b(?:is )?equals?(?: to)?\b"#, " = "), (#"\bsquared\b|²"#, " ^ 2 "), (#"\bcubed\b|³"#, " ^ 3 "),
        (#"\bopen (?:parenthesis|parentheses|paren|bracket)\b"#, " ( "), (#"\bclosed? (?:parenthesis|parentheses|paren|bracket)\b"#, " ) "),
        (#"\bsine(?: of)?\b|\bsin of\b"#, " sin "), (#"\bcosine(?: of)?\b|\bcos of\b"#, " cos "), (#"\btangent(?: of)?\b|\btan of\b"#, " tan "),
        (#"\bnatural log(?:arithm)?(?: of)?\b"#, " ln "), (#"\blog(?:arithm)?(?: of)?\b"#, " log "), (#"\babsolute value(?: of)?\b"#, " abs "), (#"\bderivative(?: of)?\b"#, " deriv "),
        (#"\bwhy\b"#, " y "), (#"\bex\b"#, " x "), (#"\bpie\b|π"#, " pi "),
        (#"\bzero\b"#, "0"), (#"\bone\b"#, "1"), (#"\btwo\b"#, "2"), (#"\bthree\b"#, "3"), (#"\b(?:four|fourth)\b"#, "4"), (#"\b(?:five|fifth)\b"#, "5"),
        (#"\bsix(?:th)?\b"#, "6"), (#"\bseven(?:th)?\b"#, "7"), (#"\beight(?:h)?\b"#, "8"), (#"\b(?:nine|ninth)\b"#, "9"), (#"\bten(?:th)?\b"#, "10"),
    ]

    private struct Parser {
        private var tokens: [String] = []
        private var i = 0
        private let earlier: String?
        private static let functions: Set<String> = ["sin", "cos", "tan", "ln", "log", "sqrt", "abs", "deriv"]
        private static let letters: Set<Character> = ["x", "y", "a", "b", "c", "m", "n", "t", "r", "e"]

        init?(_ text: String, earlier: String?) {
            self.earlier = earlier
            guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?|[a-z]+|[-+*/^=()]|\S"#) else { return nil }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                let token = String(text[range])
                if token.first!.isNumber || "-+*/^=()§".contains(token) || Self.functions.contains(token) || token == "pi" { tokens.append(token) }
                // "xy" is x times y; any other word means this isn't a formula.
                else if token.allSatisfy(Self.letters.contains), token.count == 1 || token.allSatisfy({ $0 == "x" || $0 == "y" }) { tokens += token.map(String.init) }
                else { return nil }
            }
            if tokens.isEmpty { return nil }
        }

        var done: Bool { i == tokens.count }
        private var next: String? { i < tokens.count ? tokens[i] : nil }
        private mutating func take(_ token: String) -> Bool {
            guard next == token else { return false }
            i += 1
            return true
        }

        mutating func equation() -> String? {
            guard let left = expression() else { return nil }
            guard take("=") else { return left }
            guard let right = expression() else { return nil }
            return left + "=" + right
        }

        private mutating func expression() -> String? {
            let sign = take("-") ? "-" : ""
            guard let first = term() else { return nil }
            var out = sign + first
            while let op = next, op == "+" || op == "-" {
                i += 1
                guard let t = term() else { return nil }
                out += op + t
            }
            return out
        }

        private mutating func term() -> String? {
            guard var out = factor() else { return nil }
            while let t = next {
                if t == "/" {
                    i += 1
                    guard let below = factor() else { return nil }
                    out = "\\frac{\(out)}{\(below)}"
                } else if t == "*" {
                    i += 1
                    guard let f = factor() else { return nil }
                    out += "\\cdot " + f
                } else if t == "(" || t == "§" || t == "pi" || Self.functions.contains(t) || t.first!.isLetter {
                    guard let f = factor() else { return nil }
                    out += f
                } else {
                    break
                }
            }
            return out
        }

        private mutating func factor() -> String? {
            guard var out = primary() else { return nil }
            while take("^") {
                let sign = take("-") ? "-" : ""
                guard let power = primary() else { return nil }
                out += "^{\(sign)\(power)}"
            }
            return out
        }

        private mutating func primary() -> String? {
            guard let t = next else { return nil }
            i += 1
            if t.first!.isNumber { return t }
            if t == "pi" { return "\\pi " }
            if t == "§" { return earlier.map { "\\left(\($0)\\right)" } }
            if t == "(" {
                guard let inside = expression(), take(")") else { return nil }
                return "\\left(\(inside)\\right)"
            }
            if Self.functions.contains(t) {
                guard var argument = factor() else { return nil }
                if argument.hasPrefix("\\left("), argument.hasSuffix("\\right)") { argument = String(argument.dropFirst(6).dropLast(7)) }
                if t == "deriv" { return "\\frac{d}{dx}\\left(\(argument)\\right)" }
                if t == "sqrt" { return "\\sqrt{\(argument)}" }
                if t == "abs" { return "\\left|\(argument)\\right|" }
                return "\\\(t)\\left(\(argument)\\right)"
            }
            return t.first!.isLetter ? t : nil
        }
    }
}
