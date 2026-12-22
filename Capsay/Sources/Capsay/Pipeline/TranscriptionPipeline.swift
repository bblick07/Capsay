import Accelerate
import Foundation

struct PipelineResult: Sendable {
    var raw: String
    var text: String
    var sttMs: Double
    var cleanupMs: Double
    /// Set when cleanup was skipped or rejected and the raw transcript was used.
    var fallback: String?
    var totalMs: Double { sttMs + cleanupMs }
}

/// Owns both models and keeps them warm.
actor TranscriptionPipeline {
    private var speech: SpeechEngine?
    private var cleanup: CleanupEngine?

    func loadSpeech(_ model: STTModel, progress: @escaping ProgressFn) async throws {
        speech = nil // free the old model first
        let engine = try await SpeechEngines.load(model, progress: progress)
        try Task.checkCancellation()
        speech = engine
    }

    func loadCleanup(_ model: CleanupModel, styling: S1Styling, ollamaModel: String, progress: @escaping ProgressFn) async throws {
        cleanup = nil
        let engine = try await CleanupEngines.load(model, styling: styling, ollamaModel: ollamaModel, progress: progress)
        try Task.checkCancellation()
        cleanup = engine
    }

    enum Failure: LocalizedError {
        case notReady
        var errorDescription: String? { "The speech model is still loading." }
    }

    /// `namesMayChange` lets hard-word repair touch capitalized words, for questions rather than writing.
    func process(_ samples: [Float], vocabulary: [String], bypassCleanup: Bool, namesMayChange: @Sendable (String) -> Bool = { _ in false }) async throws -> PipelineResult {
        guard let speech else { throw Failure.notReady }
        let clock = ContinuousClock()
        let corrector = corrector(for: vocabulary)

        let began = clock.now
        // Trailing/leading silence is where Whisper invents text; skip silent recordings outright.
        guard Self.hasSpeech(samples) else {
            return PipelineResult(raw: "", text: "", sttMs: 0, cleanupMs: 0, fallback: "silence")
        }
        let heardText = corrector.apply(try await speech.transcribe(samples, vocabulary: vocabulary))
        let raw = await HardWords.repair(heardText, capitalized: namesMayChange(heardText), keeping: vocabulary)
        let heard = clock.now
        var result = PipelineResult(raw: raw, text: raw, sttMs: (heard - began).milliseconds, cleanupMs: 0)
        guard !raw.isEmpty else { return result }
        guard !bypassCleanup, let cleanup else {
            result.fallback = "bypassed"
            return result
        }
        // A long dictation is cleaned a few sentences at a time. All at once, a 4-minute one took
        // 23 s and then ran out of room anyway, so the raw words were pasted after the wait.
        var cleanedParts: [String] = []
        var fallbacks = 0
        for piece in Self.pieces(of: Self.spokenSymbols(Self.withoutHesitations(raw))) {
            do {
                let cleaned = Self.tidy(try await cleanup.clean(piece))
                if Self.isPlausible(cleaned, for: piece) { cleanedParts.append(cleaned) } else { cleanedParts.append(piece); fallbacks += 1 }
            } catch {
                // Never lose what the user said because the second model failed.
                cleanedParts.append(piece)
                fallbacks += 1
                result.fallback = error.localizedDescription
            }
        }
        result.text = corrector.apply(cleanedParts.joined(separator: " "))
        if fallbacks == cleanedParts.count { result.text = raw; result.fallback = result.fallback ?? "implausible cleanup output" }
        result.cleanupMs = (clock.now - heard).milliseconds
        return result
    }

    /// Speech to text alone, for spotting a name.
    func listen(_ samples: [Float], vocabulary: [String]) async -> String {
        guard let speech, Self.hasSpeech(samples) else { return "" }
        return (try? await speech.transcribe(samples, vocabulary: vocabulary)) ?? ""
    }

    /// The cleanup stage alone.
    func polish(_ raw: String) async -> String {
        guard let cleanup, let cleaned = try? await cleanup.clean(raw) else { return raw }
        let tidy = Self.tidy(cleaned)
        return Self.isPlausible(tidy, for: raw) && !tidy.isEmpty ? tidy : raw
    }

    /// "Three? Uh, actually two": with the "uh" left in, the cleanup model keeps both times.
    static func withoutHesitations(_ text: String) -> String {
        // "for three? Uh, actually two": a full stop before a hesitant correction is only a pause.
        let joined = text.replacingOccurrences(of: #"[?.][ \t]+(?:[Uu](?:m+|h+)[,.]?[ \t]+)+(?=(?:[Aa]ctually|[Nn]o|I mean)\b)"#, with: ", ", options: .regularExpression)
        let t = joined.replacingOccurrences(of: #"(?<![\w'-])[Uu](?:m+|h+|hm+)(?![\w'-])[,.]?[ \t]*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? text : t.prefix(1).uppercased() + t.dropFirst()
    }

    /// Symbols said as words that the cleanup model gets wrong: "dash dash save" is a flag.
    static func spokenSymbols(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"(?i)\bdash[ -]dash[ -](?=\w)"#, with: "--", options: .regularExpression)
        // Versions: "3 point 14 point 2" said as words, and "3.14 2" where the speech model drops the
        // last dot, which cleanup would then merge into "3.142". Only after a word that introduces
        // a version, so "pi is 3.14" and "3 to 2" stay as they are.
        let lead = #"(?i)(\b(?:version|versions|release|build|update|v|python|node|ios|ipados|macos|swift|xcode|android|chrome|ruby|java|php|go|rust)\b(?: (?:to|is|was|of|number|from))? )"#
        for _ in 0..<2 {
            t = t.replacingOccurrences(of: lead + #"(\d+(?:\.\d+)*) point (\d+)\b"#, with: "$1$2.$3", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: lead + #"(\d+\.\d+) (\d{1,3})\b(?![.,]?\d)"#, with: "$1$2.$3", options: .regularExpression)
        return t
    }

    /// Whole sentences, about `size` characters at a time; short text stays one piece.
    static func pieces(of text: String, size: Int = 600) -> [String] {
        guard text.count > size + size / 2 else { return [text] }
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sub, _, _, _ in
            if let sub, !sub.trimmingCharacters(in: .whitespaces).isEmpty { sentences.append(sub.trimmingCharacters(in: .whitespaces)) }
        }
        var pieces: [String] = [], current = ""
        for sentence in sentences {
            if !current.isEmpty, current.count + sentence.count + 1 > size { pieces.append(current); current = "" }
            current += (current.isEmpty ? "" : " ") + sentence
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces.isEmpty ? [text] : pieces
    }

    static func hasSpeech(_ samples: [Float]) -> Bool {
        !samples.isEmpty && vDSP.maximumMagnitude(samples) > 0.004
    }

    /// Built once per word list: it compiles a pattern for every term.
    private var corrector: (terms: [String], value: VocabularyCorrector)?
    private func corrector(for terms: [String]) -> VocabularyCorrector {
        if let corrector, corrector.terms == terms { return corrector.value }
        let made = VocabularyCorrector(terms: terms)
        corrector = (terms, made)
        return made
    }

    static func tidy(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = t.range(of: "</think>") { t = String(t[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        if t.count > 2, t.hasPrefix("\""), t.hasSuffix("\""), !t.dropFirst().dropLast().contains("\"") {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }

    /// Catches a small model answering or rambling instead of cleaning: good
    /// output is about as long as the input or shorter, and reuses its words.
    static func isPlausible(_ cleaned: String, for raw: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let source = words(raw), result = words(cleaned)
        // Empty is right for pure filler ("um, uh"), wrong for a real sentence.
        if result.isEmpty { return source.count <= 4 }
        if result.count > source.count * 3 / 2 + 6 { return false }
        guard result.count >= 5 else { return true }
        let known = Set(source)
        let reused = result.filter { known.contains($0) || $0.allSatisfy(\.isNumber) }.count
        return Double(reused) / Double(result.count) >= 0.5
    }
}
