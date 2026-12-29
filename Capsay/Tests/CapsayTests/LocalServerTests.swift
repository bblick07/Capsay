import XCTest
@testable import Capsay

final class LocalServerTests: XCTestCase {
    func testAddresses() {
        for local in ["localhost:1234", "http://127.0.0.1:8080/v1", "192.168.1.20:1234/v1/", "10.0.0.5", "172.16.3.4:11434", "http://[::1]:1234", "my-pc.local:1234"] {
            XCTAssertEqual(LocalServer.url(local).map(LocalServer.isLocal), true, local)
        }
        for online in ["api.openai.com", "https://openrouter.ai/api/v1", "8.8.8.8", "172.32.0.1", "10.evil.com", "127.0.0.1.evil.com"] {
            XCTAssertEqual(LocalServer.url(online).map(LocalServer.isLocal), false, online)
        }
        for bad in ["", "ftp://localhost", "localhost@evil.com", "http://api.openai.com"] { XCTAssertNil(LocalServer.url(bad), bad) }
        let roots = ["localhost:1234": "http://localhost:1234/v1", "api.openai.com/v1/": "https://api.openai.com/v1",
                     "https://openrouter.ai/api": "https://openrouter.ai/api/v1", "openrouter.ai/api/v1/chat/completions": "https://openrouter.ai/api/v1",
                     "generativelanguage.googleapis.com": "https://generativelanguage.googleapis.com/v1beta/openai",
                     "https://generativelanguage.googleapis.com/v1beta/openai/": "https://generativelanguage.googleapis.com/v1beta/openai"]
        for (typed, root) in roots { XCTAssertEqual(LocalServer.url(typed)?.absoluteString, root, typed) }
    }

    /// Builds real outgoing requests and reads their bodies.
    func testPrivateDataLeavesOnlyWhenAllowed() throws {
        let d = UserDefaults.standard, file = MemoryStore.file
        MemoryStore.file = FileManager.default.temporaryDirectory.appendingPathComponent("capsay-test-memory.txt")
        defer {
            try? FileManager.default.removeItem(at: MemoryStore.file); MemoryStore.file = file
            for key in ["serverAddress", "serverSees", "serverShareScreen", "serverShareMemory"] { d.removeObject(forKey: key) }
        }
        try MemoryStore.add("My dog is called Biscuit")
        let body: [String: Any] = ["model": "server:m", "messages": [
            ["role": "system", "content": "Hi\n\nThe user asked you to remember: My dog is called Biscuit"],
            ["role": "user", "content": "what did I say? my dog is called biscuit", "images": ["SCREENSHOT"]]]]
        func sent() throws -> String { String(decoding: try XCTUnwrap(LocalServer.request(body, timeout: 1).httpBody), as: UTF8.self) }
        d.set(true, forKey: "serverSees")
        d.set("api.openai.com", forKey: "serverAddress")
        var out = try sent()
        XCTAssertFalse(out.lowercased().contains("biscuit")); XCTAssertFalse(out.contains("SCREENSHOT"))
        d.set(true, forKey: "serverShareScreen"); d.set(true, forKey: "serverShareMemory")
        out = try sent()
        XCTAssertTrue(out.contains("Biscuit")); XCTAssertTrue(out.contains("SCREENSHOT"))
        d.set(false, forKey: "serverShareScreen"); d.set(false, forKey: "serverShareMemory")
        d.set("localhost:1234", forKey: "serverAddress")
        out = try sent()
        XCTAssertTrue(out.contains("Biscuit")); XCTAssertTrue(out.contains("SCREENSHOT"))
        d.set(false, forKey: "serverSees")
        XCTAssertFalse(try sent().contains("SCREENSHOT"))
    }

    func testKeyIsKeptInTheKeychainAndMovedOutOfSettings() throws {
        let service = ServerKey.service, d = try XCTUnwrap(UserDefaults(suiteName: "capsay-key-test"))
        ServerKey.service = "local.capsay.tests"
        defer { ServerKey.set("", "api.openai.com"); ServerKey.service = service; d.removePersistentDomain(forName: "capsay-key-test") }
        d.set("sk-test", forKey: "serverKey"); d.set("api.openai.com", forKey: "serverAddress")
        ServerKey.migrate(d)
        XCTAssertNil(d.string(forKey: "serverKey"))
        XCTAssertEqual(ServerKey.get("api.openai.com"), "sk-test")
        XCTAssertEqual(ServerKey.get("openrouter.ai"), "")
        XCTAssertTrue(ServerKey.set("", "api.openai.com"))
        XCTAssertEqual(ServerKey.get("api.openai.com"), "")
    }

    @MainActor func testScreenQuestionsAreRefusedOnlineUnlessAllowed() async {
        UserDefaults.standard.set("api.openai.com", forKey: "serverAddress")
        defer { UserDefaults.standard.removeObject(forKey: "serverAddress") }
        do {
            try await ConversationEngine.read("SECRET", question: "what is this?", about: nil, model: OllamaModel(name: "server:m", size: 0, capabilities: ["completion"])) { _ in }
            XCTFail("sent")
        } catch { XCTAssertEqual(error.localizedDescription, LocalServer.screenRefused) }
    }

    func testRefusalsAndReplies() {
        let renamed = LocalServer.adjusted(["max_tokens": 5], after: "Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens'.")
        XCTAssertEqual(renamed?["max_completion_tokens"] as? Int, 5); XCTAssertNil(renamed?["max_tokens"])
        XCTAssertNil(LocalServer.adjusted(["max_tokens": 5], after: "bad model"))
        XCTAssertFalse(LocalServer.explain(401, "Incorrect key sk-abc", key: "sk-abc").contains("sk-abc"))
        XCTAssertFalse(LocalServer.explain(400, #"{"error":{"message":"no sk-abc"}}"#, key: "sk-abc").contains("sk-abc"))
        let shaped = LocalServer.ollamaShape(["choices": [["delta": ["content": "hi"]]]])
        XCTAssertEqual((shaped?["message"] as? [String: Any])?["content"] as? String, "hi")
    }

    func testStreamedReplies() throws {
        func delta(_ d: [String: Any]) -> [String: Any] { ["choices": [["delta": d]]] }
        var broken = LocalServer.Reply()
        XCTAssertThrowsError(try broken.take(["error": ["message": "out of memory for sk-abc"]], key: "sk-abc")) {
            XCTAssertTrue($0.localizedDescription.contains("out of memory")); XCTAssertFalse($0.localizedDescription.contains("sk-abc"))
        }
        XCTAssertNotNil(try broken.take(["error": NSNull(), "choices": [["delta": ["content": "hi"]]]], key: ""))
        var thinking = LocalServer.Reply()
        _ = try thinking.take(delta(["reasoning_content": "hmm"]), key: "")
        XCTAssertThrowsError(try thinking.finish())
        _ = try thinking.take(delta(["content": "Paris"]), key: "")
        XCTAssertTrue(try thinking.finish().isEmpty)
        // A tool call arrives in pieces, its arguments as text.
        var calling = LocalServer.Reply()
        _ = try calling.take(delta(["tool_calls": [["index": 0, "function": ["name": "open_app", "arguments": "{\"app\":"]]]]), key: "")
        XCTAssertThrowsError(try calling.finish()) // cut off: never run half a command
        _ = try calling.take(delta(["tool_calls": [["index": 0, "function": ["arguments": "\"Notes\"}"]]]]), key: "")
        let function = try XCTUnwrap(calling.finish().first?["function"] as? [String: Any])
        XCTAssertEqual(function["name"] as? String, "open_app"); XCTAssertEqual((function["arguments"] as? [String: Any])?["app"] as? String, "Notes")
    }

    func testOnlyOneListedModelIsPickedByItself() {
        XCTAssertEqual(try? LocalServer.only(["Nomic-Embed-text", "qwen3-8b", "whisper-1"]), "qwen3-8b")
        XCTAssertThrowsError(try LocalServer.only(["a", "b"])); XCTAssertThrowsError(try LocalServer.only([]))
    }

    func testHiddenScreenAnswersLeaveWithTheirQuestions() {
        var page = ChatMessage(role: .assistant, text: "Your balance is $5"); page.fromPage = true
        let history = [ChatMessage(role: .user, text: "open Spotify"), ChatMessage(role: .action, text: "Opened Spotify"),
                       ChatMessage(role: .user, text: "what's on my screen"), page, ChatMessage(role: .user, text: "capital of France?")]
        XCTAssertEqual(ConversationEngine.talk(history, hidesPages: true).map(\.text), ["capital of France?"])
        XCTAssertEqual(ConversationEngine.talk(history).count, 3)
    }
}
