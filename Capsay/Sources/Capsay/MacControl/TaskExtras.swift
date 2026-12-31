import Foundation

/// Steps a task gets only when the job calls for them: graphing in Desmos, taking a screenshot, and
/// texting that screenshot to someone. Capsay does each one itself, so the model only picks what and when.
struct TaskExtras: Equatable {
    var graph = false, derivative = false, onlyDerivative = false, screenshot = false, send = false
    /// The whole job as asked: where the names come from.
    private var whole = ""
    private var goal = ""

    static let kinds: Set<String> = ["graph", "derivative", "screenshot", "send"]

    init() {}

    /// `goal` is the part being done, `whole` the job it belongs to: "text Marcus" there may mean the screenshot.
    init(goal: String, whole: String? = nil) {
        func has(_ pattern: String, in text: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        let shot = #"\bscreen ?(?:shot|cap)|\b(?:picture|pic|photo|image|shot) of (?:the|my|this) screen\b"#, sending = #"\b(?:send|text|message|share|forward)\b"#
        let job = whole ?? goal
        self.whole = job
        self.goal = goal
        let part = whole != nil && whole != goal
        // "A screenshot of the graph" is about a graph that is there.
        let goal = goal.replacingOccurrences(of: #"(?i)\b(screen ?(?:shot|cap)\w*)\s+(?:of|showing)\s+(?:(?!\b(?:and|then)\b)[^,.;])*(?:\s+and\s+(?:the |its )?derivative\b)?"#, with: "$1 ", options: .regularExpression)
        let graphing = #"\b(?:graph|plot|desmos)"#, deriving = #"\bderivatives?\b|\bdifferentiate"#
        // "Take a screenshot of the graph and derivative" graphs nothing.
        let onlyShot = part && has(#"^\W*(?:take|capture|grab|get)\s+(?:a|the)?\s*(?:screen|picture)"#, in: goal) && !has(#"\b(?:and|then)\s+(?:also\s+)?(?:graph|plot)\s"#, in: goal)
        graph = !onlyShot && (has(graphing, in: goal) || has(deriving, in: goal) && has(graphing, in: job)
            || has(#"\b(?:add|show|put|include)\s+(?:(?:the|its)\s+)?derivative"#, in: goal))
        derivative = graph && has(deriving, in: goal)
        let only = goal.replacingOccurrences(of: #"(?i)\b(?:graph|plot|draw|show|add|calculate|compute|find|take|work out|get)[,:]?\s+(?:(?:the|its|that|a)\s+)*(?:first\s+)?(?:derivative|function's derivative)\b|^\W*differentiate"#, with: "", options: .regularExpression)
        onlyDerivative = derivative && only != goal && !has(#"\b(?:graph|plot)\b|\band\s+(?:y|the (?:function|original))\b"#, in: only)
        send = has(sending, in: goal) && has(shot, in: job) && has(sending, in: job) && !has(#"\be-?mail\b"#, in: goal)
        // A part that only sends it doesn't take another, and "send that screenshot" means the one there is.
        let taking = has(#"\b(?:take|capture|grab|get|make)\b"#, in: goal)
        let earlier = has(#"\b(?:that|the|this|my)\s+(?:(?:last|latest|same|new)\s+)?screen ?(?:shot|cap)"#, in: goal)
        screenshot = has(shot, in: goal) && !(send && !taking && (earlier || part))
    }

    /// Several of these steps in one request, or a graph with more to it than one formula: a job, wherever it is asked.
    static func isJob(_ text: String) -> Bool {
        func has(_ pattern: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        guard has(#"^\W*(?:(?:ok|okay|yo|hey|now|so|and|then|please|alright|also|can you|could you|would you|will you|i want you to|i need you to|go ahead and|let's)[,.]?\s+)*(?:open|launch|go to|pull up|use|graph|plot|put|show|add|draw|take|grab|capture|get|make|screenshot|send|text|message|share)\b"#) else { return false }
        let extras = TaskExtras(goal: text)
        if extras.shaped, has(#"\bdesmos\b|^\W*(?:\w+\s+){0,3}(?:graph|plot)\b"#) { return true }
        return [extras.graph && !extras.onlyDerivative, extras.derivative, extras.screenshot, extras.send].filter { $0 }.count > 1
    }

    /// These steps in the order they are to be done, when the request is plainly nothing but them. Left to plan it,
    /// the models rewrote "graph, its derivative" as a formula of their own and went looking for a calculator app.
    var stages: [String]? {
        guard alone else { return nil }
        func at(_ pattern: String) -> [Int] {
            guard let regex = try? NSRegularExpression(pattern: "(?i)" + pattern) else { return [] }
            return regex.matches(in: goal, range: NSRange(goal.startIndex..., in: goal)).map(\.range.location)
        }
        let shots = at(#"\bscreen ?(?:shot|cap)|\b(?:picture|pic|photo|image|shot) of (?:the|my|this) screen\b"#)
        // "Graph this, take a screenshot, then graph that": more than one round, so it is planned.
        if let shot = shots.first, graph, at(#"\b(?:after|once)\b[^,.;]*\b(?:graph|plot)"#).isEmpty,
           at(#"(?<!the |that |this |my )\b(?:graph|plot)\b"#).contains(where: { $0 > shot }) { return nil }
        if at(#"\banother screen"#).count > 0 { return nil }
        return (graph && !onlyDerivative ? ["graph"] : []) + (derivative ? ["derivative"] : []) + (screenshot ? ["screenshot"] : []) + (send ? ["send"] : [])
    }

    /// The formulas as said, when Capsay can read every one exactly. The models drop a number now and then.
    var formulas: [String]? {
        guard graph, !onlyDerivative, let start = goal.range(of: #"(?i)(?<!the |that |this |my )\b(?:graph|plot)\s+"#, options: .regularExpression) else { return nil }
        var clause = String(goal[start.upperBound...])
        if let end = clause.range(of: Self.next, options: .regularExpression) { clause = String(clause[..<end.lowerBound]) }
        let loose = #"(?i)(?:[\s,.;]|\b(?:and|also|then|with|graph|plot|show|add|put|find|its|the|a|for me|please|on it|(?:in|on|using|into)\s+desmos)\b)+$"#
        clause = clause.replacingOccurrences(of: loose, with: "", options: .regularExpression)
        func read(_ s: String) -> String? { SpokenMath.request("graph " + s.replacingOccurrences(of: loose, with: "", options: .regularExpression)) }
        if let one = read(clause) { return [one] }
        let pieces = clause.replacingOccurrences(of: #"(?i)(?:\s*[,;]\s*|\.\s+|\s+(?=(?:and|also|then)\b))(?:(?:and|also|then|graph|plot)\s+)*"#, with: "\n", options: .regularExpression)
            .split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let read1 = pieces.compactMap(read)
        return pieces.count > 1 && read1.count == pieces.count ? read1 : nil
    }

    /// Where the words after a formula go on to the next thing.
    private static let next = #"(?i)\b(?:the |its |their )?derivative|\b(?:take|grab|get|capture)\b|\bscreen ?(?:shot|cap)|\b(?:send|text|share|message)\b"#

    /// "Graph x squared and x cubed": there may be another formula after the first.
    /// Named by its shape rather than an equation.
    private static let shapes = #"(?:circles?|ellipses?|ovals?|parabolas?|(?:straight )?lines?|hearts?)\b"#
    var shaped: Bool { graph && !onlyDerivative && goal.range(of: "(?i)\\b" + Self.shapes, options: .regularExpression) != nil }

    var severalGraphs: Bool {
        var clause = goal
        if let end = clause.range(of: Self.next, options: .regularExpression) { clause = String(clause[..<end.lowerBound]) }
        // The numbers in "through 0, 1 and 2, 5" are places, not formulas.
        if shaped {
            return clause.range(of: #"(?i)(?:\band\b|,|\.\s|;|\balso\b|\bthen\b)\s*(?:(?:also|then|and|graph|plot|a|an|another|the)\s+)*(?:(?:\w+\s+){0,2}"# + Self.shapes + #"|y\s*(?:=|equals)|[fgh]\s*\()"#, options: .regularExpression) != nil
                || clause.range(of: #"(?i)\b(?:circles|ellipses|ovals|parabolas|lines|hearts|both)\b"#, options: .regularExpression) != nil
        }
        return clause.range(of: #"(?i)(?:\band\b|,|\.\s|;|\balso\b|\bthen\b)\s*(?:(?:also|then|and)\s+)*(?:(?:graph|plot|the|a)\s+)*(?:[xy]\b|[fgh]\s*\(|-?\d|one|two|three|four|five|six|seven|eight|nine|ten|minus|negative|sine?|cosine?|tan|square root|log|natural|absolute|e to)"#, options: .regularExpression) != nil
            || clause.range(of: #"(?i)\b(?:graphs|both|functions|equations|lines|parabolas)\b"#, options: .regularExpression) != nil
    }

    /// The derivative asked for is of the one formula in the same request.
    var ofSame: Bool {
        derivative && !onlyDerivative && !severalGraphs
            && goal.range(of: #"(?i)\bderivatives\b|\bderivative\s+of\s+(?!(?:that|it|this|the (?:same )?(?:function|equation|graph|formula|line|curve|one))\b)"#, options: .regularExpression) == nil
    }

    /// Only these kinds are offered next.
    func only(_ kinds: [String]) -> TaskExtras {
        var one = self
        one.graph = !Set(kinds).isDisjoint(with: ["graph", "derivative"])
        one.derivative = kinds.contains("derivative")
        one.onlyDerivative = !kinds.contains("graph")
        one.screenshot = kinds.contains("screenshot")
        one.send = kinds.contains("send")
        return one
    }

    /// "Its derivative", "the derivative of that": of whatever was graphed last, which Capsay knows and the model would guess at.
    var ofLast: Bool {
        onlyDerivative && goal.range(of: #"(?i)\bderivative\s+of\s+(?!(?:that|it|this|the (?:same )?(?:function|equation|graph|formula|line|curve|one))\b)"#, options: .regularExpression) == nil
            && goal.range(of: #"\d|(?i)\b(?:first|original|other|second|x|sine?|cosine?|tangent)\b"#, options: .regularExpression) == nil
    }

    /// "Send it to him": who that is was said before.
    var namesNobody: Bool { send && whole.range(of: #"(?i)\b(?:to|with|text|send|message)\s+(?:him|her|them)\b"#, options: .regularExpression) != nil }

    /// What is still to be done here. Nothing is sent before the screenshot it is about.
    func left(done: Set<String>, derived: Bool) -> TaskExtras {
        var left = self
        if derived { left.derivative = false; if onlyDerivative { left.graph = false } }
        if done.contains("screenshot") { left.screenshot = false }
        if left.screenshot { left.send = false }
        return left
    }

    /// Asked for here, and not even tried yet.
    func untried(_ tried: Set<String>, derived: Bool) -> Bool {
        derivative && !derived && !tried.contains("derivative") || screenshot && !tried.contains("screenshot") || send && !tried.contains("send")
            || graph && !onlyDerivative && !derived && tried.isDisjoint(with: ["graph", "derivative"])
    }

    var offered: Bool { graph || screenshot || send }

    private var lines: [String] {
        var lines: [String] = []
        if graph {
            if shaped {
                lines.append(#"{"do":"graph","items":[...]}  graphs in Desmos, with nothing to open or type first. List "# + (severalGraphs ? "everything the user asked for, and nothing else" : "the one thing the user asked for")
                    + ", written as one of these, with the user's own numbers, and [0,0] for a place they didn't give:\n" + GraphShape.lines)
            } else if !onlyDerivative { lines.append(severalGraphs ? #"{"do":"graph","formula":["y=...","y=..."]}  graphs formulas in Desmos, with nothing to open or type first. List every formula the user gave, and no others"# : #"{"do":"graph","formula":"y=..."}  graphs one formula in Desmos, with nothing to open or type first. One reply for each formula"#) }
            // Left to work it out, the model graphed 2x for the derivative of x^2+3x+6. Desmos never gets it wrong.
            if derivative { lines.append(#"{"do":"derivative","of":"y=..."}  graphs the derivative of a formula: give the original formula, and Desmos works out its derivative"#) }
        }
        if screenshot { lines.append(#"{"do":"screenshot"}  takes a picture of the screen as it is now"#) }
        if send { lines.append(#"{"do":"send","to":["..."],"text":""}  texts the last screenshot, asking the user by itself. "to" lists everyone the goal says to send it to, just their names (Sam, not "my friend Sam"). Leave text empty unless the goal gives words to send"#) }
        return lines
    }

    /// The instructions with these steps first in the list, for a part that needs others too.
    func added(to prompt: String) -> String {
        guard offered, let list = prompt.range(of: "ONE JSON object only[^\\n]*\\n", options: .regularExpression) else { return prompt }
        return prompt.replacingCharacters(in: list.upperBound..<list.upperBound, with: lines.joined(separator: "\n") + "\n")
    }

    /// The part is nothing but these steps, so the model chooses among them alone. With the whole list and a
    /// browser full of buttons in front of it, it went clicking around Desmos.
    var alone: Bool {
        guard offered else { return false }
        let rest = Self.afterDesmos(goal).replacingOccurrences(of: #"(?i)\b(?:find|add|show|put|include|create)\s+(?=(?:(?:the|its|a)\s+)?(?:derivative|graph\b))"#, with: "", options: .regularExpression)
        if let app = TaskAgent.partApp(rest) ?? TaskAgent.firstApp(rest), !covers(app) { return false }
        return TaskAgent.site(in: rest) == nil
            && rest.range(of: #"(?i)\b(?:open|go|search|find|look up|scroll|click|type|write|play|read|fill|add|create|turn|save|copy|download|zoom)\b"#, options: .regularExpression) == nil
    }

    /// "Open Desmos and plot y = x" without the opening, which graphing does by itself.
    static func afterDesmos(_ goal: String) -> String {
        goal.replacingOccurrences(of: #"(?i)^(?:open|go to|launch|pull up|navigate to|visit)\s+(?:up\s+)?(?:the\s+)?desmos(?:\.com(?:/calculator)?)?(?:\s+(?:graphing\s+)?(?:calculator|website|site|app))?(?:\s+(?:in|on|with)\s+(?:the|your|my|a)\s+(?:web\s+)?browser)?[\s,.]*(?:(?:and|then|to)\s+)*"#, with: "", options: .regularExpression)
    }

    /// One of these and nothing more: done once it has been done.
    var single: Bool { alone && [graph && !onlyDerivative, derivative, screenshot, send].filter { $0 }.count == 1 && !(graph && !onlyDerivative) }

    /// "Open Messages", when Capsay opens it by itself.
    func onlyOpens(_ part: String) -> Bool {
        if graph, Self.afterDesmos(part).isEmpty { return true }
        guard part.range(of: #"(?i)\b(?:and|then)\b|,"#, options: .regularExpression) == nil, let app = TaskAgent.firstApp(part) else { return false }
        return covers(app)
    }

    /// Words go with the picture only if the person said them.
    func words(_ text: String) -> String {
        func parts(_ s: String) -> [String] { s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
        let said = Set(parts(whole)), wanted = parts(text)
        return !wanted.isEmpty && Double(wanted.filter(said.contains).count) >= 0.8 * Double(wanted.count) ? text : ""
    }

    /// Nothing is done before something was done or tried.
    func alonePrompt(mayStop: Bool) -> String {
        """
        You do one part of a job on the user's computer, one reply at a time. Reply with ONE JSON object only, one of:
        \(lines.joined(separator: "\n"))
        \(mayStop ? #"{"do":"done","say":"one short spoken sentence on what was done"}"# : "")
        Do each thing the part asks for once, in order, and nothing it doesn't ask for. \(mayStop ? "Reply done as soon as the steps so far cover the part. If a step failed, say so in done, or try it once more with what was wrong put right." : "")
        """
    }

    /// What a reply may be, enforced as it is written.
    func aloneFormat(mayStop: Bool) -> [String: Any] {
        func reply(_ kind: String, _ fields: [String]) -> [String: Any] {
            var properties: [String: Any] = ["do": ["type": "string", "enum": [kind]]]
            for field in fields { properties[field] = field == "to" || field == "formula" && severalGraphs ? ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 5] : ["type": "string"] }
            return ["type": "object", "properties": properties, "required": ["do"] + fields]
        }
        let shapes: [String: Any] = ["type": "object", "properties": ["do": ["type": "string", "enum": ["graph"]], "items": ["type": "array", "items": GraphShape.format, "minItems": 1, "maxItems": severalGraphs ? 5 : 1]], "required": ["do", "items"]]
        return ["anyOf": (graph && !onlyDerivative ? [shaped ? shapes : reply("graph", ["formula"])] : []) + (graph && derivative ? [reply("derivative", ["of"])] : []) + (screenshot ? [reply("screenshot", [])] : [])
            + (send ? [reply("send", ["to", "text"])] : []) + (mayStop ? [reply("done", ["say"])] : [])]
    }

    /// These need no app opened first.
    func covers(_ app: String) -> Bool {
        let app = app.lowercased()
        return graph && app == "desmos" || send && ["messages", "message", "imessage"].contains(app)
    }

    /// The name has to be one the person said, whole words only.
    func maySend(to name: String, earlier: [String] = []) -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard name.contains(where: \.isLetter), !["him", "her", "them", "it", "me", "you", "someone", "everyone"].contains(name.lowercased()) else { return false }
        return ([whole] + (namesNobody ? earlier : [])).joined(separator: "\n").range(of: "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}])", options: .regularExpression) != nil
    }

    /// What was asked for and hasn't been done. A screenshot from before may be the one to send.
    func missing(took: Bool, sent: Bool, derived: Bool = true) -> (kind: String, hint: String, spoken: String)? {
        func hint(_ what: String, _ kind: String) -> String { "\(what) yet. Do it with \(kind). Only if that step fails, reply done and say what went wrong." }
        if derivative, !derived { return ("derivative", hint("The derivative has not been graphed", "derivative"), "I didn't graph the derivative") }
        if send, !sent { return ("send", hint("The screenshot has not been sent", "send"), "I didn't send the screenshot") }
        if screenshot, !send, !took { return ("screenshot", hint("No screenshot has been taken", "screenshot"), "I didn't take a screenshot") }
        return nil
    }
}
