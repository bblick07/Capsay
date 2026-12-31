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

    func testTwoQuickTapsAreADoubleTap() {
        var m = KeyStateMachine()
        func tap(_ at: Double, _ length: Double = 0.1) -> KeyStateMachine.Action? { _ = press(&m, at: at); return press(&m, at: at + length, down: false) }
        XCTAssertEqual(tap(1), .release)
        XCTAssertEqual(tap(1.3), .doubleTap)
        XCTAssertEqual(tap(1.6), .release) // a third tap starts over
        m = KeyStateMachine() // too far apart
        _ = tap(1); XCTAssertEqual(tap(1.6), .release)
        m = KeyStateMachine() // a tap, then a real dictation, then a tap
        _ = tap(1); XCTAssertEqual(tap(1.3, 2), .release); XCTAssertEqual(tap(3.4), .release)
        m = KeyStateMachine() // capitals on, a letter, capitals off
        _ = tap(1); m.typed(); XCTAssertEqual(tap(1.3), .release)
        m = KeyStateMachine() // Shift with the second one opens the chat
        _ = tap(1); XCTAssertEqual(press(&m, at: 1.3, shift: true), .toggleConversation); XCTAssertNil(press(&m, at: 1.4, down: false))
    }

    /// Hands-free dictation: the microphone stays open, so every sentence is noticed, one straight after another.
    @MainActor func testLoopGoesFromSentenceToSentence() {
        var turn = false, sentences = 0, quiet = false, loud = 0.0
        let loop = HandsFreeLoop(actions: .init(
            canListen: { true }, isSpeaking: { false }, isAnswering: { false }, isRecording: { turn }, begin: { turn = true },
            finish: { turn = false; sentences += 1 }, abandon: { turn = false }, speechBegan: {}, trim: {}, loudness: { loud }, idle: { quiet = true }))
        loop.idleLimit = 5
        func hear(_ level: Double, _ seconds: Double) { loud = level; for _ in 0..<Int(seconds / 0.05) { loop.step(0.05) } }
        hear(0.002, 1); hear(0.08, 2); hear(0.002, 1.3); hear(0.08, 1.5); hear(0.002, 1.3)
        XCTAssertEqual(sentences, 2)
        XCTAssertFalse(quiet)
        hear(0.002, 5)
        XCTAssertTrue(quiet)
        XCTAssertEqual(sentences, 2)
    }
}
