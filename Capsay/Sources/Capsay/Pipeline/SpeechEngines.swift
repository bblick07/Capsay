import FluidAudio
import Foundation
import WhisperKit

/// Stage 1. Takes 16 kHz mono PCM, returns the raw transcript.
protocol SpeechEngine: AnyObject, Sendable {
    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String
}

enum SpeechEngines {
    static func load(_ model: STTModel, progress: @escaping ProgressFn) async throws -> SpeechEngine {
        let engine: SpeechEngine
        if let variant = model.whisperVariant {
            engine = try await WhisperEngine(variant: variant, progress: progress)
        } else {
            engine = ParakeetEngine(models: try await ModelStore.parakeet(model, progress: progress))
        }
        // First inference is slow (Neural Engine setup); do it now, not on the first dictation.
        // Noise rather than silence, so the decoder runs too.
        let noise = (0..<32_000).map { _ in Float.random(in: -0.05...0.05) }
        _ = try? await engine.transcribe(noise, vocabulary: [])
        return engine
    }
}

final class WhisperEngine: SpeechEngine, @unchecked Sendable {
    private let kit: WhisperKit

    init(variant: String, progress: @escaping ProgressFn) async throws {
        let folder = try await ModelStore.whisper(variant, progress: progress)
        kit = try await WhisperKit(WhisperKitConfig(
            modelFolder: folder.path,
            tokenizerFolder: ModelStore.root.appendingPathComponent("whisper"),
            computeOptions: ModelComputeOptions(
                audioEncoderCompute: .cpuAndNeuralEngine, textDecoderCompute: .cpuAndNeuralEngine),
            verbose: false, logLevel: .none, load: true, download: false))
    }

    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        let text = try await run(samples, prompt: vocabulary)
        // A prompt can make Whisper end immediately; retry without it rather than lose speech.
        if text.isEmpty, !vocabulary.isEmpty { return try await run(samples, prompt: []) }
        return text
    }

    private func run(_ samples: [Float], prompt: [String]) async throws -> String {
        var options = DecodingOptions(
            language: "en", temperature: 0, temperatureFallbackCount: 1,
            usePrefillPrompt: true, skipSpecialTokens: true, withoutTimestamps: true,
            chunkingStrategy: samples.count > 30 * 16_000 ? .vad : ChunkingStrategy.none)
        // Keep the start of the term list if it is long; every prompt token costs decode time.
        if !prompt.isEmpty, let tokenizer = kit.tokenizer {
            let tokens = tokenizer.encode(text: " " + prompt.joined(separator: ", ") + ".")
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            options.promptTokens = Array(tokens.prefix(64))
        }
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        return Self.clean(results.map(\.text).joined(separator: " "))
    }

    /// Drops Whisper's non-speech annotations, e.g. "[BLANK_AUDIO]" or "(wind blowing)".
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[[A-Z_ ]+\]|<\|[^|]*\|>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*\([a-z ]+\)\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class ParakeetEngine: SpeechEngine, @unchecked Sendable {
    private let manager: AsrManager

    init(models: AsrModels) { manager = AsrManager(models: models) }

    func transcribe(_ samples: [Float], vocabulary: [String]) async throws -> String {
        // The model needs about a second of audio; pad short phrases with silence.
        var padded = samples
        if padded.count < 16_000 { padded += [Float](repeating: 0, count: 16_000 - padded.count) }
        var state = TdtDecoderState.make(decoderLayers: 2)
        return try await manager.transcribe(padded, decoderState: &state, language: .english).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
