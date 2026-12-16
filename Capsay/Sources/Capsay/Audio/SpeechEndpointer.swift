/// Notices when someone starts and stops talking, from loudness alone.
/// The threshold follows the room's background noise.
struct SpeechEndpointer {
    enum State: Equatable { case waiting, speaking, ended }

    /// Pause that ends a turn. Shorter cuts people off mid-thought.
    static let endSilence = 1.1
    /// Enough after a one-word answer.
    static let endSilenceForAnswer = 0.7
    private static let startVoice = 0.15
    private static let minimumVoice = 0.25
    private static let longest = 90.0

    private(set) var floor = 0.003
    private let knowsRoom: Bool
    private let pause: Double
    private var elapsed = 0.0
    private var voice = 0.0, silence = 0.0, total = 0.0, loudness = 0.0
    private(set) var state = State.waiting

    /// `floor` is the background level from the last turn: without it, the first moments go to
    /// learning the room, and someone who answers at once is taken for noise.
    init(floor: Double? = nil, answering: Bool = false) {
        knowsRoom = floor != nil
        pause = answering ? Self.endSilenceForAnswer : Self.endSilence
        if let floor { self.floor = floor }
    }

    mutating func update(rms: Double, dt: Double) -> State {
        elapsed += dt
        switch state {
        case .ended:
            break
        case .waiting:
            // Fall quickly to a quieter room, rise slowly so speech is not learned as noise.
            floor += (rms - floor) * (rms < floor ? 0.4 : !knowsRoom && elapsed < 0.3 ? 0.15 : 0.02)
            floor = min(max(floor, 0.0005), 0.02)
            if knowsRoom || elapsed > 0.2, rms > max(0.006, floor * 3) { voice += dt } else { voice = max(0, voice - dt * 0.7) }
            if voice >= Self.startVoice { state = .speaking; silence = 0; total = 0; loudness = rms }
        case .speaking:
            total += dt
            loudness = max(rms, loudness * 0.995)
            // Quiet relative to the room or to this speaker's own voice both count as silence.
            if rms > max(0.004, floor * 2, loudness * 0.04) { voice += dt; silence = 0 } else { silence += dt }
            if silence >= pause || total >= Self.longest {
                if voice >= Self.minimumVoice { state = .ended } else { state = .waiting; voice = 0 } // a click or cough
            }
        }
        return state
    }
}
