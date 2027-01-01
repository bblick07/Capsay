import AppKit

struct OllamaModel: Identifiable, Equatable, Sendable {
    let name: String
    let size: Int64
    let capabilities: [String]
    var id: String { name }

    var sizeLabel: String {
        size >= 1_000_000_000 ? String(format: "%.1f GB", Double(size) / 1e9) : "\(size / 1_000_000) MB"
    }
    /// Qwen and other reasoning models must be told not to think out loud.
    var thinks: Bool { capabilities.contains("thinking") || name.lowercased().contains("qwen") }
    /// Takes pictures as well as text.
    var canSee: Bool { capabilities.contains("vision") }
    /// S1-mini only normalizes transcripts; embedding models cannot chat.
    var canChat: Bool {
        !name.lowercased().contains("s1-mini") && (capabilities.isEmpty || capabilities.contains("completion"))
    }
}

/// Ollama on this Mac, or the local server picked in Settings (LocalServer). Nothing else.
enum OllamaClient {
    /// Always this Mac. Tests put a pretend Ollama on another port.
    static let base = URL(string: "http://localhost:\(ProcessInfo.processInfo.environment["CAPSAY_OLLAMA_PORT"].flatMap { UInt16($0) } ?? 11434)")!
    static let appID = "com.electron.ollama"

    enum Failure: LocalizedError {
        case notRunning, noModel, notLocal(String), http(Int), server(String)
        var errorDescription: String? {
            switch self {
            case .notRunning: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: OllamaClient.appID) == nil
                ? "Ask AI needs Ollama. Drag Ollama from the Capsay download into Applications, open it once, then try again."
                : "Ollama is not running. Open Ollama and try again."
            case .noModel: return "Pick an Ollama model in Settings."
            case .notLocal(let name): return "\(name) is not installed as a local model."
            case .http(let code): return "Ollama returned HTTP \(code)."
            case .server(let message): return message
            }
        }
    }

    /// Installed models that actually run on this Mac. Ollama can also proxy to
    /// hosted models; those are left out so speech never leaves the machine.
    static func localModels() async throws -> [OllamaModel] {
        struct Tags: Decodable {
            struct Model: Decodable { let name: String; let size: Int64?; let remote_host: String?; let capabilities: [String]? }
            let models: [Model]
        }
        var request = URLRequest(url: base.appendingPathComponent("api/tags"))
        request.timeoutInterval = 3
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { throw Failure.notRunning }
        return try JSONDecoder().decode(Tags.self, from: data).models
            .filter { $0.remote_host == nil && !$0.name.hasSuffix("cloud") && ($0.size ?? 0) > 10_000_000 }
            .map { OllamaModel(name: $0.name, size: $0.size ?? 0, capabilities: $0.capabilities ?? []) }
    }

    /// Installed models, opening Ollama first only if it isn't answering.
    static func installedModels() async throws -> [OllamaModel] {
        if let models = try? await localModels() { return models }
        await ensureRunning()
        return try await localModels()
    }

    /// Opens Ollama in the background if it is installed but not running. True once it answers.
    @discardableResult
    static func ensureRunning() async -> Bool {
        if (try? await localModels()) != nil { return true }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) else { return false }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.hides = true
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: options)
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            if (try? await localModels()) != nil { return true }
        }
        return false
    }

    /// The recipe `ollama show --modelfile` prints, including the path of the weights file.
    static func modelfile(_ model: String) async throws -> String {
        let (data, _) = try await URLSession.shared.data(for: request("api/show", ["model": model], timeout: 30))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let text = object["modelfile"] as? String
        else { throw Failure.server("Couldn't read \(model) from Ollama.") }
        return text
    }

    static func request(_ path: String, _ body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        if path == "api/chat", (body["model"] as? String)?.hasPrefix(LocalServer.prefix) == true {
            return try LocalServer.request(body, timeout: timeout)
        }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Tools become part of the prompt: in a different order each time, Ollama would read it all again.
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: body["tools"] == nil && body["format"] == nil ? [] : .sortedKeys) // a format is filled in the order it is sent
        Recorder.save(path, body: request.httpBody)
        return request
    }

    /// For diagnosing: with `defaults write local.capsay.app recordModelRequests -bool true`, every
    /// request to the model is saved, numbered and timed, in Application Support/Capsay/Requests.
    /// Off unless switched on; nothing leaves the Mac.
    enum Recorder {
        nonisolated(unsafe) private static var count = 0
        private static let lock = NSLock()
        static var folder: URL { URL.applicationSupportDirectory.appendingPathComponent("Capsay/Requests") }

        static func save(_ path: String, body: Data?) {
            guard UserDefaults.standard.bool(forKey: "recordModelRequests"), let body else { return }
            lock.lock(); count += 1; let n = count; lock.unlock()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
            let name = String(format: "%04d-%@-%@.json", n, stamp, path.replacingOccurrences(of: "/", with: "_"))
            try? body.write(to: folder.appendingPathComponent(name))
        }

        /// The reply's timing, saved next to its request.
        static func saveStats(_ stats: [String: Double]) {
            guard UserDefaults.standard.bool(forKey: "recordModelRequests"),
                  let data = try? JSONSerialization.data(withJSONObject: stats) else { return }
            lock.lock(); let n = count; lock.unlock()
            try? data.write(to: folder.appendingPathComponent(String(format: "%04d-stats.json", n)))
        }
    }

    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await URLSession.shared.data(for: request) } catch let error as URLError
            where [.cannotConnectToHost, .networkConnectionLost].contains(error.code) { throw Failure.notRunning }
    }

    /// Calls `onLine` for each JSON object of a streaming reply.
    /// A whole reply, in Ollama's shape whichever program answered.
    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard LocalServer.handles(request) else {
            var (data, response) = try await send(request)
            if let model = chatModel(request) {
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], error = object?["error"] as? String
                if error.map(crashed) ?? isBroken(object) { await unload(model); (data, response) = try await send(request) }
            }
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                let said = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
                throw said.map(Failure.server) ?? Failure.http(status)
            }
            return (data, response)
        }
        var reply = ""
        for try await line in try await LocalServer.open(request).lines { reply += line }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any],
              case var whole = LocalServer.Reply(), var shaped = try whole.take(object, key: LocalServer.secret)
        else { throw Failure.server("Your AI server sent a reply Capsay can't read.") }
        let calls = try whole.finish()
        if !calls.isEmpty, var message = shaped["message"] as? [String: Any] { message["tool_calls"] = calls; shaped["message"] = message }
        return (try JSONSerialization.data(withJSONObject: shaped), URLResponse())
    }

    /// After a graphics error, Ollama answers every request with nothing until the model is loaded again.
    /// A real reply, even an empty one, ends with how much was read and written.
    static func isBroken(_ last: [String: Any]?) -> Bool {
        func count(_ key: String) -> Int { (last?[key] as? NSNumber)?.intValue ?? 0 }
        return count("eval_count") < 1 && count("prompt_eval_count") < 1 && last?["done_reason"] as? String != "load"
    }

    /// The model a chat request is for: only those are tried again.
    private static func chatModel(_ request: URLRequest) -> String? {
        guard request.url?.path.hasSuffix("/api/chat") == true, let body = request.httpBody else { return nil }
        return ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["model"] as? String
    }

    private static func crashed(_ message: String) -> Bool {
        message.range(of: #"(?i)compute error|runner|ggml|metal|cuda|vulkan|exit status"#, options: .regularExpression) != nil
    }

    static func stream(_ request: URLRequest, onLine: ([String: Any]) async throws -> Void) async throws {
        try await stream(request, again: true, onLine: onLine)
    }

    private static func stream(_ request: URLRequest, again: Bool, onLine: ([String: Any]) async throws -> Void) async throws {
        if LocalServer.handles(request) {
            var whole = LocalServer.Reply()
            // Server-sent events: "data: {...}", then "data: [DONE]".
            for try await line in try await LocalServer.open(request).lines where line.hasPrefix("data:") {
                let json = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                if let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
                   let shaped = try whole.take(object, key: LocalServer.secret) { try await onLine(shaped) }
            }
            let calls = try whole.finish()
            if !calls.isEmpty { try await onLine(["message": ["content": "", "tool_calls": calls]]) }
            return
        }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await URLSession.shared.bytes(for: request) } catch let error as URLError
            where [.cannotConnectToHost, .networkConnectionLost].contains(error.code) { throw Failure.notRunning }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let model = chatModel(request)
        var began = false, last: [String: Any]?
        for try await line in bytes.lines {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let message = object["error"] as? String {
                guard let model, crashed(message) else { throw Failure.server(message) }
                await unload(model)
                guard again, !began else { throw Failure.server(message) }
                return try await stream(request, again: false, onLine: onLine)
            }
            guard status == 200 else { throw Failure.http(status) }
            let said = object["message"] as? [String: Any]
            if said?["tool_calls"] != nil || (said?["content"] as? String)?.isEmpty == false { began = true }
            last = object
            try await onLine(object)
        }
        guard status == 200 else { throw Failure.http(status) }
        guard let model, !began, isBroken(last) else { return }
        await unload(model)
        guard again else { throw Failure.server("The AI stopped answering. Quit Ollama, open it again, and try once more.") }
        try await stream(request, again: false, onLine: onLine)
    }

    /// Names of the models currently in memory.
    static func running() async -> [String] {
        if LocalServer.base != nil { return [] } // another server is in use: Ollama isn't asked
        struct Running: Decodable { struct Model: Decodable { let name: String }; let models: [Model] }
        guard let (data, _) = try? await URLSession.shared.data(from: base.appendingPathComponent("api/ps")),
              let list = try? JSONDecoder().decode(Running.self, from: data) else { return [] }
        return list.models.map(\.name)
    }

    /// Frees a model now instead of after its idle time.
    static func unload(_ model: String) async {
        if model.hasPrefix(LocalServer.prefix) { return }
        guard let request = try? request("api/generate", ["model": model, "keep_alive": 0], timeout: 10) else { return }
        _ = try? await URLSession.shared.data(for: request)
    }

    static func pull(_ model: String, progress: @escaping ProgressFn) async throws {
        try await stream(request("api/pull", ["model": model], timeout: 600)) { line in
            if let total = line["total"] as? Double, total > 10_000_000, let done = line["completed"] as? Double {
                progress(done / total)
            }
        }
    }
}
