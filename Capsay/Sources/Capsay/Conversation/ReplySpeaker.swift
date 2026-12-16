import AVFoundation

/// Reads a reply aloud sentence by sentence with an Apple voice while it is still streaming in.
@MainActor
final class ReplySpeaker {
    private let synthesizer = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var pending = ""
    private var inCode = false
    /// The last things said aloud, to tell them apart from someone else talking.
    private(set) var recent: [String] = []

    var isSpeaking: Bool { synthesizer.isSpeaking }
    nonisolated(unsafe) static var silent = false

    /// Forgets the voice, so the next reply uses the current choice and any new download.
    func refreshVoice() { voice = nil }

    /// Picks the voice off the main thread (it takes about a tenth of a second), so the first
    /// reply doesn't wait for it.
    func prepareVoice() {
        guard voice == nil else { return }
        let id = Settings.shared.voiceID, british = Settings.shared.butler
        Task {
            let chosen = await Task.detached(priority: .userInitiated) { Voices.chosen(id, british: british)?.identifier }.value
            if voice == nil, let chosen { voice = AVSpeechSynthesisVoice(identifier: chosen) }
        }
    }

    func add(_ text: String) {
        pending += text
        while let cut = Self.sentenceEnd(in: pending) {
            say(String(pending[..<cut]))
            pending = String(pending[cut...])
        }
    }

    func finish() {
        say(pending)
        pending = ""
        inCode = false
    }

    func stop() {
        pending = ""
        inCode = false
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func say(_ raw: String) {
        // Code is for reading. A fence can open in one piece and close in a later one.
        var spoken = ""
        for (i, part) in raw.components(separatedBy: "```").enumerated() {
            if i > 0 { inCode.toggle() }
            if !inCode { spoken += part }
        }
        let text = Self.plain(spoken)
        guard !text.isEmpty else { return }
        recent = (recent + [text]).suffix(4)
        let utterance = AVSpeechUtterance(string: text)
        if voice == nil { voice = Voices.chosen(Settings.shared.voiceID, british: Settings.shared.butler) }
        utterance.voice = voice
        utterance.pitchMultiplier = Float(Settings.shared.voicePitch)
        utterance.rate = Voices.rate(Settings.shared.voiceSpeed)
        if Self.silent { utterance.volume = 0 } // stress tests: everything runs, nothing is heard
        synthesizer.speak(utterance)
    }

    /// End of the first complete sentence or line, needing whitespace after it so "3.5" stays whole.
    static func sentenceEnd(in text: String) -> String.Index? {
        var i = text.startIndex
        while i < text.endIndex {
            let next = text.index(after: i)
            if text[i].isNewline { return next }
            if ".!?".contains(text[i]), next < text.endIndex, text[next].isWhitespace,
               text.distance(from: text.startIndex, to: i) >= 12 { return next }
            i = next
        }
        return nil
    }

    /// Removes Markdown marks and emoji, which would otherwise be read out.
    static func plain(_ text: String) -> String {
        var t = text
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*(#{1,6}|[-*+•])\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[*_`~]{1,3}"#, with: "", options: .regularExpression)
        t.unicodeScalars.removeAll { ($0.properties.isEmojiPresentation || $0.value == 0xFE0F) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
