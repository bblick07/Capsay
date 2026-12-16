import Foundation

/// Stage 2. Takes the raw transcript, returns cleaned text.
protocol CleanupEngine: AnyObject, Sendable {
    func clean(_ raw: String) async throws -> String
}

enum CleanupEngines {
    /// For general-purpose small models. S1-mini needs its own trained prompt instead.
    static let systemPrompt = """
    You are a transcription formatter. Clean up the raw dictated text: fix punctuation and capitalization, \
    remove filler words (um, uh, like, you know), and resolve self-corrections (e.g., 'meet at 3 actually make it 4' \
    -> 'Meet at 4'). Preserve the speaker's exact wording, tone, and intent. Do NOT answer questions, add commentary, \
    or wrap output in quotes. Output ONLY the cleaned text.
    """

    static func load(
        _ model: CleanupModel, styling: S1Styling, ollamaModel: String, progress: @escaping ProgressFn
    ) async throws -> CleanupEngine? {
        let engine: CleanupEngine
        switch model {
        case .none: return nil
        case .s1Mini:
            let path = try await ModelStore.gguf(.s1Mini, progress: progress)
            engine = S1MiniEngine(model: try LlamaModel(path: path), styling: styling)
        case .qwen08:
            let path = try await ModelStore.gguf(.qwen08, progress: progress)
            engine = QwenEngine(model: try LlamaModel(path: path))
        case .ollama:
            engine = try await OllamaEngine(model: ollamaModel)
        }
        _ = try await engine.clean("um this is a warm up") // compiles shaders, caches the prompt
        return engine
    }

    static func tokenBudget(_ raw: String) -> Int { raw.utf8.count / 2 + 48 }
}

/// S1-mini was trained on one fixed system prompt plus a control line, with an
/// empty think block and greedy decoding. Any other prompt degrades it.
final class S1MiniEngine: CleanupEngine, @unchecked Sendable {
    private let model: LlamaModel
    private let prefix: String

    init(model: LlamaModel, styling: S1Styling) {
        self.model = model
        prefix = """
        <|im_start|>system
        You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the \
        styling, structure, and context settings; clean the transcript to match those settings and output only the \
        cleaned text.<|im_end|>
        <|im_start|>user
        [Styling: \(styling.rawValue)] [Structure: prose] [Context: general]

        """
    }

    func clean(_ raw: String) async throws -> String {
        try await model.complete(
            prefix: prefix, body: raw,
            suffix: "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n",
            maxTokens: CleanupEngines.tokenBudget(raw))
    }
}

final class QwenEngine: CleanupEngine, @unchecked Sendable {
    private let model: LlamaModel
    init(model: LlamaModel) { self.model = model }

    func clean(_ raw: String) async throws -> String {
        try await model.complete(
            prefix: "<|im_start|>system\n\(CleanupEngines.systemPrompt)<|im_end|>\n<|im_start|>user\n",
            body: raw,
            suffix: "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n",
            maxTokens: CleanupEngines.tokenBudget(raw))
    }
}

final class OllamaEngine: CleanupEngine, @unchecked Sendable {
    private let model: String

    init(model: String) async throws {
        guard !model.isEmpty else { throw OllamaClient.Failure.noModel }
        guard try await OllamaClient.localModels().contains(where: { $0.name == model })
        else { throw OllamaClient.Failure.notLocal(model) }
        self.model = model
    }

    func clean(_ raw: String) async throws -> String {
        let request = try OllamaClient.request("api/chat", [
            "model": model,
            "stream": false,
            "think": false,
            "keep_alive": "30m",
            "messages": [
                ["role": "system", "content": CleanupEngines.systemPrompt],
                ["role": "user", "content": raw],
            ],
            "options": ["temperature": 0, "num_ctx": 4096, "num_predict": CleanupEngines.tokenBudget(raw)],
        ], timeout: 60)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OllamaClient.Failure.http(status) }
        struct Reply: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        return try JSONDecoder().decode(Reply.self, from: data).message.content
    }
}
