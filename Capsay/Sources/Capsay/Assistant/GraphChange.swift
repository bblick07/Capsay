import Foundation

/// "Actually make it radius 4", "move it up 3", "add another one with slope 2": what is said about the graph
/// Capsay made last. The model says what the graph is after the change; Capsay writes it over the old one.
enum GraphChange {
    enum Result: Equatable { case change(String, shape: String?), add(String, shape: String?), other }

    private static func has(_ text: String, _ pattern: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }

    private static let lead = #"^\W*(?:(?:ok|okay|yo|hey|now|so|and|then|please|alright|also|actually|no|wait|but|can you|could you|would you|i want you to|let's)[,.]?\s+)*"#
    private static let things = #"radius|diameter|cent(?:er|re)|vertex|slope|intercept|circle|ellipse|oval|parabola|line|curve|heart|graph|function|equation|formula|height|width|size"#

    /// Words that could be about the last graph. The model still has the last word.
    static func mayBe(_ said: String, isShape: Bool) -> Bool {
        let text = split(said).change
        // "Make it bigger" zooms the page, unless there is a circle to make bigger.
        if PhraseBook.match(text) != nil, !(isShape && has(text, #"\b(?:it|that)\s+(?:a (?:bit|little)\s+)?(?:bigger|larger|smaller)\b"#)) { return false }
        if has(text, #"\bderivative|\bintegral|\bscreen|\bwindow\b|\btabs?\b|\bvolume\b|\bpage\b|\bmode\b|\bturn (?:it|that|this) (?:up|down|off|on)\b|^\W*(?:what|how|why|when|who|where|is|are|do|does|did)\b"#) { return false }
        let verb = lead + #"(?:make|change|move|shift|slide|set|turn|flip|reflect|rotate|stretch|shrink|widen|narrow|double|halve|center|put|give|use|graph|plot|draw|do|add|try)\b"#
        return has(text, verb + #".*\b(?:it|its|it's|that|this|one|ones|instead|\#(things)|the\s+-?\d+)\b"#) || has(text, lead + #"(?:(?:the|its|a|with)\s+)?(?:\#(things)|bigger|smaller|wider|narrower|steeper|higher|lower)\b"#)
    }

    /// "Graph a circle with radius 3" is a new one; "graph it with radius 3 instead" is not.
    static func refersBack(_ text: String) -> Bool { has(text, #"\b(?:it|its|it's|that|this|instead|another|one)\b"#) }

    /// A line that isn't the last one, which Capsay can't get back to.
    static func anotherLine(_ text: String) -> Bool { has(text, #"\b(?:first|second|third|other|both|all|previous|top)\s+(?:one|ones|two|graphs?|\#(things))s?\b|\bboth\b"#) }

    /// Desmos names every line of its list by number, then reads out what it holds: "Expression 2: y equals 5 x".
    static func line(_ name: String) -> (number: Int, held: String)? {
        guard let r = name.range(of: #"^\D{2,30}\d+\s?[::]\s*"#, options: .regularExpression),
              let d = name[r].range(of: #"\d+"#, options: .regularExpression), let number = Int(name[d]) else { return nil }
        return (number, String(name[r.upperBound...]))
    }

    /// Whether what a line reads out can be the formula. It says "squared" for a 2, so only the digits it says are compared.
    static func reads(_ held: String, as formula: String) -> Bool {
        func digits(_ s: String) -> Set<String> {
            Set(s.split { !($0.isASCII && $0.isNumber) && $0 != "." }.map { $0.trimmingCharacters(in: ["."]) }.filter { !$0.isEmpty })
        }
        let said = digits(held), written = digits(formula)
        return !held.isEmpty && said.isSubset(of: written) && written.subtracting(["2", "3"]).isSubset(of: said)
    }

    static func adds(_ text: String) -> Bool { has(text, #"\b(?:another|also|too|as well|add|second)\b"#) }

    /// What is left for a task once the graph is changed: "... then take a screenshot and send it to Sam".
    static func split(_ text: String) -> (change: String, rest: String?) {
        guard let r = text.range(of: #"(?i)[\s,.;]*(?:\b(?:and|then)\s+)*\b(?:take|grab|get|capture|send|text|share|screenshot)\b.*\bscreen ?(?:shot|cap)|[\s,.;]*(?:\b(?:and|then)\s+)*\bscreenshot\b"#, options: .regularExpression), r.lowerBound > text.startIndex else { return (text, nil) }
        let rest = text[r.lowerBound...].replacingOccurrences(of: #"(?i)^[\s,.;]*(?:(?:and|then)\s+)*"#, with: "", options: .regularExpression)
        return (String(text[..<r.lowerBound]), rest)
    }

    static func prompt(adding: Bool) -> String {
        """
        The user has a graph in Desmos and says something about it. Reply with ONE JSON object: \(adding ? "the one graph to add beside it" : "the whole graph after the change"), written as one of these:
        \(GraphShape.lines)
        {"a":"other"}  the words are not about the graph
        \(adding ? "Anything the user doesn't say about the new graph is as in the last one." : "Keep everything the user doesn't change exactly as it is. To move a shape, change only its at [X,Y]: right adds to X, left subtracts from X, up adds to Y, down subtracts from Y. Bigger with no number means twice the size, smaller means half. To move a formula f(x) up 3, add 3 at its end; to move it right 3, put (x-3) for every x.")
        """
    }

    static func ask(_ text: String, last: String, shape: String?, model: OllamaModel) async throws -> Result {
        let adding = adds(text)
        var format = GraphShape.format
        let other: [String: Any] = ["type": "object", "properties": ["a": ["type": "string", "enum": ["other"]]], "required": ["a"]]
        format["anyOf"] = (format["anyOf"] as? [Any] ?? []) + [other]
        let now = shape ?? "{\"formula\":\"\(SpokenMath.plain(last))\"}"
        var body: [String: Any] = [
            "model": model.name, "stream": false, "keep_alive": "30m", "format": format,
            "messages": [["role": "system", "content": prompt(adding: adding)], ["role": "user", "content": "The graph: \(now)\nThe user says: \"\(text)\""]],
            "options": ["num_ctx": ActionEngine.contextTokens, "num_predict": 120, "temperature": 0],
        ]
        if model.thinks { body["think"] = false }
        let (data, _) = try await OllamaClient.data(for: OllamaClient.request("api/chat", body, timeout: 60))
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let reply = (root["message"] as? [String: Any])?["content"] as? String,
              let item = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
              item["a"] as? String != "other", let equation = GraphShape.equation(item), let formula = SpokenMath.written(equation) else { return .other }
        // The same again is no change.
        if formula == last { return .other }
        let kept = item["a"] == nil ? nil : GraphShape.json(item)
        return adding ? .add(formula, shape: kept) : .change(formula, shape: kept)
    }
}
