import XCTest
@testable import Capsay

@MainActor final class LiveFailureTests: XCTestCase {
    func testGmailIsNotMail() {
        XCTAssertNil(AppFinder.correctedName("gmail"))
    }

    func testFolders() throws {
        XCTAssertEqual(ActionExecutor.folder("downloads folder"), "Downloads")
        XCTAssertNil(ActionExecutor.folder("photoshop"))
        XCTAssertEqual(try MacAction.parse(#"{"action":"system_control","command":"open downloads"}"#), [.openApp("downloads")])
    }

    func testOpenASiteAndSearchIt() {
        let action = QuickCommand.parse("Open YouTube and search for Minecraft videos", appExists: { _ in false })
        guard case .browse(let url, _)? = action else { return XCTFail("\(String(describing: action))") }
        XCTAssertTrue(url.absoluteString.contains("youtube.com/results?search_query=Minecraft"))
    }

    func testSkipIsNotSkipNavigation() {
        XCTAssertNil(ClickTarget.rank("Skip navigation", "skip"))
        XCTAssertNotNil(ClickTarget.rank("Skip Ad", "skip"))
    }
}
