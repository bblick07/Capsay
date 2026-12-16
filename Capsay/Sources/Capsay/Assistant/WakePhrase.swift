import Foundation

/// Finds "Hey Jarvis" at the start of what was heard and returns what follows.
enum WakePhrase {
    private static let calls: Set<String> = ["hey", "hi", "hello", "ok", "okay", "yo", "hay", "a"]

    /// Nil when it was not called; "" when only the name was said.
    static func match(_ heard: String, name: String) -> String? {
        let wanted = sound(name)
        guard !wanted.isEmpty else { return nil }
        let words = heard.split(whereSeparator: \.isWhitespace).map(String.init)
        func clean(_ s: String) -> String { s.lowercased().filter(\.isLetter) }
        for i in words.indices.prefix(3) {
            guard alike(sound(words[i]), wanted) else { continue }
            let before = words[..<i].map(clean)
            // Either called by name with "hey", or the name alone opens the sentence exactly.
            let called = before.count == 1 && calls.contains(before[0]) || before.count == 2 && before.allSatisfy(calls.contains)
            guard called || i == 0 && clean(words[0]) == clean(name) else { continue }
            let rest = words[(i + 1)...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?-"))
            return rest
        }
        return nil
    }

    private static func sound(_ s: String) -> [UInt8] { HardWords.sounds(Array(s.lowercased().utf8.filter { (97...122).contains($0) })) }

    private static func alike(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        let n = Double(max(a.count, b.count, 1))
        return (HardWords.distance(a, b, limit: n) ?? n) / n <= 0.2
    }
}
