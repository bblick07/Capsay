import XCTest
@testable import Capsay

final class InputHoldTests: XCTestCase {
    func testOutsideATaskNothingIsHeld() throws {
        InputInjector.holds += 1
        try InputInjector.check()
    }

    func testPausingHoldsTheStepUnderWayEvenInItsOwnTask() async throws {
        try await InputInjector.$since.withValue(InputInjector.holds) {
            XCTAssertFalse(InputInjector.interrupted)
            InputInjector.holds += 1
            let held = await Task { InputInjector.interrupted }.value
            XCTAssertTrue(held)
            XCTAssertThrowsError(try InputInjector.check()) { XCTAssertTrue($0 is InputInjector.Held) }
        }
    }

    func testThePointerIsOnlyHandedBackDuringATask() {
        XCTAssertNil(InputInjector.home())
        InputInjector.$since.withValue(InputInjector.holds) { XCTAssertNotNil(InputInjector.home()) }
    }

    func testAHeldClickPostsNothing() async {
        let before = InputInjector.lastPosted
        await InputInjector.$since.withValue(InputInjector.holds - 1) {
            do { try await InputInjector.click(.zero); XCTFail("clicked") } catch {}
        }
        XCTAssertEqual(InputInjector.lastPosted, before)
    }
}
