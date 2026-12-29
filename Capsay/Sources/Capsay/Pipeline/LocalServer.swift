import Foundation

/// Another AI program or service with an OpenAI-compatible API, used in place of Ollama for Ask AI,
/// commands and tasks. An address outside this computer and home network gets no screen contents or
/// memories unless the user allows each in Settings.
enum LocalServer {
    /// Marks a model name as the server's, so requests for it are sent there.
    static let prefix = "server:"

    /// The API's root (".../v1" or the provider's equivalent), else nil. With no scheme typed, an
    /// internet address gets https; plain http is refused there, since the key would travel unencrypted.
    static func url(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") {
            let local = URL(string: "http://" + text)?.host(percentEncoded: false).map { isLocal($0.lowercased()) } ?? false
            text = (local ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/chat/completions") { text.removeLast("/chat/completions".count) }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme, ["http", "https"].contains(scheme), parts.user == nil,
              let host = parts.host?.lowercased(), !host.isEmpty,
              scheme == "https" || isLocal(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) else { return nil }
        if host == "generativelanguage.googleapis.com", ["", "/v1", "/v1beta"].contains(parts.path) { parts.path = "/v1beta/openai" }
        else if parts.path.isEmpty || parts.path.hasSuffix("/api") { parts.path += "/v1" }
        return parts.url
    }

    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        if host.contains(":") { return host.hasPrefix("fe80:") || host.hasPrefix("fd") }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 169 && b == 254)
    }

    static func isLocal(_ url: URL) -> Bool { isLocal(url.host(percentEncoded: false)?.lowercased() ?? "") }

    static func account(_ url: URL) -> String { (url.host(percentEncoded: false)?.lowercased() ?? "") + (url.port.map { ":\($0)" } ?? "") }

    static let warning = "This server is online: what you ask is sent over the internet to it. Screen contents (including calendar, reminder, mail and file answers) and memories stay here unless you allow them below."

    static var base: URL? { url(UserDefaults.standard.string(forKey: "serverAddress") ?? "") }

    static var sharesScreen: Bool { base.map(isLocal) != false || UserDefaults.standard.bool(forKey: "serverShareScreen") }
    static var sharesMemory: Bool { base.map(isLocal) != false || UserDefaults.standard.bool(forKey: "serverShareMemory") }

    static func hidesScreen(from model: String) -> Bool { model.hasPrefix(prefix) && !sharesScreen }

    static let screenRefused = "Your online AI server isn't allowed to see the screen, which this needs. Allow it in Settings under Ask AI, or clear the server's address."

    /// Answers read off a page, and task results, came from the screen: left out when it's private.
    static func shareable(_ history: [ChatMessage], _ model: String) -> [ChatMessage] {
        hidesScreen(from: model) ? history.filter { !$0.fromPage && $0.role != .action } : history
    }

    /// Takes every remembered fact out of outgoing text.
    static func scrub(_ text: String, facts: [String]) -> String {
        var lines = text.components(separatedBy: "\n").filter { !$0.hasPrefix("The user asked you to remember: ") && !$0.hasPrefix("Known about me: ") }
        for fact in facts where fact.count > 2 {
            lines = lines.map { $0.replacingOccurrences(of: fact, with: "[private]", options: .caseInsensitive) }
        }
        return lines.joined(separator: "\n")
    }

    /// No redirects and no proxy: either could carry a request (and key) somewhere else.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static var key: String { base.map { ServerKey.get(account($0)) } ?? "" }

    static func authorize(_ request: inout URLRequest) {
        let key = key
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
    }

    private static var chosenModel: String { (UserDefaults.standard.string(forKey: "serverModel") ?? "").trimmingCharacters(in: .whitespaces) }

    private static func failure(_ message: String) -> OllamaClient.Failure { .server(message) }

    private static let badAddress = "That AI server address can't be used. An online server needs https."

    /// The model picked in Settings, else the first a local server lists.
    static func model() async throws -> OllamaModel {
        struct List: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        guard let base else { throw failure(badAddress) }
        var name = chosenModel
        if name.isEmpty {
            // An online service lists hundreds of models at different prices: never pick one for the user.
            guard isLocal(base) else { throw failure("Enter a model name for your online AI server in Settings.") }
            var listing = URLRequest(url: base.appendingPathComponent("models"), timeoutInterval: 5)
            authorize(&listing)
            guard let (data, response) = try? await session.data(for: listing)
            else { throw failure("Your AI server isn't answering. Start it, or clear its address in Settings.") }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw failure(explain(status, String(decoding: data, as: UTF8.self), key: key)) }
            name = try only((try? JSONDecoder().decode(List.self, from: data))?.data.map(\.id) ?? [])
        }
        // Some servers (Ollama among them) also pass requests on to hosted models.
        if isLocal(base), name.hasSuffix("cloud") { throw OllamaClient.Failure.notLocal(name) }
        let sees = UserDefaults.standard.bool(forKey: "serverSees")
        return OllamaModel(name: prefix + name, size: 0, capabilities: sees ? ["completion", "vision"] : ["completion"])
    }

    /// The one chat model a local server lists. With several, the user picks: the first could be any of them.
    static func only(_ ids: [String]) throws -> String {
        let chat = ids.filter { id in
            let id = id.lowercased()
            return !id.hasSuffix("cloud") && !["embed", "s1-mini", "whisper", "rerank"].contains(where: id.contains)
        }
        guard let first = chat.first else { throw failure("Your AI server lists no chat models. Load one there, or enter a model name in Settings.") }
        guard chat.count == 1 else { throw failure("Your AI server has \(chat.count) models. Enter the one to use in Settings, for example \(first).") }
        return first
    }

    /// Ollama's /api/chat body as an OpenAI chat request. Private data is removed here, on the way out.
    static func request(_ body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        guard let base, let name = body["model"] as? String else { throw failure(badAddress) }
        let pictures = sharesScreen && UserDefaults.standard.bool(forKey: "serverSees")
        let facts = sharesMemory ? nil : MemoryStore.facts()
        let messages: [[String: Any]] = (body["messages"] as? [[String: Any]] ?? []).map { message in
            var text = message["content"] as? String ?? ""
            if let facts { text = scrub(text, facts: facts) }
            var out: [String: Any] = ["role": message["role"] ?? "user", "content": text]
            if pictures, let images = message["images"] as? [String], !images.isEmpty {
                out["content"] = [["type": "text", "text": text] as [String: Any]]
                    + images.map { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + $0]] }
            }
            return out
        }
        let options = body["options"] as? [String: Any] ?? [:]
        var out: [String: Any] = ["model": String(name.dropFirst(prefix.count)), "messages": messages, "stream": body["stream"] ?? false]
        if let limit = options["num_predict"] { out["max_tokens"] = limit }
        if let temperature = options["temperature"] { out["temperature"] = temperature }
        if isLocal(base) { out["chat_template_kwargs"] = ["enable_thinking": false] }
        var request = URLRequest(url: base.appendingPathComponent("chat/completions"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        authorize(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: out)
        return request
    }

    static func handles(_ request: URLRequest) -> Bool { request.url?.path.hasSuffix("/chat/completions") == true }

    /// The body with whatever the server's refusal names changed or dropped, else nil.
    static func adjusted(_ body: [String: Any], after refusal: String) -> [String: Any]? {
        var out = body
        if let limit = out["max_tokens"], refusal.contains("max_tokens") { out["max_tokens"] = nil; out["max_completion_tokens"] = limit }
        else if let limit = out["max_completion_tokens"], refusal.contains("max_completion_tokens") { out["max_completion_tokens"] = nil; out["max_tokens"] = limit }
        else if out["temperature"] != nil, refusal.contains("temperature") { out["temperature"] = nil }
        else if out["chat_template_kwargs"] != nil, refusal.contains("chat_template_kwargs") { out["chat_template_kwargs"] = nil }
        else { return nil }
        return out
    }

    /// What to tell the user about a failed request. The server's own words can echo the key, so
    /// they are left out for a refused key and blanked otherwise.
    static func explain(_ status: Int, _ body: String, key: String) -> String {
        switch status {
        case 401, 403: return "Your AI server refused the API key (HTTP \(status)). Check it in Settings."
        case 404: return "Your AI server didn't find that model or address (HTTP 404). Check both in Settings."
        case 429: return "Your AI server says too many requests, or no credit left (HTTP 429). Wait, or check your account."
        case 500...: return "Your AI server had a problem (HTTP \(status)). Try again shortly."
        default:
            var object = try? JSONSerialization.jsonObject(with: Data(body.utf8))
            if let list = object as? [Any] { object = list.first } // Gemini wraps errors in a list
            var said = ((object as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? ""
            if !key.isEmpty { said = said.replacingOccurrences(of: key, with: "[key]") }
            return "Your AI server returned HTTP \(status)." + (said.isEmpty ? "" : " " + said.prefix(200))
        }
    }

    /// Sends a request from `request`, retrying once per parameter the server refuses.
    static func open(_ request: URLRequest) async throws -> URLSession.AsyncBytes {
        var request = request
        for attempt in 0... {
            let bytes: URLSession.AsyncBytes, response: URLResponse
            do { (bytes, response) = try await session.bytes(for: request) } catch let error as URLError where error.code != .cancelled {
                throw failure(error.code == .timedOut ? "Your AI server took too long to answer." : "Couldn't reach your AI server. Check the address and your connection.")
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return bytes }
            var said = ""
            for try await line in bytes.lines { said += line; if said.count > 4000 { break } }
            guard status == 400 || status == 422, attempt < 3, let data = request.httpBody,
                  let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let next = adjusted(body, after: said)
            else { throw failure(explain(status, said, key: key)) }
            request.httpBody = try JSONSerialization.data(withJSONObject: next)
        }
        throw failure("Your AI server isn't answering.")
    }

    /// A tiny text-only request: no screen, no memories.
    static func test() async -> (passed: Bool, message: String) {
        do {
            let model = try await model()
            let started = Date()
            let request = try request(["model": model.name, "messages": [["role": "user", "content": "Reply with OK."]], "options": ["num_predict": 64]], timeout: 30)
            var reply = ""
            for try await line in try await open(request).lines { reply += line }
            guard let object = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any], ollamaShape(object) != nil
            else { return (false, "That address answered, but not like an OpenAI-compatible server.") }
            return (true, "Connected to \(model.name.dropFirst(prefix.count)) in \(Int(Date().timeIntervalSince(started) * 1000)) ms.")
        } catch { return (false, error.localizedDescription) }
    }

    /// One reply as it arrives, whole or in pieces: notices errors, and joins what is spread over lines.
    struct Reply {
        private var thought = false, answered = false
        private var calls: [Int: (name: String, arguments: String)] = [:]

        /// The text in this piece, in Ollama's shape.
        mutating func take(_ object: [String: Any], key: String) throws -> [String: Any]? {
            if let error = object["error"], !(error is NSNull) {
                var said = (error as? [String: Any])?["message"] as? String ?? error as? String ?? ""
                if !key.isEmpty { said = said.replacingOccurrences(of: key, with: "[key]") }
                throw failure("Your AI server stopped with an error." + (said.isEmpty ? "" : " " + said.prefix(200)))
            }
            let choice = (object["choices"] as? [[String: Any]])?.first
            if let message = (choice?["message"] ?? choice?["delta"]) as? [String: Any] {
                if let text = message["content"] as? String, !text.allSatisfy(\.isWhitespace) { answered = true }
                for field in ["reasoning_content", "reasoning"] where (message[field] as? String)?.isEmpty == false { thought = true }
                for (i, call) in (message["tool_calls"] as? [[String: Any]] ?? []).enumerated() {
                    let function = call["function"] as? [String: Any], index = call["index"] as? Int ?? i
                    var joined = calls[index] ?? ("", "")
                    joined.name += function?["name"] as? String ?? ""
                    joined.arguments += function?["arguments"] as? String ?? ""
                    calls[index] = joined
                }
            }
            return ollamaShape(object)
        }

        /// The tool calls in Ollama's shape once the reply is over, or what to say if there was no answer.
        func finish() throws -> [[String: Any]] {
            // Arguments arrive as JSON text; a call cut off halfway doesn't parse and must not run.
            let whole = calls.sorted { $0.key < $1.key }.compactMap { _, call -> [String: Any]? in
                let text = call.arguments.isEmpty ? "{}" : call.arguments
                guard !call.name.isEmpty, let arguments = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
                return ["function": ["name": call.name, "arguments": arguments]]
            }
            if whole.count < calls.count { throw failure("Your AI server's reply was cut off. Try again.") }
            if thought, !answered, whole.isEmpty {
                throw failure("Your AI model used up its reply thinking and never answered. Turn off thinking on your server, or pick another model.")
            }
            return whole
        }
    }

    /// The key, to blank out of what a server says.
    static var secret: String { key }

    /// A reply or streamed line in Ollama's shape, {"message": {"content": ...}}.
    static func ollamaShape(_ object: [String: Any]) -> [String: Any]? {
        let choice = (object["choices"] as? [[String: Any]])?.first
        guard let message = (choice?["message"] ?? choice?["delta"]) as? [String: Any] else { return nil }
        return ["message": ["content": message["content"] as? String ?? ""]]
    }
}
