import XCTest
@testable import Capsay

final class CorrectionTests: XCTestCase {
    func testStripsChangeOfMind() {
        XCTAssertEqual(Correction.strip("actually check the calendar"), "check the calendar")
        XCTAssertEqual(Correction.strip("no Thursday, December 17"), "Thursday, December 17")
        XCTAssertEqual(Correction.strip("Actually, open Notes instead"), "open Notes")
        XCTAssertEqual(Correction.strip("no, do open Safari instead."), "open Safari")
        XCTAssertEqual(Correction.strip("wait, I meant Spotify"), "Spotify")
    }

    func testLeavesOrdinaryWordsAlone() {
        XCTAssertNil(Correction.strip("no"))
        XCTAssertNil(Correction.strip("open Notes"))
        XCTAssertNil(Correction.strip("no thanks"))
        XCTAssertNil(Correction.strip("nothing much"))
    }
}

final class CalendarWordsTests: XCTestCase {
    // Wednesday, December 16, 2026, noon.
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12))!

    func day(_ text: String) -> Date? {
        if case .agenda(.day(let d))? = DirectRequest.parse(text, now: now) { return d }
        return nil
    }

    func testDayQuestionsReadTheCalendar() {
        let thursday = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17))!
        XCTAssertEqual(day("what is on Thursday?"), thursday)
        XCTAssertEqual(day("what's in my calendar for Thursday?"), thursday)
        XCTAssertEqual(day("what's happening December 17"), thursday)
        XCTAssertNotNil(day("check the calendar"))
    }

    func testOnlyADateIsADate() {
        let w = When.find(in: "Thursday, December 17", now: now)
        XCTAssertEqual(w.map { Calendar.current.component(.day, from: $0.date) }, 17)
        XCTAssertEqual(w?.rest, "")
    }
}

final class CloseWordsTests: XCTestCase {
    func testCloseThisDownClosesTheWindow() {
        for said in ["close down", "closest down", "close this down", "close it"] {
            XCTAssertEqual(QuickCommand.parse(said, appExists: { _ in true }), .shortcut(Shortcut(["cmd", "w"])!), said)
        }
    }

    func testCloseAnAppQuitsIt() {
        XCTAssertEqual(QuickCommand.parse("close Spotify", appExists: { $0 == "Spotify" }), .system(.quit("Spotify")))
        XCTAssertNil(QuickCommand.parse("close the tab please now", appExists: { _ in false }))
    }
}

final class SoundalikeAppTests: XCTestCase {
    let apps = ["spotify", "safari", "notes", "messages", "calendar", "music", "finder", "operagx", "systemsettings", "photos", "preview", "discord"]

    func testMisheardAppNames() {
        XCTAssertEqual(AppFinder.soundalike("bodify", among: apps).map { apps[$0] }, "spotify")
        XCTAssertEqual(AppFinder.soundalike("spotafy", among: apps).map { apps[$0] }, "spotify")
        XCTAssertEqual(AppFinder.soundalike("discored", among: apps).map { apps[$0] }, "discord")
    }

    func testOrdinaryWordsAreNotApps() {
        for word in ["door", "the weather", "battery", "homework", "something"] {
            XCTAssertNil(AppFinder.soundalike(word, among: apps), word)
        }
    }
}
