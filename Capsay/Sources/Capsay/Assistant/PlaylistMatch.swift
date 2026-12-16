import Foundation

/// Finds which saved playlist was meant, allowing for a misheard name ("card" for "car").
enum PlaylistMatch {
    static func key(_ name: String) -> String {
        ClickTarget.normalize(name).split(separator: " ").map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
            .filter { !["my", "the", "playlist", "album", "mix"].contains($0) }.joined(separator: " ")
    }

    /// Exact first; otherwise one saved name that sounds alike, with nothing else close.
    static func find(_ spoken: String, in saved: [String]) -> String? {
        let want = key(spoken)
        if saved.contains(want) { return want }
        func sound(_ s: String) -> [UInt8] { HardWords.sounds(Array(s.utf8.filter { (97...122).contains($0) })) }
        let target = sound(want)
        guard target.count >= 2 else { return nil }
        let scored = saved.map { name -> (String, Double) in
            let s = sound(name), n = Double(max(s.count, target.count, 1))
            return (name, (HardWords.distance(target, s, limit: n) ?? n) / n)
        }.sorted { $0.1 < $1.1 }
        guard let best = scored.first, best.1 <= 0.26, scored.count < 2 || scored[1].1 - best.1 >= 0.06 else { return nil }
        return best.0
    }
}
