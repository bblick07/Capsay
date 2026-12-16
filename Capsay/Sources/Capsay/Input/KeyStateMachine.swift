/// Decides what each Caps Lock (F18) and Esc event means.
///
/// A press is classified once, on key-down, and keeps that meaning until its
/// key-up. Adding or letting go of Shift in the middle therefore never turns a
/// toggle into a dictation or the other way round.
struct KeyStateMachine {
    enum Key { case trigger, escape }
    enum Action: Equatable { case press, release, toggleConversation, toggleHandsFree, escape }
    struct Outcome: Equatable { var action: Action?; var consume: Bool }

    private enum Hold { case none, talk, chord }
    private var hold = Hold.none
    private var escapeHeld = false // swallowed its key-down, so swallow its key-up

    mutating func handle(
        _ key: Key, down: Bool, isRepeat: Bool, shift: Bool, command: Bool = false, otherModifiers: Bool, conversationOpen: Bool
    ) -> Outcome {
        switch (key, down) {
        case (.trigger, true):
            guard !isRepeat, hold == .none else { return Outcome(action: nil, consume: true) }
            hold = shift ? .chord : .talk
            return Outcome(action: shift ? (command ? .toggleHandsFree : .toggleConversation) : .press, consume: true)

        case (.trigger, false):
            let ended = hold
            hold = .none
            return Outcome(action: ended == .talk ? .release : nil, consume: true)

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
        defer { hold = .none; escapeHeld = false }
        return hold == .talk ? .release : nil
    }
}
