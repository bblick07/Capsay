import XCTest
@testable import Capsay

final class KeyChordTests: XCTestCase {
    private func press(_ m: inout KeyStateMachine, at now: Double, shift: Bool = false, down: Bool = true) -> KeyStateMachine.Action? {
        m.handle(.trigger, down: down, isRepeat: false, shift: shift, otherModifiers: false, conversationOpen: false, now: now).action
    }

    func testShiftAndTalkKeyWithinHalfASecondInEitherOrder() {
        var m = KeyStateMachine() // together
        XCTAssertEqual(press(&m, at: 1, shift: true), .toggleConversation)

        m = KeyStateMachine() // Shift let go just before
        XCTAssertEqual(m.shiftDown(now: 1), [])
        XCTAssertEqual(press(&m, at: 1.4), .toggleConversation)

        m = KeyStateMachine() // Shift just after, still holding
        XCTAssertEqual(press(&m, at: 1), .press)
        XCTAssertEqual(m.shiftDown(now: 1.4), [.cancel, .toggleConversation])
        XCTAssertNil(press(&m, at: 2, down: false))

        m = KeyStateMachine() // Shift just after a quick tap
        _ = press(&m, at: 1); _ = press(&m, at: 1.1, down: false)
        XCTAssertEqual(m.shiftDown(now: 1.3), [.cancel, .toggleConversation])
    }

    func testOrdinaryTypingAndDictationAreLeftAlone() {
        var m = KeyStateMachine() // too long apart
        _ = m.shiftDown(now: 1)
        XCTAssertEqual(press(&m, at: 1.8), .press)
        XCTAssertEqual(m.shiftDown(now: 2.6), [])
        XCTAssertEqual(press(&m, at: 3, down: false), .release)

        m = KeyStateMachine() // Shift was for a capital letter
        _ = m.shiftDown(now: 1); m.typed()
        XCTAssertEqual(press(&m, at: 1.2), .press)

        m = KeyStateMachine() // a short dictation, then a capital letter
        _ = press(&m, at: 1); _ = press(&m, at: 1.4, down: false)
        XCTAssertEqual(m.shiftDown(now: 1.45), [])
    }
}
