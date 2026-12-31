/// Decides what each Caps Lock (F18) and Esc event means.
///
/// Shift and Caps Lock make a chord in either order, up to half a second apart. After that a
/// press keeps its meaning until its key-up: Shift added late never turns a dictation into a toggle.
struct KeyStateMachine {
    enum Key { case trigger, escape }
    enum Action: Equatable { case press, release, cancel, toggleConversation, toggleHandsFree, doubleTap, escape }
    struct Outcome: Equatable { var action: Action?; var consume: Bool }

    private enum Hold { case none, talk, chord }
    private var hold = Hold.none
    private var escapeHeld = false // swallowed its key-down, so swallow its key-up

    static let chordWindow = 0.5
    private var shiftAt: Double? // Shift pressed, and nothing typed since
    private var talkAt: Double?, talkUpAt: Double? // the last dictation press

    /// A quick tap, and a second one straight after it.
    private static let longestTap = 0.25, longestGap = 0.35
    private var tapEndedAt: Double?

    /// Another key was typed: that Shift was for it, and a tap before it stands alone.
    mutating func typed() { shiftAt = nil; tapEndedAt = nil }

    /// Shift went down by itself. Just after a dictation press (or a quick tap), that was a chord.
    mutating func shiftDown(command: Bool = false, now: Double) -> [Action] {
        let quick = talkAt.map { down in now - down <= Self.chordWindow && (talkUpAt.map { $0 - down < 0.3 } ?? (hold == .talk)) } ?? false
        guard quick else { shiftAt = now; return [] }
        talkAt = nil
        if hold == .talk { hold = .chord }
        return [.cancel, command ? .toggleHandsFree : .toggleConversation]
    }

    mutating func handle(
        _ key: Key, down: Bool, isRepeat: Bool, shift: Bool, command: Bool = false, otherModifiers: Bool, conversationOpen: Bool, now: Double = 0
    ) -> Outcome {
        switch (key, down) {
        case (.trigger, true):
            guard !isRepeat, hold == .none else { return Outcome(action: nil, consume: true) }
            let chord = shift || shiftAt.map { now - $0 <= Self.chordWindow } ?? false
            shiftAt = nil
            if chord || now - (tapEndedAt ?? -1) > Self.longestGap { tapEndedAt = nil }
            talkAt = chord ? nil : now
            talkUpAt = nil
            hold = chord ? .chord : .talk
            return Outcome(action: chord ? (command ? .toggleHandsFree : .toggleConversation) : .press, consume: true)

        case (.trigger, false):
            let ended = hold
            talkUpAt = now
            hold = .none
            guard ended == .talk else { return Outcome(action: nil, consume: true) }
            let second = tapEndedAt != nil
            tapEndedAt = nil
            if let down = talkAt, now - down < Self.longestTap {
                if second { return Outcome(action: .doubleTap, consume: true) }
                tapEndedAt = now
            }
            return Outcome(action: .release, consume: true)

        case (.escape, true):
            if escapeHeld { return Outcome(action: nil, consume: true) } // repeat after closing
            guard conversationOpen, !isRepeat, !shift, !otherModifiers else { return Outcome(action: nil, consume: false) }
            escapeHeld = true
            return Outcome(action: .escape, consume: true)

        case (.escape, false):
            defer { escapeHeld = false }
            return Outcome(action: nil, consume: escapeHeld)
        }
    }

    /// For sleep, user switch or shutdown, where the key-up will never arrive.
    mutating func reset() -> Action? {
        defer { hold = .none; escapeHeld = false; tapEndedAt = nil }
        return hold == .talk ? .release : nil
    }
}
