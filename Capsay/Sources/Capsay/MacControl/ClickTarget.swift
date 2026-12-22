import Foundation

/// What "click ..." refers to, and how well a label on screen matches it. Pure text.
struct ClickTarget: Equatable {
    enum Kind: Equatable { case label, input, video, result }
    var kind = Kind.label
    var index = 0          // for "second video"; -1 is the last
    var wanted: [String] = [] // ways to say it, best first
    var topic: [String] = [] // "a Minecraft video": the first video about that

    private static let ordinals = ["first": 0, "1st": 0, "top": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "fourth": 3, "4th": 3, "fifth": 4, "5th": 4,
                                   "sixth": 5, "seventh": 6, "eighth": 7, "ninth": 8, "tenth": 9, "last": -1]
    private static let numbers = ["one": 0, "two": 1, "three": 2, "four": 3, "five": 4, "six": 5, "1": 0, "2": 1, "3": 2, "4": 3, "5": 4, "6": 5]

    init(_ label: String) {
        let text = Self.normalize(label).replacingOccurrences(of: #"^the\s+"#, with: "", options: .regularExpression)
        let words = text.split(separator: " ").map(String.init)
        if words.count >= 2, ["a", "an", "any", "some"].contains(words[0]), ["video", "videos"].contains(words[words.count - 1]) {
            self.kind = .video; topic = Array(words.dropFirst().dropLast()); return
        }
        func kind(_ noun: String) -> Kind? {
            switch noun {
            case "video", "videos", "clip", "short": return .video
            case "result", "link", "article", "post", "item", "option", "one", "story": return .result
            default: return nil
            }
        }
        if let first = words.first, let n = Self.ordinals[first], words.count <= 4,
           let k = words.dropFirst().compactMap({ kind($0) }).first, words.dropFirst().allSatisfy({ kind($0) != nil || ["search", "youtube", "google", "page", "web"].contains($0) }) {
            self.kind = k; index = n; return
        }
        if words.count == 3, words[1] == "number", let k = kind(words[0]), let n = Self.numbers[words[2]] { self.kind = k; index = n; return }

        wanted = [text]
        let noun = text.replacingOccurrences(of: #"\s+(button|link|tab|checkbox|check box|icon|menu|option|video)$"#, with: "", options: .regularExpression)
        if noun != text, !noun.isEmpty { wanted.append(noun) }
        if let range = text.range(of: #"\s+(bar|box|field|input)$"#, options: .regularExpression) {
            self.kind = .input
            let name = String(text[..<range.lowerBound])
            wanted.append(name)
            if name.hasSuffix("search") { wanted.append("search") } // "youtube search bar"
        }
    }

    /// Lowercase words only: punctuation never matters to someone speaking.
    static func normalize(_ text: String) -> String {
        String(text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
            .map { $0.isLetter || $0.isNumber ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }

    /// 0 exact, 1 starts with, 2 whole phrase inside, 3 part of a word, 4 all the words in order
    /// with others between, 5 sounds alike. Nil when it does not match.
    static func rank(_ label: String, _ wanted: String) -> Int? {
        let t = normalize(label), w = wanted
        guard !t.isEmpty, !w.isEmpty else { return nil }
        if t == w { return 0 }
        if w == "skip", t == "skip navigation" || t.hasPrefix("skip to ") { return nil }
        if w.count < 3 { return nil } // too short to match loosely
        if (" " + t + " ").contains(" " + w + " ") { return t.hasPrefix(w) ? 1 : 2 }
        let want = w.split(separator: " ").map(String.init), have = t.split(separator: " ").map(String.init)
        if want.count == 1 { return t.contains(w) ? 3 : nil }
        func inOrder(_ same: (String, String) -> Bool) -> Int {
            var i = 0, hits = 0
            for word in want {
                if let at = have[i...].firstIndex(where: { same($0, word) }) { hits += 1; i = at + 1 }
                if i >= have.count { break }
            }
            return hits
        }
        if inOrder(==) == want.count { return 4 }
        guard want.count >= 3 else { return nil }
        func alike(_ a: String, _ b: String) -> Bool {
            if a == b { return true }
            let x = HardWords.sounds(Array(a.utf8)), y = HardWords.sounds(Array(b.utf8))
            let n = Double(max(x.count, y.count, 1))
            return a.count > 2 && b.count > 2 && (HardWords.distance(x, y, limit: n) ?? n) / n <= 0.2
        }
        // Three words in four may be right for a title that was slightly misheard.
        return Double(inOrder(alike)) / Double(want.count) >= 0.75 ? 5 : nil
    }

    /// One entry per video, whatever else is in the link.
    static func videoKey(_ url: String) -> String? {
        guard let parts = URLComponents(string: url) else { return nil }
        if parts.path == "/watch", let v = parts.queryItems?.first(where: { $0.name == "v" })?.value { return "v:" + v }
        for prefix in ["/shorts/", "/video/", "/videos/"] where parts.path.hasPrefix(prefix) && parts.path.count > prefix.count { return parts.path }
        if parts.host?.hasSuffix("vimeo.com") == true, parts.path.dropFirst().allSatisfy(\.isNumber), parts.path.count > 4 { return parts.path }
        return nil
    }
}
