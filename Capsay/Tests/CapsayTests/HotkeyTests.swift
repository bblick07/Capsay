import XCTest
@testable import Capsay

final class HotkeyTests: XCTestCase {
    func testDefaultsAndDistinctKeys() {
        XCTAssertEqual(TalkKey.allCases.first, .capsLock)
        XCTAssertEqual(Set(TalkKey.allCases.map(\.usage)).count, TalkKey.allCases.count)
        XCTAssertEqual(Set(TalkKey.allCases.map(\.keyCode)).count, TalkKey.allCases.count)
        XCTAssertTrue(TapKey.off.keyCodes.isEmpty)
    }
}
