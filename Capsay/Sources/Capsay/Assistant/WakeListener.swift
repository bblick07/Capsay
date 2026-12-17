import AppKit

/// Listens for the name with the speech model that is already loaded, so it costs no extra
/// memory. Only stretches of speech are transcribed, on this Mac; anything that does not
/// start with the name is dropped at once and never stored, logged or sent.
@MainActor
final class WakeListener {
    private static let tick = 0.05
    private static let longest = 12.0 // a call to the assistant is short; longer is conversation

    var name: () -> String = { "Jarvis" }
    /// False while something else is using the microphone or Capsay is speaking.
    var mayListen: () -> Bool = { false }
    var transcribe: ([Float]) async -> String = { _ in "" }
    /// Called with whatever followed the name.
    var onWake: (String) -> Void = { _ in }
    /// Called as soon as the name is heard, while the person is still talking.
    var onHeardName: () -> Void = {}
    private var peek: Task<Void, Never>?
    private var peeked = false

    private let recorder = AudioRecorder()
    private var timer: Timer?
    private var endpointer = SpeechEndpointer()
    private var roomFloor: Double?
    private var open = false, checking = false
    private var speech = 0.0, sinceTrim = 0.0

    var isOn: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        close()
    }

    /// Frees the microphone right away, for a dictation that is about to start.
    func yield() { close() }

    private func close() {
        guard open else { return }
        open = false
        Task { _ = await recorder.stop() }
    }

    private func step() {
        guard !checking else { return }
        guard mayListen() else { return close() }
        guard open else {
            open = true
            begin()
            recorder.start { [weak self] error in if error != nil { self?.open = false } }
            return
        }
        guard let rms = recorder.takeLoudness() else { return }
        switch endpointer.update(rms: rms, dt: Self.tick) {
        case .waiting:
            speech = 0
            roomFloor = endpointer.floor
            sinceTrim += Self.tick
            if sinceTrim >= 1 { sinceTrim = 0; recorder.keepLast(seconds: 1.0) }
        case .speaking:
            speech += Self.tick
            // Don't wait for the sentence to end to show it was heard.
            if !peeked, speech >= 0.6 {
                peeked = true
                peek = Task {
                    let samples = await recorder.snapshot()
                    guard samples.count > 4000 else { return }
                    let heard = await transcribe(samples)
                    if !Task.isCancelled, timer != nil, WakePhrase.match(heard, name: name()) != nil { onHeardName() }
                }
            }
            if speech > Self.longest { restart() } // not talking to us
        case .ended:
            check()
        }
    }

    private func begin() {
        endpointer = SpeechEndpointer(floor: roomFloor, answering: true)
        speech = 0
        sinceTrim = 0
        peeked = false
    }

    private func restart() {
        begin()
        recorder.keepLast(seconds: 0.2)
    }

    private func check() {
        checking = true
        Task {
            let samples = await recorder.stop()
            open = false
            defer { checking = false }
            await peek?.value // one transcription at a time
            guard timer != nil, mayListen() else { return }
            let heard = await transcribe(samples)
            guard timer != nil, let rest = WakePhrase.match(heard, name: name()) else { return }
            onWake(rest)
        }
    }
}

/// While a reply is being read aloud, listens for someone cutting in.
///
/// Without headphones the microphone also hears the reply, so only a clear stop word that
/// is not part of the reply counts. With headphones anything said counts.
@MainActor
final class InterruptListener {
    var isSpeaking: () -> Bool = { false }
    var spokenText: () -> String = { "" }
    var name: () -> String = { "Jarvis" }
    var transcribe: ([Float]) async -> String = { _ in "" }
    var onInterrupt: () -> Void = {}

    private let recorder = AudioRecorder()
    private var task: Task<Void, Never>?

    var isOn: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self else { return }
                if self.isSpeaking() { await self.watch() }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        Task { _ = await recorder.stop() }
    }

    private func watch() async {
        let started: Bool = await withCheckedContinuation { c in recorder.start { c.resume(returning: $0 == nil) } }
        guard started else { return }
        let headphones = AudioOutput.isPrivate
        while isSpeaking(), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(700))
            guard isSpeaking(), !Task.isCancelled else { break }
            recorder.keepLast(seconds: 2.4)
            let samples = await recorder.snapshot()
            guard samples.count > 8000 else { continue }
            let heard = await transcribe(samples)
            if Self.interrupts(heard, spoken: spokenText(), name: name(), headphones: headphones) {
                _ = await recorder.stop()
                onInterrupt()
                return
            }
        }
        _ = await recorder.stop()
    }

    private static let stops: Set<String> = ["stop", "wait", "quiet", "enough", "cancel", "pause", "shush", "silence"]
    private static let phrases = ["hold on", "shut up", "never mind", "hang on", "that's enough", "be quiet", "okay okay", "one second"]

    static func interrupts(_ heard: String, spoken: String, name: String, headphones: Bool) -> Bool {
        let h = ClickTarget.normalize(heard), s = ClickTarget.normalize(spoken)
        guard !h.isEmpty else { return false }
        let words = h.split(separator: " ").map(String.init), own = Set(s.split(separator: " ").map(String.init))
        if words.contains(where: { stops.contains($0) && !own.contains($0) }) { return true }
        if phrases.map(ClickTarget.normalize).contains(where: { h.contains($0) && !s.contains($0) }) { return true }
        let called = ClickTarget.normalize(name)
        if !called.isEmpty, !own.contains(called), words.contains(called) { return true }
        guard headphones else { return false }
        // Nothing of the reply reaches the microphone: two real words are someone talking.
        return words.filter { $0.count > 1 && !["um", "uh", "hmm", "mm"].contains($0) }.count >= 2
    }
}
