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
        guard let lead = text.range(of: "(?i)^(?:\(verbs))[,:]?\\s+", options: .regularExpression) else { return nil }
        let formula = String(text[lead.upperBound...])
            .replacingOccurrences(of: #"(?i)^(?:(?:the|a|an)\s+)?(?:(?:function|equation|graph|line|curve)\s+(?:of\s+)?)?"#, with: "", options: .regularExpression)
        if last != nil, formula.range(of: #"(?i)^(?:(?:its|the|it's|that's)\s+)?derivative$"#, options: .regularExpression) != nil { return latex("derivative of that", last: last) }
        return latex(formula, last: last)
    }

    /// A formula as the model writes it: "y = x^2 + 3x + 6", "derivative of y = x^2", "f(x) = sin(x)", or LaTeX.
    static func written(_ formula: String, last: String? = nil) -> String? {
        var s = formula.trimmingCharacters(in: CharacterSet(charactersIn: " $.\n")).replacingOccurrences(of: "**", with: "^")
        for (pattern, with) in [(#"\\left|\\right|\\[,;! ]"#, ""), (#"\\cdot|\\times"#, "*"), (#"\\(sin|cos|tan|ln|log|sqrt|pi)\b"#, " $1 "),
                                (#"(?i)\\frac\s*\{\s*d\s*\}\s*\{\s*dx\s*\}|\bd\s*/\s*dx\b"#, "derivative of "), (#"\\frac\s*\{([^{}]*)\}\s*\{([^{}]*)\}"#, "(($1)/($2))"),
                                (#"\^\s*\{\s*(-?\w+)\s*\}"#, "^$1"), (#"[{\[]"#, "("), (#"[}\]]"#, ")"),
                                (#"(?i)^\s*(?:[fgh]\s*['’]?\s*\(\s*x\s*\)|y\s*['’])\s*="#, "y="),
                                (#"(?i)(derivative of\s*\(?\s*)(?:y|[fgh]\s*\(\s*x\s*\))\s*="#, "$1")] {
            s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return latex(s, last: last)
    }

    /// Whether one formula in x is the derivative of another, tried at a few points: 4x+3 is that of 2x^2+3x+4.
    static func isDerivative(_ g: String, of f: String) -> Bool {
        var compared = 0
        for x in [-2.3, -1.1, -0.4, 0.37, 0.9, 1.7, 2.6] {
            guard let a = value(f, at: x - 1e-4), let b = value(f, at: x + 1e-4), let slope = value(g, at: x) else { continue }
            guard abs((b - a) / 2e-4 - slope) <= 1e-3 * max(1, abs(slope)) else { return false }
            compared += 1
        }
        return compared >= 3
    }

    /// A formula in x worked out at one point; nil when it isn't one, or has no value there.
    static func value(_ latex: String, at x: Double) -> Double? {
        let s = Array(plain(latex).lowercased().replacingOccurrences(of: "y=", with: "").filter { $0 != " " })
        var i = 0
        func eat(_ c: Character) -> Bool { if i < s.count, s[i] == c { i += 1; return true }; return false }
        func sum() -> Double? {
            guard var v = product() else { return nil }
            while true {
                if eat("+") { guard let r = product() else { return nil }; v += r }
                else if eat("-") { guard let r = product() else { return nil }; v -= r } else { return v }
            }
        }
        func product() -> Double? {
            guard var v = signed() else { return nil }
            while i < s.count {
                if eat("*") { guard let r = signed() else { return nil }; v *= r }
                else if eat("/") { guard let r = signed() else { return nil }; v /= r }
                else if s[i].isLetter || s[i].isNumber || s[i] == "(" { guard let r = power() else { return nil }; v *= r } else { break }
            }
            return v
        }
        func signed() -> Double? { eat("-") ? signed().map { -$0 } : power() }
        func power() -> Double? {
            guard let base = atom() else { return nil }
            guard eat("^") else { return base }
            return signed().map { pow(base, $0) }
        }
        func atom() -> Double? {
            if eat("(") { let v = sum(); return eat(")") ? v : nil }
            let start = i
            while i < s.count, s[i].isASCII, s[i].isNumber || s[i] == "." { i += 1 }
            if i > start { return Double(String(s[start..<i])) }
            for (name, f) in [("sqrt", { $0.squareRoot() }), ("sin", { sin($0) }), ("cos", { cos($0) }), ("tan", { tan($0) }), ("abs", { abs($0) }), ("ln", { log($0) }), ("log", { log10($0) })] as [(String, (Double) -> Double)]
            where s[i...].starts(with: name) { i += name.count; return s.count > i && s[i] == "(" ? atom().map(f) : power().map(f) }
            if s[i...].starts(with: "pi") { i += 2; return .pi }
            if eat("x") { return x }
            return eat("e") ? M_E : nil
        }
        guard let v = sum(), i == s.count, v.isFinite else { return nil }
        return v
    }

    /// LaTeX as the model writes formulas: x^{2} is x^2.
    static func plain(_ latex: String) -> String {
        var s = latex
        for (from, to) in [("\\left|", "abs("), ("\\right|", ")"), ("\\left", ""), ("\\right", ""), ("\\cdot ", "*"), ("\\pi ", "pi"), ("\\theta ", "theta"), ("\\le ", "<="), ("\\ge ", ">=")] { s = s.replacingOccurrences(of: from, with: to) }
        while let r = s.range(of: #"\\frac\{([^{}]*)\}\{([^{}]*)\}|\^\{([^{}]*)\}|\\sqrt\{([^{}]*)\}"#, options: .regularExpression) {
            let p = s[r].split(whereSeparator: { "{}".contains($0) }).map(String.init)
            let new = s[r].hasPrefix("\\frac") ? "(\(p[1]))/(\(p[2]))" : s[r].hasPrefix("^") ? (p[1].count == 1 ? "^" + p[1] : "^(\(p[1]))") : "sqrt(\(p[1]))"
            s.replaceSubrange(r, with: new)
        }
        return s.replacingOccurrences(of: "\\", with: "")
    }

    /// The numbers in a formula, or in a sentence with one: "3x squared" has 3 and 2.
    static func numbers(_ text: String) -> Set<String> {
        var s = " " + text.lowercased() + " "
        for (pattern, symbol) in words { s = s.replacingOccurrences(of: pattern, with: symbol, options: .regularExpression) }
        guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#) else { return [] }
        return Set(regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } })
    }

    /// The LaTeX as a person would write it, for the chat: \left|x^{3}\right| is |x³|.
    static func readable(_ latex: String) -> String {
        var s = latex.replacingOccurrences(of: #"\\int_\{(\d)\}\^\{x\}(.*)dt"#, with: "∫$2 dt from $1 to x", options: .regularExpression)
        for (from, to) in [("\\left", ""), ("\\right", ""), ("\\cdot ", "·"), ("\\pi ", "π"), ("\\theta ", "θ"), ("\\le ", "≤"), ("\\ge ", "≥"), ("\\frac{d}{dx}", "d/dx ")] { s = s.replacingOccurrences(of: from, with: to) }
        s = s.replacingOccurrences(of: #"\\(sin|cos|tan|ln|log)"#, with: "$1", options: .regularExpression)
        func group(_ part: String) -> String { part.range(of: #"^[\p{L}\p{N}.√]+$"#, options: .regularExpression) != nil ? part : "(\(part))" }
        let raised: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "-": "⁻"]
        // Innermost first, until no braces are left to open.
        let pattern = #"\^\{([^{}]*)\}|\\sqrt\{([^{}]*)\}|\\frac\{([^{}]*)\}\{([^{}]*)\}"#
        while let r = s.range(of: pattern, options: .regularExpression) {
            let parts = s[r].dropLast().split(separator: "{", omittingEmptySubsequences: false)
                .dropFirst().map { String($0.hasSuffix("}") ? $0.dropLast() : $0) }
            let new: String
            if s[r].hasPrefix("^") { new = parts[0].allSatisfy { raised[$0] != nil } ? String(parts[0].compactMap { raised[$0] }) : "^" + group(parts[0]) }
            else if parts.count == 1 { new = "√" + group(parts[0]) }
            else { new = group(parts[0]) + "/" + group(parts[1]) }
            s.replaceSubrange(r, with: new)
        }
        return s
    }

    /// `last` is what "that" or "it" stands for: the formula graphed before.
    static func latex(_ spoken: String, last: String? = nil) -> String? {
        var s = " " + spoken.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        s = s.replacingOccurrences(of: #"\|([^|]+)\|"#, with: " abs ($1) ", options: .regularExpression)
        for (pattern, symbol) in words { s = s.replacingOccurrences(of: pattern, with: symbol, options: .regularExpression) }
        let earlier = last.map { $0.replacingOccurrences(of: #"^y="#, with: "", options: .regularExpression) }
        if earlier != nil {
            // "the original function" is what a derivative or integral was taken of.
            s = s.replacingOccurrences(of: #"\boriginal(?: (?:function|equation|one|graph))?\b|\bfirst (?:function|equation|one|graph)\b"#, with: " ¶ ", options: .regularExpression)
                .replacingOccurrences(of: #"\b(?:that|it|this)(?: (?:function|equation|graph))?\b"#, with: " § ", options: .regularExpression)
        }
        guard var parser = Parser(s, earlier: earlier), let result = parser.equation(), parser.done else { return nil }
        // A lone number or letter is more likely a misheard word than something to graph.
        return result.count > 1 ? result : nil
    }

    private static let words: [(String, String)] = [
        (#"\b(?:is )?(?:greater|more) than or equal(?:s)?(?: to)?\b|\bis at least\b|>=|≥|\\geq?\b"#, " ≥ "), (#"\b(?:is )?less than or equal(?:s)?(?: to)?\b|\bis at most\b|<=|≤|\\leq?\b"#, " ≤ "),
        (#"\bis (?:greater|more) than\b"#, " > "), (#"\bis less than\b"#, " < "), (#"\\?\btheta\b|θ"#, " θ "),
        (#"\bthe (?=absolute|square root|sine|cosine|tangent|natural|log|derivative|integral|antiderivative|original|first)"#, ""), // "y equals the square root of x"
        (#"\b(?:raised )?to the power(?: of)?\b"#, " ^ "), (#"\b(?:raised )?to the\b"#, " ^ "), (#"\bpower\b"#, " "),
        (#"\bsquare root(?: of)?\b"#, " sqrt "), (#"√"#, " sqrt "), (#"\bdivided by\b|\bover\b|÷"#, " / "),
        (#"\bmultiplied by\b|\btimes\b|×|·"#, " * "), (#"\bplus\b"#, " + "), (#"\bminus\b|\bnegative\b|−"#, " - "),
        (#"\b(?:is )?equals?(?: to)?\b"#, " = "), (#"\bsquared\b|²"#, " ^ 2 "), (#"\bcubed\b|³"#, " ^ 3 "),
        (#"\bopen (?:parenthesis|parentheses|paren|bracket)\b"#, " ( "), (#"\bclosed? (?:parenthesis|parentheses|paren|bracket)\b"#, " ) "),
        (#"\bsine(?: of)?\b|\bsin of\b"#, " sin "), (#"\bcosine(?: of)?\b|\bcos of\b"#, " cos "), (#"\btangent(?: of)?\b|\btan of\b"#, " tan "),
        (#"\bnatural log(?:arithm)?(?: of)?\b"#, " ln "), (#"\blog(?:arithm)?(?: of)?\b"#, " log "), (#"\babsolute value(?: of)?\b"#, " abs "), (#"\bderivative(?: of)?\b"#, " deriv "),
        (#"\b(?:(?:indefinite )?integral|anti-?derivative)(?: of)?\b"#, " integ "), (#"\bd ?x\b"#, " "),
        (#"\bwhy\b"#, " y "), (#"\bex\b"#, " x "), (#"\bpie\b|π"#, " pi "),
        (#"\bzero\b"#, "0"), (#"\bone\b"#, "1"), (#"\btwo\b"#, "2"), (#"\bthree\b"#, "3"), (#"\b(?:four|fourth)\b"#, "4"), (#"\b(?:five|fifth)\b"#, "5"),
        (#"\bsix(?:th)?\b"#, "6"), (#"\bseven(?:th)?\b"#, "7"), (#"\beight(?:h)?\b"#, "8"), (#"\b(?:nine|ninth)\b"#, "9"), (#"\bten(?:th)?\b"#, "10"),
    ]

    private struct Parser {
        private var tokens: [String] = []
        private var i = 0
        private let earlier: String?
        private static let functions: Set<String> = ["sin", "cos", "tan", "ln", "log", "sqrt", "abs", "deriv", "integ"]
        private static let letters: Set<Character> = ["x", "y", "a", "b", "c", "m", "n", "t", "r", "e"]

        init?(_ text: String, earlier: String?) {
            self.earlier = earlier
            guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?|[a-z]+|[-+*/^=()]|\S"#) else { return nil }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                let token = String(text[range])
                if token.first!.isNumber || "-+*/^=()§¶<>≤≥θ".contains(token) || Self.functions.contains(token) || token == "pi" { tokens.append(token) }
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

        /// Renames the variable, leaving commands such as \left and \sqrt alone.
        static func renamed(_ latex: String, _ from: String, _ to: String) -> String {
            latex.replacingOccurrences(of: #"(\\[a-z]+)|"# + from, with: "\u{1}$1", options: .regularExpression)
                .replacingOccurrences(of: "\u{1}(?!\\\\)", with: to, options: .regularExpression)
                .replacingOccurrences(of: "\u{1}", with: "")
        }

        static func original(_ latex: String) -> String {
            if latex.hasPrefix("\\frac{d}{dx}\\left("), latex.hasSuffix("\\right)") { return String(latex.dropFirst(18).dropLast(7)) }
            if latex.hasPrefix("\\int_{"), latex.hasSuffix("dt"), let body = latex.range(of: "^{x}") {
                return renamed(String(latex[body.upperBound...].dropLast(2)), "t", "x")
            }
            return latex
        }

        mutating func equation() -> String? {
            guard let left = expression() else { return nil }
            guard let sign = [("=", "="), ("<", "<"), (">", ">"), ("≤", "\\le "), ("≥", "\\ge ")].first(where: { take($0.0) })?.1 else { return left }
            guard let right = expression() else { return nil }
            return left + sign + right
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
                } else if t == "(" || t == "θ" || t == "§" || t == "¶" || t == "pi" || Self.functions.contains(t) || t.first!.isLetter {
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
            if t == "θ" { return "\\theta " }
            if t == "§" { return earlier.map { "\\left(\($0)\\right)" } }
            if t == "¶" { return earlier.map { "\\left(\(Self.original($0))\\right)" } }
            if t == "(" {
                guard let inside = expression(), take(")") else { return nil }
                return "\\left(\(inside)\\right)"
            }
            if Self.functions.contains(t) {
                // A derivative or integral is of everything that follows: "of 1 over x" is of 1/x.
                guard var argument = t == "deriv" || t == "integ" ? expression() : factor() else { return nil }
                if argument.hasPrefix("\\left("), argument.hasSuffix("\\right)") { argument = String(argument.dropFirst(6).dropLast(7)) }
                if t == "deriv" { return "\\frac{d}{dx}\\left(\(argument)\\right)" }
                if t == "integ" {
                    // From 0, except where that diverges (1/x, ln x): then from 1.
                    let from = argument.range(of: #"\\frac\{[^{}]*\}\{[^{}]*x|\\ln|\\log|\^\{-"#, options: .regularExpression) != nil ? 1 : 0
                    return "\\int_{\(from)}^{x}\(Self.renamed(argument, "x", "t"))dt"
                }
                if t == "sqrt" { return "\\sqrt{\(argument)}" }
                if t == "abs" { return "\\left|\(argument)\\right|" }
                return "\\\(t)\\left(\(argument)\\right)"
            }
            return t.first!.isLetter ? t : nil
        }
    }
}

/// A shape the model named and placed, as the equation for it. Writing the equation itself, the model
/// dropped a square and drew a parabola for a circle.
enum GraphShape {
    static func equation(_ item: [String: Any]) -> String? {
        func n(_ value: Any?) -> Double? { ((value as? NSNumber)?.doubleValue).flatMap { $0.isFinite && abs($0) < 1e9 ? $0 : nil } }
        func point(_ value: Any?) -> (Double, Double)? {
            guard let list = value as? [Any], list.count == 2, let x = n(list[0]), let y = n(list[1]) else { return nil }
            return (x, y)
        }
        func text(_ v: Double) -> String {
            let r = (v * 1e6).rounded() / 1e6
            return r == r.rounded() ? String(Int(r)) : String(r)
        }
        func from(_ letter: String, _ v: Double) -> String { v == 0 ? letter : "(\(letter)\(v < 0 ? "+" : "-")\(text(abs(v))))" }
        func plus(_ v: Double) -> String { v == 0 ? "" : (v < 0 ? "-" : "+") + text(abs(v)) }
        func line(_ m: Double, _ p: (Double, Double)) -> String {
            let b = p.1 - m * p.0
            return m == 0 ? "y=\(text(b))" : "y=\(m == 1 ? "" : m == -1 ? "-" : text(m))x\(plus(b))"
        }
        switch item["a"] as? String {
        case "circle":
            guard let (x, y) = point(item["at"]), let r = n(item["radius"]), r > 0 else { return nil }
            return "\(from("x", x))^2+\(from("y", y))^2=\(text(r * r))"
        case "ellipse":
            guard let (x, y) = point(item["at"]), let w = n(item["width"]), let h = n(item["height"]), w > 0, h > 0 else { return nil }
            return "\(from("x", x))^2/\(text(w * w / 4))+\(from("y", y))^2/\(text(h * h / 4))=1"
        case "parabola":
            guard let (x, y) = point(item["at"]) else { return nil }
            switch item["opens"] as? String {
            case "up": return "y=\(from("x", x))^2\(plus(y))"
            case "down": return "y=-\(from("x", x))^2\(plus(y))"
            case "right": return "x=\(from("y", y))^2\(plus(x))"
            case "left": return "x=-\(from("y", y))^2\(plus(x))"
            default: return nil
            }
        case "line":
            if let p = point(item["point"]), let m = n(item["slope"]) { return line(m, p) }
            guard let ends = item["points"] as? [Any], ends.count == 2, let a = point(ends[0]), let b = point(ends[1]), a != b else { return nil }
            return a.0 == b.0 ? "x=\(text(a.0))" : line((b.1 - a.1) / (b.0 - a.0), a)
        case "vertical line": return n(item["x"]).map { "x=\(text($0))" }
        case "horizontal line": return n(item["y"]).map { "y=\(text($0))" }
        case "heart": return "(x^2+y^2-1)^3=x^2*y^3"
        default: return item["formula"] as? String
        }
    }

    /// The shape as the model is shown it.
    static func json(_ item: [String: Any]) -> String? { (try? JSONSerialization.data(withJSONObject: item, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } }

    /// How each is written, for the model. The keys are in alphabetical order, as the format is sent, so that
    /// the shape is named before its numbers.
    static let lines = """
    {"a":"circle","at":[X,Y],"radius":R}  at is its center; the radius is half of what it measures across
    {"a":"ellipse","at":[X,Y],"height":H,"width":W}  its full height and width
    {"a":"parabola","at":[X,Y],"opens":"up"}  at is its vertex; opens up, down, right or left. A sideways one opens right
    {"a":"line","points":[[X1,Y1],[X2,Y2]]}  through two points
    {"a":"line","point":[X,Y],"slope":M}  a y intercept is the point [0,Y]
    {"a":"vertical line","x":X}
    {"a":"horizontal line","y":Y}
    {"a":"heart"}
    {"formula":"y=..."}  anything else, or when the user gave the equation
    """

    static var format: [String: Any] {
        let number: [String: Any] = ["type": "number"]
        let point: [String: Any] = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
        func shape(_ name: String, _ fields: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": fields.merging(["a": ["type": "string", "enum": [name]]]) { $1 }, "required": ["a"] + fields.keys.sorted()]
        }
        return ["anyOf": [
            shape("circle", ["at": point, "radius": number]),
            shape("ellipse", ["at": point, "width": number, "height": number]),
            shape("parabola", ["at": point, "opens": ["type": "string", "enum": ["up", "down", "left", "right"]]]),
            shape("line", ["points": ["type": "array", "items": point, "minItems": 2, "maxItems": 2]]),
            shape("line", ["point": point, "slope": number]),
            shape("vertical line", ["x": number]),
            shape("horizontal line", ["y": number]),
            shape("heart", [:]),
            ["type": "object", "properties": ["formula": ["type": "string"]], "required": ["formula"]],
        ]]
    }
}
