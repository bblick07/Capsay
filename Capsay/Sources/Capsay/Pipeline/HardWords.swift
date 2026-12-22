import AppKit

/// Repairs rare words that speech recognition spelled by ear: "onomonopea" -> "onomatopoeia".
///
/// Only touches words the Mac's spell checker rejects, and only when one dictionary word
/// clearly sounds the same. Real words, names it knows, vocabulary terms, web addresses
/// and anything with digits or inner capitals are left alone.
enum HardWords {
    private static let minimumLength = 6
    private static let maximumDistance = 0.10
    /// Long words carry more evidence, so a looser match is still unmistakable.
    private static let longWord = 10, maximumDistanceLong = 0.162
    private static let margin = 0.03
    /// When the spell checker independently suggests the same word.
    private static let maximumDistanceAgreed = 0.17

    private static func limit(_ length: Int) -> Double { length >= longWord ? maximumDistanceLong : maximumDistance }
    private static let list = URL(fileURLWithPath: "/usr/share/dict/words")

    /// `capitalized` also allows words starting with a capital, which may be names.
    static func repair(_ text: String, capitalized: Bool, keeping vocabulary: [String]) async -> String {
        let keep = Set(vocabulary.flatMap { $0.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init) })
        let words = candidates(in: text, capitalized: capitalized, keep: keep)
        guard !words.isEmpty else { return text }
        let unknown = await MainActor.run { words.filter { misspelled(String(text[$0])) } }
        guard !unknown.isEmpty else { return text }
        var result = text
        for range in unknown.reversed() {
            let word = String(text[range])
            let guesses = await MainActor.run { suggestions(word) }
            // "iphone", "hermione": a known name in other capitals, not a misheard word.
            if guesses.contains(where: { $0 != word && $0.lowercased() == word.lowercased() && $0 != $0.lowercased() }) { continue }
            let options = await Task.detached { soundalikes(word.lowercased()) }.value
            // The word list holds many obsolete entries; keep only words the spell checker also knows.
            let real = await MainActor.run { options.filter { !misspelled($0.word) } }
            guard let best = pick(real, length: word.count, agreed: guesses.first?.lowercased()) else { continue }
            result.replaceSubrange(range, with: word.first!.isUppercase && range.lowerBound == text.startIndex ? best.capitalized : best)
        }
        return result
    }

    static func candidates(in text: String, capitalized: Bool, keep: Set<String>) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard !text[i].isWhitespace else { i = text.index(after: i); continue }
            var j = i
            while j < text.endIndex, !text[j].isWhitespace { j = text.index(after: j) }
            let chunk = text[i..<j]
            let trim = chunk.drop { !$0.isLetter }
            if let last = trim.lastIndex(where: \.isLetter) {
                let word = trim[trim.startIndex...last]
                // Letters only: no addresses, apostrophes, hyphens, digits.
                if word.count >= minimumLength, word.allSatisfy({ $0.isLetter && $0.isASCII }),
                   word.dropFirst().allSatisfy(\.isLowercase), !keep.contains(word.lowercased()),
                   capitalized || word.first!.isLowercase { ranges.append(word.startIndex..<word.endIndex) }
            }
            i = j
        }
        return ranges
    }

    @MainActor static func misspelled(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).length > 0
    }

    @MainActor static func suggestions(_ word: String) -> [String] {
        NSSpellChecker.shared.guesses(
            forWordRange: NSRange(location: 0, length: word.utf16.count), in: word, language: "en", inSpellDocumentWithTag: 0) ?? []
    }

    struct Option { let word: String; let distance: Double }

    static func pick(_ options: [Option], length: Int, agreed: String?) -> String? {
        let sorted = options.sorted { $0.distance < $1.distance }
        guard let best = sorted.first, best.distance <= (agreed == best.word ? maximumDistanceAgreed : limit(length)) else { return nil }
        // A rival that is not just another form of the same word makes it a guess, so do nothing.
        let stem = best.word.prefix(max(4, best.word.count - 3))
        if let rival = sorted.dropFirst().first(where: { !$0.word.hasPrefix(stem) }), rival.distance - best.distance < margin { return nil }
        return best.word
    }

    /// Scans the word list without loading it; tens of milliseconds, and only for an unknown word.
    static func soundalikes(_ word: String) -> [Option] {
        guard word.utf8.count > 1, let data = try? Data(contentsOf: list, options: .alwaysMapped) else { return [] }
        let target = sounds(Array(word.utf8))
        var found: [Option] = []
        let opens = (Array(word.utf8)[0], Array(word.utf8)[1])
        let lock = NSLock()
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            // Cut at line ends, one piece per core.
            let parts = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
            let edges = (0...parts).map { k -> Int in
                var at = bytes.count * k / parts
                while at > 0, at < bytes.count, bytes[at - 1] != 10 { at += 1 }
                return at
            }
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var near: [Option] = []
                var start = edges[part]
                for i in edges[part]..<edges[part + 1] where bytes[i] == 10 {
                    let n = i - start
                    if n >= minimumLength - 1, n >= 2, abs(n - word.utf8.count) <= 4, bytes[start] >= 97, // lowercase entries only: no names
                       // Same opening sound, give or take a vowel: skips most of the list before copying anything.
                       opening(bytes[start], bytes[start + 1], opens.0, opens.1) {
                        let entry = Array(UnsafeBufferPointer(rebasing: bytes[start..<i]))
                        let s = sounds(entry)
                        let limit = (max(Self.limit(word.utf8.count), maximumDistanceAgreed) + margin) * Double(max(s.count, target.count))
                        if abs(s.count - target.count) <= 3, let d = distance(target, s, limit: limit) {
                            near.append(Option(word: String(decoding: entry, as: UTF8.self), distance: d / Double(max(s.count, target.count))))
                        }
                    }
                    start = i + 1
                }
                lock.withLock { found += near }
            }
        }
        // The pieces finish in any order; ties must not depend on which was first.
        found.sort { $0.word < $1.word }
        return found
    }

    // MARK: Sound

    private static let vowels = Set("aeiou".utf8)

    private static func opening(_ a: UInt8, _ a2: UInt8, _ b: UInt8, _ b2: UInt8) -> Bool {
        if a == b || (vowels.contains(a) && vowels.contains(b)) { return true }
        func sound(_ x: UInt8, _ y: UInt8) -> UInt8 {
            switch (Character(UnicodeScalar(x)), Character(UnicodeScalar(y))) {
            case ("p", "h"): return UInt8(ascii: "f")
            case ("p", "n"), ("k", "n"), ("g", "n"), ("m", "n"): return UInt8(ascii: "n")
            case ("p", "s"), ("c", "e"), ("c", "i"), ("c", "y"), ("z", _), ("x", _): return UInt8(ascii: "s")
            case ("p", "t"): return UInt8(ascii: "t")
            case ("w", "r"): return UInt8(ascii: "r")
            case ("c", _), ("q", _): return UInt8(ascii: "k")
            default: return x
            }
        }
        if sound(a, a2) == sound(b, b2) { return true }
        return (a == UInt8(ascii: "h") && vowels.contains(b)) || (b == UInt8(ascii: "h") && vowels.contains(a))
    }

    /// Rough pronunciation: S is "sh", C is "ch", doubled letters collapse.
    static func sounds(_ w: [UInt8]) -> [UInt8] {
        func at(_ i: Int) -> UInt8 { i >= 0 && i < w.count ? w[i] : 0 }
        func has(_ i: Int, _ s: StaticString) -> Bool {
            let n = s.utf8CodeUnitCount
            guard i + n <= w.count else { return false }
            for k in 0..<n where w[i + k] != s.utf8Start[k] { return false }
            return true
        }
        var out: [UInt8] = []
        out.reserveCapacity(w.count + 2)
        func add(_ s: StaticString) { for k in 0..<s.utf8CodeUnitCount where out.last != s.utf8Start[k] { out.append(s.utf8Start[k]) } }
        var i = 0
        while i < w.count {
            let c = Character(UnicodeScalar(w[i]))
            if i == 0, has(0, "pn") || has(0, "ps") || has(0, "pt") || has(0, "kn") || has(0, "gn") || has(0, "wr") || has(0, "mn") { i += 1; continue }
            if has(i, "tious") || has(i, "cious") || has(i, "xious") { add(c == "x" ? "kSus" : "Sus"); i += 5; continue }
            if has(i, "tion") || has(i, "sion") { add("Sun"); i += 4; continue }
            if has(i, "sch") { add("sk"); i += 3; continue }
            if has(i, "ph") { add("f"); i += 2; continue }
            if has(i, "th") { add("t"); i += 2; continue }
            if has(i, "sh") { add("S"); i += 2; continue }
            if has(i, "ch") { add(i == 0 || "rl".utf8.contains(at(i + 2)) ? "k" : "C"); i += 2; continue }
            if has(i, "ck") { add("k"); i += 2; continue }
            if has(i, "qu") { add("kw"); i += 2; continue }
            if has(i, "gh") { add(i == 0 ? "g" : ""); i += 2; continue }
            if has(i, "rh") { add("r"); i += 2; continue }
            if has(i, "oe") || has(i, "ae") { add("e"); i += 2; continue }
            switch c {
            case "c": add("eiy".utf8.contains(at(i + 1)) ? "s" : "k")
            case "q": add("k")
            case "x": add(i == 0 ? "s" : "ks")
            case "y": add("i")
            case "z": add("s")
            case "h": break
            case "j": add("j")
            case "a"..."z": if out.last != w[i] { out.append(w[i]) }
            default: break
            }
            i += 1
        }
        if w.count > 4, w.last == UInt8(ascii: "e"), out.last == UInt8(ascii: "e") { out.removeLast() }
        return out
    }

    private static let close: Set<[UInt8]> = Set(["td", "bp", "sS", "fv", "kg", "mn", "SC", "jS", "Ck", "tS", "kS", "jg", "uw", "rl"].flatMap { p in
        let u = Array(p.utf8); return [u, [u[1], u[0]]] })

    private static func cost(_ a: UInt8, _ b: UInt8) -> Double {
        if a == b { return 0 }
        switch (vowels.contains(a), vowels.contains(b)) {
        case (true, true): return 0.35
        case (false, false): return close.contains([a, b]) ? 0.45 : 1
        default: return 1
        }
    }

    /// Weighted edit distance; nil once it must exceed `limit`.
    static func distance(_ a: [UInt8], _ b: [UInt8], limit: Double) -> Double? {
        var row = [0.0]
        for c in b { row.append(row.last! + gap(c)) }
        for x in a {
            var next = [row[0] + gap(x)]
            var low = next[0]
            for (j, y) in b.enumerated() {
                let v = min(row[j] + cost(x, y), row[j + 1] + gap(x), next[j] + gap(y))
                next.append(v)
                low = min(low, v)
            }
            if low > limit { return nil }
            row = next
        }
        return row.last! <= limit ? row.last! : nil
    }

    private static func gap(_ c: UInt8) -> Double { vowels.contains(c) ? 0.4 : 0.9 }
}
