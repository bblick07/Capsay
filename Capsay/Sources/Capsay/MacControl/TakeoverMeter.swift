import AppKit

/// How much of the person's own input it takes to pause a task: a deliberate hand on the mouse,
/// not a bumped desk.
enum TakeoverMeter {
    /// Points of pointer travel, added up while a task runs.
    static let threshold: CGFloat = 60

    /// Clicks, scrolls and keys count as a full takeover at once; moves count by distance.
    static func weight(of type: NSEvent.EventType, dx: CGFloat, dy: CGFloat) -> CGFloat {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged: return hypot(dx, dy)
        default: return threshold + 1
        }
    }

    /// Only movement in the last second counts: a resting finger on the trackpad drifts a little
    /// all the time, and over a long task that used to add up to a false "you moved the mouse".
    struct Recent {
        static let window: TimeInterval = 1.0
        private var moves: [(at: Date, amount: CGFloat)] = []

        /// Adds one event; true once the last second's input is a real takeover.
        mutating func add(_ amount: CGFloat, at time: Date = Date()) -> Bool {
            moves.append((time, amount))
            moves.removeAll { time.timeIntervalSince($0.at) > Self.window }
            return moves.reduce(0) { $0 + $1.amount } > TakeoverMeter.threshold
        }

        mutating func reset() { moves = [] }
    }
}
