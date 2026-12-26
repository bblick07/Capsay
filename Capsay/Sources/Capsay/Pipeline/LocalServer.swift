import Foundation

/// Another AI program with an OpenAI-compatible API (LM Studio, llama.cpp...), used in place of
/// Ollama for Ask AI, commands and tasks. An address outside this computer and home network
/// is allowed, with a warning in Settings, since requests then go over the internet.
enum LocalServer {
    /// Marks a model name as the server's, so requests for it are sent there.
    static let prefix = "server:"

    /// The address as a URL, else nil. A trailing /v1 is fine either way; with no scheme typed,
    /// an internet address gets https.
    static func url(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") {
            let local = URL(string: "http://" + text)?.host(percentEncoded: false).map { isLocal($0.lowercased()) } ?? false
            text = (local ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/v1") { text.removeLast(3) }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme), url.user == nil,
              url.host(percentEncoded: false)?.isEmpty == false else { return nil }
        return url
    }

    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        if host.contains(":") { return host.hasPrefix("fe80:") || host.hasPrefix("fd") }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 169 && b == 254)
    }

    static func isLocal(_ url: URL) -> Bool { isLocal(url.host(percentEncoded: false)?.lowercased() ?? "") }

    static let warning = "This server isn't on your computer or home network. What you ask, the text and pictures of your screen, and what Capsay remembers are sent over the internet to it."

    private static var key: String { (UserDefaults.standard.string(forKey: "serverKey") ?? "").trimmingCharacters(in: .whitespaces) }

    static func authorize(_ request: inout URLRequest) {
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
    }

    static var base: URL? { url(UserDefaults.standard.string(forKey: "serverAddress") ?? "") }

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

    /// The model picked in Settings, else the first the server lists.
    static func model() async throws -> OllamaModel {
        struct List: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        guard let base else { throw OllamaClient.Failure.server("That AI server address isn't valid.") }
        var name = (UserDefaults.standard.string(forKey: "serverModel") ?? "").trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            var listing = URLRequest(url: base.appendingPathComponent("v1/models"), timeoutInterval: 5)
            authorize(&listing)
            guard let (data, _) = try? await session.data(for: listing),
                  let list = try? JSONDecoder().decode(List.self, from: data),
                  let first = list.data.map(\.id).first(where: { id in !id.hasSuffix("cloud") && !id.contains("embed") && !id.lowercased().contains("s1-mini") })
            else { throw OllamaClient.Failure.server("Your AI server isn't answering. Start it, or clear its address in Settings.") }
            name = first
        }
        // Some servers (Ollama among them) also pass requests on to hosted models.
        if isLocal(base), name.hasSuffix("cloud") { throw OllamaClient.Failure.notLocal(name) }
        let sees = UserDefaults.standard.bool(forKey: "serverSees")
        return OllamaModel(name: prefix + name, size: 0, capabilities: sees ? ["completion", "vision"] : ["completion"])
    }

    /// Ollama's /api/chat body as an OpenAI chat request.
    static func request(_ body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        guard let base, let name = body["model"] as? String else { throw OllamaClient.Failure.server("That AI server address isn't valid.") }
        let messages: [[String: Any]] = (body["messages"] as? [[String: Any]] ?? []).map { message in
            guard let images = message["images"] as? [String] else { return message }
            var parts: [[String: Any]] = [["type": "text", "text": message["content"] as? String ?? ""]]
            parts += images.map { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + $0]] }
            return ["role": message["role"] ?? "user", "content": parts]
        }
        let options = body["options"] as? [String: Any] ?? [:]
        var out: [String: Any] = ["model": String(name.dropFirst(prefix.count)), "messages": messages, "stream": body["stream"] ?? false]
        // OpenAI itself refuses the older name.
        if let limit = options["num_predict"] { out[base.host() == "api.openai.com" ? "max_completion_tokens" : "max_tokens"] = limit }
        if let temperature = options["temperature"] { out["temperature"] = temperature }
        if body["think"] as? Bool == false, isLocal(base) { out["chat_template_kwargs"] = ["enable_thinking": false] }
        var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        authorize(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: out)
        return request
    }

    static func handles(_ request: URLRequest) -> Bool { request.url?.path.hasSuffix("/v1/chat/completions") == true }

    /// A reply or streamed line in Ollama's shape, {"message": {"content": ...}}.
    static func ollamaShape(_ object: [String: Any]) -> [String: Any]? {
        let choice = (object["choices"] as? [[String: Any]])?.first
        guard let message = (choice?["message"] ?? choice?["delta"]) as? [String: Any] else { return nil }
        return ["message": ["content": message["content"] as? String ?? ""]]
    }
}
