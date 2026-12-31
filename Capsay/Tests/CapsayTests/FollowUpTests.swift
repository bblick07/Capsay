import XCTest
@testable import Capsay

final class FollowUpTests: XCTestCase {
    func testWhatCouldLeanOnTheLastRequest() {
        for s in ["make it 10", "no, Kendrick Lamar", "what about New York", "tomorrow instead", "and an apple", "send the same thing to Dad", "for saturday I mean"] { XCTAssertTrue(FollowUp.mayBe(s), s) }
        for s in ["thanks", "yes", "click the first one", "scroll down a bit more", "summarize this page", "who is this song by", "read the top comment", "go to the second tab"] { XCTAssertFalse(FollowUp.mayBe(s), s) }
        XCTAssertEqual(FollowUp.bare("and then open Spotify"), "open Spotify")
        XCTAssertTrue(FollowUp.adds("set another one for 20 minutes"))
        XCTAssertFalse(FollowUp.adds("make it 10"))
    }

    func testNothingNobodySaid() {
        let heard = "remind me to call mom at 5 pm make it six"
        XCTAssertTrue(FollowUp.onlySaid("remind me to call mom at 6 pm", heard))
        XCTAssertFalse(FollowUp.onlySaid("remind me to call dad at 6 pm", heard))
        XCTAssertFalse(FollowUp.onlySaid("remind me to call mom at 9 pm", heard))
    }

    func testCapsaysOwnGraphLine() {
        XCTAssertEqual(GraphChange.line("Expression 2: \"y\" equals 5 \"x\" Has graph.")?.number, 2)
        XCTAssertEqual(GraphChange.line("Expression 3:")?.held, "")
        XCTAssertNil(GraphChange.line("Enter search or web address"))
        XCTAssertTrue(GraphChange.reads("\"x\" squared plus \"y\" squared equals 4", as: "x^2+y^2=4"))
        XCTAssertFalse(GraphChange.reads("\"y\" equals 5 \"x\"", as: "x^2+y^2=4"))
        XCTAssertFalse(GraphChange.reads("", as: "y=5x"))
    }

    func testGraphChangeWords() {
        XCTAssertTrue(GraphChange.mayBe("actually make it radius 4", isShape: true))
        XCTAssertTrue(GraphChange.mayBe("make it bigger", isShape: true))
        XCTAssertFalse(GraphChange.mayBe("make it bigger", isShape: false)) // the page
        XCTAssertFalse(GraphChange.mayBe("open Spotify", isShape: true))
        let both = GraphChange.split("make it radius 3 and take a screenshot")
        XCTAssertEqual(both.change, "make it radius 3"); XCTAssertEqual(both.rest, "take a screenshot")
        XCTAssertEqual(SpokenMath.plain(SpokenMath.written("x^2+y^2=16") ?? ""), "x^2+y^2=16")
    }
}
