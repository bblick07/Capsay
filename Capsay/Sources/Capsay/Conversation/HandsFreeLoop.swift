import AppKit

/// Keeps a conversation going without the key: listen, notice the end of a sentence,
/// answer, listen again. The microphone is closed while Capsay thinks, acts or speaks,
/// so it never hears itself. With "Talk during tasks" on, it stays open while a task works.
@MainActor
final class HandsFreeLoop {
    /// What the loop needs from the app.
    struct Actions {
        var canListen: () -> Bool          // the conversation is ready for a turn
        var isSpeaking: () -> Bool         // a reply is being read aloud
        var isAnswering: () -> Bool        // a yes-or-no card is up
        var isRecording: () -> Bool        // a hands-free recording is open
        var begin: () -> Void
        var finish: () -> Void             // send what was said
        var abandon: () -> Void            // drop the recording
        var speechBegan: () -> Void
        var trim: () -> Void
        var loudness: () -> Double?
        var idle: () -> Void               // nobody spoke for a long time
    }

    private static let tick = 0.05
    /// Seconds without speech before it switches itself off.
    var idleLimit = 120.0
    private let actions: Actions
    private var timer: Timer?
    private var endpointer = SpeechEndpointer()
    private var settle = 0.0, waiting = 0.0, sinceTrim = 0.0
    private var roomFloor: Double?

    var isOn: Bool { timer != nil }
    /// Someone is in the middle of saying something.
    var isHearing: Bool { isOn && actions.isRecording() && endpointer.state == .speaking }

    init(actions: Actions) { self.actions = actions }

    func start() {
        guard timer == nil else { return }
        settle = 0
        waiting = 0
        roomFloor = nil
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step(Self.tick) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stillHere() { waiting = 0 }

    func stop() {
        timer?.invalidate()
        timer = nil
        if actions.isRecording() { actions.abandon() }
    }

    func step(_ dt: Double) {
        guard actions.isRecording() else {
            // Let the tail of a spoken reply fade. Otherwise listen at once: people answer quickly.
            settle = actions.isSpeaking() ? 0.3 : max(0, settle - dt)
            if actions.canListen(), settle == 0 {
                endpointer = SpeechEndpointer(floor: roomFloor, answering: actions.isAnswering())
                sinceTrim = 0
                actions.begin()
            }
            return
        }
        guard let rms = actions.loudness() else { return } // microphone still opening
        let before = endpointer.state
        switch endpointer.update(rms: rms, dt: dt) {
        case .waiting:
            waiting += dt
            roomFloor = endpointer.floor
            sinceTrim += dt
            if sinceTrim >= 1 { sinceTrim = 0; actions.trim() }
            if waiting >= idleLimit { actions.idle() }
        case .speaking:
            waiting = 0
            if before == .waiting { actions.speechBegan() }
        case .ended:
            waiting = 0
            actions.finish()
        }
    }
}
