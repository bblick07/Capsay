import XCTest
@testable import Capsay

final class LocalServerTests: XCTestCase {
    func testLocalAndInternetAddresses() {
        for local in ["localhost:1234", "http://127.0.0.1:8080/v1", "192.168.1.20:1234/v1/", "10.0.0.5", "172.16.3.4:11434", "http://[::1]:1234", "my-pc.local:1234"] {
            XCTAssertEqual(LocalServer.url(local).map(LocalServer.isLocal), true, local)
        }
        for online in ["api.openai.com", "https://openrouter.ai/api/v1", "8.8.8.8", "172.32.0.1", "10.evil.com", "127.0.0.1.evil.com"] {
            XCTAssertEqual(LocalServer.url(online).map(LocalServer.isLocal), false, online)
        }
        XCTAssertEqual(LocalServer.url("api.openai.com")?.scheme, "https")
        for bad in ["", "ftp://localhost", "localhost@evil.com"] { XCTAssertNil(LocalServer.url(bad), bad) }
    }

    func testRequestAndReplyShapes() {
        let shaped = LocalServer.ollamaShape(["choices": [["delta": ["content": "hi"]]]])
        XCTAssertEqual((shaped?["message"] as? [String: Any])?["content"] as? String, "hi")
        XCTAssertNil(LocalServer.ollamaShape(["usage": 1]))
    }
}
