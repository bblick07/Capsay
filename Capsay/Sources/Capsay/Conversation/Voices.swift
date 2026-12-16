import AVFoundation

/// The English voices installed on this Mac.
struct VoiceOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let language: String
    let quality: Int // 1 standard, 2 enhanced, 3 premium

    var title: String {
        let region = Locale.current.localizedString(forRegionCode: String(language.suffix(2))) ?? language
        return "\(name) (\(quality == 3 ? "Premium" : quality == 2 ? "Enhanced" : "Standard"), \(region))"
    }
}

enum Voices {
    static let sample = "Hi, this is how I sound. I can answer questions, open apps, and keep the conversation going."

    /// Best first. Takes about a tenth of a second, so call it off the main thread.
    static func installed(british: Bool) -> [VoiceOption] {
        usable().sorted { rank($0, british) > rank($1, british) }
            .map { VoiceOption(id: $0.identifier, name: cleanName($0.name), language: $0.language, quality: $0.quality.rawValue) }
    }

    /// The picked voice if it is still installed, otherwise the best one.
    static func chosen(_ id: String, british: Bool) -> AVSpeechSynthesisVoice? {
        if !id.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: id) { return voice }
        return usable().max { rank($0, british) < rank($1, british) }
    }

    /// AVSpeechUtterance's scale runs 0...1 with 0.5 as normal; small steps there are large to the ear.
    static func rate(_ speed: Double) -> Float {
        let normal = AVSpeechUtteranceDefaultSpeechRate
        return min(max(normal + Float(speed - 1) * 0.28, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    static func cleanName(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s*\((?:Premium|Enhanced)\)$"#, with: "", options: .regularExpression)
    }

    private static func usable() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en") && $0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice])
                // Robotic by design: the 1980s voices and the Eloquence set made for fast screen reading.
                && !$0.identifier.hasPrefix("com.apple.speech.synthesis.voice.") && !$0.identifier.contains(".eloquence.")
        }
    }

    /// A British man first if asked for; then quality, the user's own region, and the system's default voice.
    private static func rank(_ v: AVSpeechSynthesisVoice, _ british: Bool) -> (Int, Int, Int, Int) {
        let region = Locale.current.language.languageCode?.identifier == "en" ? Locale.current.identifier(.bcp47) : "en-US"
        let butler = british && v.language == "en-GB" && v.gender == .male ? 1 : 0
        return (butler, v.quality.rawValue, v.language == region ? 2 : v.language == "en-US" ? 1 : 0, v.name.hasPrefix("Samantha") ? 1 : 0)
    }
}

/// Speaks a short sample for the Settings window.
@MainActor
final class VoicePreview {
    private let synthesizer = AVSpeechSynthesizer()

    func play(_ id: String, speed: Double, pitch: Double, british: Bool) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: Voices.sample)
        utterance.voice = Voices.chosen(id, british: british)
        utterance.pitchMultiplier = Float(pitch)
        utterance.rate = Voices.rate(speed)
        synthesizer.speak(utterance)
    }
}
