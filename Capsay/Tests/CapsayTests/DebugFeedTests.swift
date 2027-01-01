import XCTest
@testable import Capsay

@MainActor
final class DebugFeedTests: XCTestCase {
    func testOffByDefaultAndKeptSmallAndPrivate() throws {
        XCTAssertFalse(DebugFeed.on)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("feed-\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        for i in 0..<100 { DebugFeed.append("line \(i)\n", to: file, limit: 200) }
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertLessThan(text.count, 250)
        XCTAssertTrue(text.hasPrefix("line ") && text.hasSuffix("line 99\n"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }
}
