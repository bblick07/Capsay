/// Recognizes Command tapped twice on its own. Any other key, modifier or click in between
/// means it was part of a shortcut.
struct DoubleTap {
    private static let longestPress = 0.28, longestGap = 0.35

    private var downAt: Double?
    private var firstTapEnded: Double?

    /// `alone` is true when Command is the only modifier now held. `clickedAt` is the last mouse click.
    mutating func command(down: Bool, alone: Bool, at now: Double, clickedAt: Double) -> Bool {
        if down {
            guard alone else { reset(); return false }
            if let end = firstTapEnded, now - end > Self.longestGap || clickedAt >= end { firstTapEnded = nil }
            downAt = now
            return false
        }
        guard let start = downAt, now - start <= Self.longestPress, clickedAt < start else { reset(); return false }
        downAt = nil
        if firstTapEnded != nil { firstTapEnded = nil; return true }
        firstTapEnded = now
        return false
    }

    /// Another key or modifier was used.
    mutating func reset() { downAt = nil; firstTapEnded = nil }
}
