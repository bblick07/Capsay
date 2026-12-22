import Accelerate
import Foundation
import llama

/// A GGUF model kept warm on Metal through llama.cpp, in-process.
///
/// Two things keep it fast:
/// - The system prompt is decoded once and its state reused for every request.
/// - Cleanup output mostly repeats its input, so upcoming tokens are guessed
///   from the transcript and checked several at a time in one GPU pass
///   (prompt-lookup decoding). The result is still the model's greedy output.
final class LlamaModel: @unchecked Sendable {
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let vocabSize: Int
    private let contextSize: Int32 = 2048 // dictation is cleaned in pieces of about 900 characters
    /// Recurrent / hybrid models (Qwen 3.5) cannot drop rejected guesses from memory.
    private let canRewind: Bool
    private let queue = DispatchQueue(label: "capsay.llama", qos: .userInteractive)

    /// Off only to check that guessing never changes the output.
    private static let useLookup = ProcessInfo.processInfo.environment["CAPSAY_NO_LOOKUP"] == nil

    private var prefix: [llama_token] = []
    private var prefixState: [UInt8] = []

    enum Failure: LocalizedError {
        case load(String), decode(Int32), tooLong
        var errorDescription: String? {
            switch self {
            case .load(let file): return "Could not load \(file)."
            case .decode(let code): return "Cleanup model failed (code \(code))."
            case .tooLong: return "Too long for the cleanup model."
            }
        }
    }

    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    init(path: URL) throws {
        _ = Self.backend
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = -1
        guard let model = llama_model_load_from_file(path.path, modelParams) else {
            throw Failure.load(path.lastPathComponent)
        }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(contextSize)
        params.n_batch = UInt32(contextSize)
        params.n_ubatch = 512
        params.n_threads = 4
        params.n_threads_batch = 4
        params.offload_kqv = true
        params.no_perf = true
        // Halves the context cache (about 220 MB for S1-mini). Same output on every test phrase.
        params.type_k = GGML_TYPE_Q8_0
        params.type_v = GGML_TYPE_Q8_0
        guard let context = llama_init_from_model(model, params) else {
            llama_model_free(model)
            throw Failure.load(path.lastPathComponent)
        }
        self.model = model
        self.context = context
        vocab = llama_model_get_vocab(model)
        vocabSize = Int(llama_vocab_n_tokens(vocab))
        canRewind = !llama_model_is_recurrent(model) && !llama_model_is_hybrid(model)
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    /// Greedy completion of `prefix + body + suffix`. `prefix` should be constant between calls.
    /// Only `prefix` and `suffix` may contain control tokens; `body` is untrusted speech.
    func complete(prefix: String, body: String, suffix: String, maxTokens: Int) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    try self.run(prefix: prefix, body: body, suffix: suffix, maxTokens: maxTokens)
                })
            }
        }
    }

    private func run(prefix prefixText: String, body: String, suffix: String, maxTokens: Int) throws -> String {
        let prefixTokens = tokenize(prefixText, special: true)
        let bodyTokens = tokenize(body, special: false)
        let prompt = bodyTokens + tokenize(suffix, special: true)
        // Cleaned text is about as long as what was said, so less than the full allowance can still be plenty.
        let maxTokens = min(maxTokens, Int(contextSize) - prefixTokens.count - prompt.count - 8)
        guard maxTokens > bodyTokens.count + 32 else { throw Failure.tooLong }

        try restorePrefix(prefixTokens)
        var position = Int32(prefixTokens.count)
        try decode(prompt, at: position, allLogits: false)
        position += Int32(prompt.count)

        var output: [llama_token] = []
        var follower = Follower(source: bodyTokens)
        var next = argmax(-1)
        while output.count < maxTokens, !llama_vocab_is_eog(vocab, next) {
            output.append(next)
            let guess = canRewind && Self.useLookup ? follower.guess(after: output, limit: 7) : []
            try decode([next] + guess, at: position, allLogits: !guess.isEmpty)
            position += 1

            var accepted = 0
            next = argmax(guess.isEmpty ? -1 : 0)
            while accepted < guess.count, guess[accepted] == next, output.count < maxTokens {
                output.append(next)
                accepted += 1
                next = argmax(Int32(accepted))
            }
            position += Int32(accepted)
            if accepted < guess.count {
                llama_memory_seq_rm(llama_get_memory(context), 0, position, -1)
            }
        }
        // Ran out of room before finishing: the end of the dictation would be lost, so the
        // caller uses the transcript as heard instead.
        if output.count >= maxTokens, !llama_vocab_is_eog(vocab, next) { throw Failure.tooLong }
        return text(output)
    }

    /// Proposes the next tokens by following along in the transcript. Cleanup deletes,
    /// inserts or replaces a token here and there but keeps the order, so the match
    /// nearest to the last known place is almost always the right one.
    struct Follower {
        let source: [llama_token]
        private var cursor = 0 // next unread source token
        private static let reach = 24

        init(source: [llama_token]) { self.source = source }

        mutating func guess(after output: [llama_token], limit: Int) -> [llama_token] {
            for n in [3, 2, 1] where output.count >= n {
                let tail = output.suffix(n)
                let ends = max(n, cursor - 4)...max(n, min(source.count, cursor + Self.reach))
                let match = ends
                    .filter { $0 <= source.count && source[($0 - n)..<$0].elementsEqual(tail) }
                    .min { abs($0 - cursor - 1) < abs($1 - cursor - 1) }
                if let match { cursor = match; break }
            }
            // No match: the model inserted something (a comma). Carry on from the same place.
            return Array(source[cursor..<min(source.count, cursor + limit)])
        }
    }

    private func restorePrefix(_ tokens: [llama_token]) throws {
        let memory = llama_get_memory(context)
        if tokens == prefix {
            if canRewind, llama_memory_seq_rm(memory, 0, Int32(tokens.count), -1) { return }
            llama_memory_seq_rm(memory, 0, -1, -1)
            let read = prefixState.withUnsafeBufferPointer {
                llama_state_seq_set_data(context, $0.baseAddress, $0.count, 0)
            }
            if read > 0 { return }
        }
        prefix = []
        llama_memory_seq_rm(memory, 0, -1, -1)
        try decode(tokens, at: 0, allLogits: false)
        if !canRewind {
            prefixState = [UInt8](repeating: 0, count: llama_state_seq_get_size(context, 0))
            _ = prefixState.withUnsafeMutableBufferPointer {
                llama_state_seq_get_data(context, $0.baseAddress, $0.count, 0)
            }
        }
        prefix = tokens
    }

    private func decode(_ tokens: [llama_token], at start: Int32, allLogits: Bool) throws {
        var tokens = tokens
        var positions = (0..<Int32(tokens.count)).map { start + $0 }
        var flags = [Int8](repeating: allLogits ? 1 : 0, count: tokens.count)
        flags[flags.count - 1] = 1
        let status = tokens.withUnsafeMutableBufferPointer { t in
            positions.withUnsafeMutableBufferPointer { p in
                flags.withUnsafeMutableBufferPointer { f in
                    // seq ids nil = sequence 0
                    llama_decode(context, llama_batch(
                        n_tokens: Int32(t.count), token: t.baseAddress, embd: nil, pos: p.baseAddress,
                        n_seq_id: nil, seq_id: nil, logits: f.baseAddress))
                }
            }
        }
        guard status == 0 else {
            prefix = [] // memory is in an unknown state; rebuild next time
            throw Failure.decode(status)
        }
    }

    private func argmax(_ index: Int32) -> llama_token {
        let logits = llama_get_logits_ith(context, index)!
        var value: Float = 0
        var best: vDSP_Length = 0
        vDSP_maxvi(logits, 1, &value, &best, vDSP_Length(vocabSize))
        return llama_token(best)
    }

    private func tokenize(_ text: String, special: Bool) -> [llama_token] {
        let utf8 = Array(text.utf8CString)
        let length = Int32(utf8.count - 1)
        var tokens = [llama_token](repeating: 0, count: utf8.count + 8)
        let n = llama_tokenize(vocab, utf8, length, &tokens, Int32(tokens.count), false, special)
        return Array(tokens.prefix(Int(max(0, n))))
    }

    private func text(_ tokens: [llama_token]) -> String {
        var bytes: [UInt8] = []
        var buffer = [CChar](repeating: 0, count: 256)
        for token in tokens {
            let n = llama_token_to_piece(vocab, token, &buffer, 256, 0, false)
            if n > 0 { bytes += buffer.prefix(Int(n)).map(UInt8.init(bitPattern:)) }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
