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

final class TabAndRepeatTests: XCTestCase {
    func testOrdinalTabs() {
        XCTAssertEqual(QuickCommand.parse("go to my first tab", appExists: { _ in false }), .shortcut(Shortcut(["cmd", "1"])!))
        XCTAssertEqual(QuickCommand.parse("go to my first step", appExists: { _ in false }), .shortcut(Shortcut(["cmd", "1"])!))
        XCTAssertEqual(QuickCommand.parse("switch to the last tab", appExists: { _ in false }), .shortcut(Shortcut(["cmd", "9"])!))
    }

    func testSiteInNamedBrowser() {
        XCTAssertEqual(QuickCommand.parse("go to YouTube on Opera GX", appExists: { _ in false }), .openApp("YouTube"))
        XCTAssertEqual(QuickCommand.parse("go to YouTube", appExists: { _ in false }), .openApp("YouTube"))
    }

    @MainActor func testRepeatNeedsAsking() throws {
        let youtube = [try MacAction.browse(url: "youtube.com", query: nil, site: nil)]
        XCTAssertFalse(ConversationModel.asksAgain("fourth time", for: youtube))
        XCTAssertFalse(ConversationModel.asksAgain("actually", for: youtube))
        XCTAssertTrue(ConversationModel.asksAgain("go to YouTube", for: youtube))
        XCTAssertTrue(ConversationModel.asksAgain("do it again", for: youtube))
    }
}

final class TabSwitcherTests: XCTestCase {
    let tabs: [TabSwitcher.Tab] = [
        .init(title: "CarmenCanvas | Logout", url: "https://carmen.osu.edu/Shibboleth.sso/Logout"),
        .init(title: "CarmenCanvas | My Courses", url: "https://carmen.osu.edu/app/courses"),
        .init(title: "CSE2321Syllabus5198-1240.pdf", url: "https://osu.instructure.com/courses/220629/files/1"),
        .init(title: "Inbox", url: "https://osu.instructure.com/conversations"),
        .init(title: "Capsay GitHub Review - Google Gemini", url: "https://gemini.google.com/app/b1"),
        .init(title: "\"capsay\" site:github.com - Google Search", url: "https://www.google.com/search?q=capsay"),
    ]

    func testFindsTabsByNameAddressOrSound() {
        XCTAssertEqual(TabSwitcher.wanted("go to my Gemini tab")?.0, "Gemini"); XCTAssertEqual(TabSwitcher.closing("close the Canvas logout tab"), "Canvas logout"); XCTAssertEqual(TabSwitcher.choose("Canvas logout", among: tabs), 0); XCTAssertEqual(TabSwitcher.loose("switch to the syllabus"), "syllabus"); XCTAssertEqual(QuickCommand.parse("go back to Messages", appExists: { $0 == "Messages" }), .openApp("Messages"))
        XCTAssertEqual(TabSwitcher.choose("Gemini", among: tabs), 4)
        XCTAssertEqual(TabSwitcher.choose("inbox", among: tabs), 3)
        XCTAssertEqual(TabSwitcher.choose("syllabus", among: tabs), 2)
        XCTAssertEqual(TabSwitcher.choose("Jemini", among: tabs), 4)
        XCTAssertEqual(TabSwitcher.choose("my courses", among: tabs), 1)
    }

    func testNoGuessing() {
        XCTAssertNil(TabSwitcher.choose("Netflix", among: tabs))
        XCTAssertNil(TabSwitcher.choose("Carmen", among: tabs)) // two fit equally
        XCTAssertNil(TabSwitcher.wanted("go to my fourth tab"))
    }
}

final class QuestionNotCommandTests: XCTestCase {
    @MainActor func testQuestionsAreNotActedOn() {
        XCTAssertTrue(ConversationModel.isQuestion("okay, so what clothes should I wear if I'm going outside?"))
        XCTAssertFalse(CommandRouter.isCommand("okay, so what clothes should I wear if I'm going outside?"))
        XCTAssertFalse(ConversationModel.asksAgain("what clothes should I wear?", for: [.system(.darkMode(true))]))
        XCTAssertTrue(ConversationModel.asksAgain("can you turn on dark mode?", for: [.system(.darkMode(true))]))
        XCTAssertFalse(ConversationModel.isQuestion("open Spotify"))
    }
}

final class MessageBodyTests: XCTestCase {
    @MainActor func testWordsAfterTextSomeoneAreTheMessage() {
        for said in ["this is a test", "I'm on my way", "running late, be there at 6"] {
            XCTAssertFalse(CommandRouter.isCommand(said), said)
            XCTAssertFalse(ConversationModel.isQuestion(said), said)
        }
        XCTAssertTrue(CommandRouter.isCommand("open Spotify"))
    }
}

final class ClickElsewhereTests: XCTestCase {
    @MainActor func testClickNamesWhereToLook() {
        XCTAssertEqual(ActionExecutor.elsewhere("a Minecraft video on YouTube")?.what, "a Minecraft video")
        XCTAssertEqual(ActionExecutor.elsewhere("a Minecraft video on YouTube")?.place, "youtube")
        XCTAssertEqual(ActionExecutor.elsewhere("Sign in in Opera GX")?.what, "Sign in")
        XCTAssertNil(ActionExecutor.elsewhere("turn on notifications"))
        XCTAssertEqual(ClickTarget("a Minecraft video").kind, .video)
        XCTAssertEqual(ClickTarget("a Minecraft video").topic, ["minecraft"])
        XCTAssertEqual(QuickCommand.parse("click Sign in on Opera GX", appExists: { _ in false }), .click("Sign in on Opera GX"))
    }
}

final class SearchThenClickTests: XCTestCase {
    func testBothStepsAreKept() {
        for said in ["search Captain Sparkle's Hunger Games on YouTube and click the first video",
                     "search YouTube for Captain Sparkle's Hunger Games and play the first one"] {
            let steps = QuickCommand.searchThenClick(said)
            XCTAssertEqual(steps?.count, 2, said)
            XCTAssertEqual(steps?.last, .click("first video"), said)
        }
        XCTAssertNil(QuickCommand.searchThenClick("search Minecraft videos on YouTube"))
    }
}

final class PlayVideoTests: XCTestCase {
    func testPlayAVideo() {
        for said in ["play a Minecraft video", "play an xQc video on YouTube", "can you put on a video about black holes"] {
            XCTAssertEqual(QuickCommand.playVideo(said)?.last, .click("first video"), said)
        }
        XCTAssertNil(QuickCommand.playVideo("play the video"))
        XCTAssertEqual(QuickCommand.playVideo("play a video")?.last, .click("first video"))
        XCTAssertNil(QuickCommand.playVideo("play Stick Season"))
    }
}

final class WatchOnYouTubeTests: XCTestCase {
    func testWatchPlaysIt() {
        XCTAssertEqual(QuickCommand.watchOnYouTube("watch Captain Sporkels Hunger Games on YouTube")?.last, .click("first video"))
        XCTAssertNil(QuickCommand.watchOnYouTube("play the video on YouTube"))
        XCTAssertNil(QuickCommand.watchOnYouTube("watch it on YouTube"))
        XCTAssertNil(QuickCommand.watchOnYouTube("search cats on YouTube"))
    }
}

final class WakeNameTests: XCTestCase {
    func testNameAloneCalls() {
        for said in ["Jarvis, open Spotify", "Jervis open Spotify", "hey Jarvis open Spotify"] {
            XCTAssertEqual(WakePhrase.match(said, name: "Jarvis"), "open Spotify", said)
        }
        XCTAssertEqual(WakePhrase.match("Jarvis.", name: "Jarvis"), "")
        XCTAssertNil(WakePhrase.match("I told Jarvis to stop", name: "Jarvis"))
        XCTAssertNil(WakePhrase.match("service open today", name: "Jarvis"))
        XCTAssertNil(WakePhrase.match("just open Spotify", name: "Jarvis"))
    }
}

final class SpokenMathTests: XCTestCase {
    func testSpokenFormulas() {
        for (said, latex) in [("1 over x", "\\frac{1}{x}"), ("y equals one over x", "y=\\frac{1}{x}"), ("x squared plus 3x", "x^{2}+3x"),
                              ("square root of x minus 2", "\\sqrt{x}-2"), ("sine of x", "\\sin\\left(x\\right)"), ("e to the x", "e^{x}"), ("y = 1/x", "y=\\frac{1}{x}")] {
            XCTAssertEqual(SpokenMath.latex(said), latex, said)
        }
    }

    func testOnlyMathIsGraphed() {
        XCTAssertEqual(SpokenMath.request("graph 1 over x in Desmos"), "\\frac{1}{x}")
        for name in ["dismos", "Des Moines", "desmose", "dismiss"] {
            XCTAssertEqual(SpokenMath.request("graph y equals the absolute value of x squared in \(name)."), "y=\\left|x^{2}\\right|", name)
        }
        for (latex, shown) in [("\\left|x^{3}\\right|", "|x³|"), ("y=\\frac{1}{x}", "y=1/x"), ("\\sqrt{x+1}", "√(x+1)"),
                               ("\\frac{x^{2}}{2}", "x²/2"), ("e^{x}", "e^x"), ("\\sin\\left(x\\right)", "sin(x)")] {
            XCTAssertEqual(SpokenMath.readable(latex), shown, latex)
        }
        XCTAssertEqual(SpokenMath.request("open dismos and graph 1 over x"), "\\frac{1}{x}")
        XCTAssertEqual(SpokenMath.request("open Desmos and plot y equals x squared"), "y=x^{2}")
        XCTAssertEqual(SpokenMath.request("type 2x plus 1", onDesmos: true), "2x+1")
        XCTAssertNil(SpokenMath.request("type 2x plus 1"))
        XCTAssertNil(SpokenMath.request("plot of the movie"))
        XCTAssertNil(SpokenMath.request("add milk to my list", onDesmos: true))
    }
}

final class GraphThatTests: XCTestCase {
    func testThatIsTheLastGraph() {
        XCTAssertEqual(SpokenMath.request("graph the absolute value of that", last: "\\frac{1}{x}"), "\\left|\\frac{1}{x}\\right|")
        XCTAssertEqual(SpokenMath.request("graph the derivative of it", last: "y=x^{2}"), "\\frac{d}{dx}\\left(x^{2}\\right)")
        XCTAssertNil(SpokenMath.request("graph the absolute value of that"))
    }
}

final class PauseVideoTests: XCTestCase {
    func testPauseYouTube() {
        for said in ["pause the YouTube video", "pause YouTube", "stop this video", "pause the video on YouTube"] {
            XCTAssertEqual(QuickCommand.parse(said, appExists: { _ in false }), .system(.pauseVideo), said)
        }
        XCTAssertEqual(QuickCommand.parse("resume the YouTube video", appExists: { _ in false }), .system(.playVideo))
    }
}

final class GoBackTests: XCTestCase {
    func testGoBack() {
        for said in ["go back", "yes, go back. the arrow on the top left", "no, like hit the back arrow on my screen", "click the back button"] {
            XCTAssertEqual(QuickCommand.parse(said, appExists: { _ in false }), .shortcut(Shortcut(["cmd", "["])!), said)
        }
        XCTAssertEqual(QuickCommand.parse("go forward", appExists: { _ in false }), .shortcut(Shortcut(["cmd", "]"])!))
        XCTAssertEqual(try MacAction.parse(#"{"action":"system_control","command":"go back"}"#), [.shortcut(Shortcut(["cmd", "["])!)])
        XCTAssertNotEqual(QuickCommand.parse("go back to Messages", appExists: { $0 == "Messages" }), .shortcut(Shortcut(["cmd", "["])!))
    }
}

final class MisheardPlayTests: XCTestCase {
    func testClayIsPlay() {
        XCTAssertEqual(Correction.misheard("clay in a youtube video"), "play a youtube video")
        XCTAssertEqual(Correction.misheard("Clay a Minecraft video"), "play a Minecraft video")
        XCTAssertEqual(Correction.misheard("search clay videos"), "search clay videos")
        XCTAssertEqual(Correction.misheard("clay pottery"), "clay pottery")
        XCTAssertEqual(QuickCommand.playVideo("play a youtube video")?.last, .click("first video"))
    }
}

final class ClosedTabTests: XCTestCase {
    func testClosedTabNeverQuits() {
        for said in ["closed tab", "close this tab", "Closed the tab.", "close that tap"] {
            XCTAssertEqual(QuickCommand.parse(said, appExists: { _ in true }), .shortcut(Shortcut(["cmd", "w"])!), said)
        }
    }

    func testIntegralsAndTheOriginalFunction() {
        let derivative = #"\frac{d}{dx}\left(\frac{1}{x}\right)"#
        XCTAssertEqual(SpokenMath.latex("derivative of one over x"), derivative)
        XCTAssertEqual(SpokenMath.request("graph the integral of the original function", last: derivative), #"\int_{1}^{x}\frac{1}{t}dt"#)
        XCTAssertEqual(SpokenMath.request("graph the antiderivative of x squared"), #"\int_{0}^{x}t^{2}dt"#)
        XCTAssertEqual(SpokenMath.request("graph the integral of the square root of x dx"), #"\int_{0}^{x}\sqrt{t}dt"#)
        XCTAssertEqual(SpokenMath.request("graph the integral of that function", last: "x^{2}"), #"\int_{0}^{x}t^{2}dt"#)
        XCTAssertEqual(SpokenMath.request("graph the original function", last: #"\int_{0}^{x}\sqrt{t}dt"#), #"\left(\sqrt{x}\right)"#)
        XCTAssertEqual(SpokenMath.readable(#"\int_{1}^{x}\frac{1}{t}dt"#), "∫1/t dt from 1 to x")
    }

    func testDaysUntil() {
        let now = DateComponents(calendar: .current, year: 2026, month: 12, day: 29, hour: 9).date!
        XCTAssertTrue(QuestionKind.daysUntil("how many days until christmas", now: now)!.hasPrefix("361 days"))
        XCTAssertTrue(QuestionKind.daysUntil("how long until january 1st", now: now)!.hasPrefix("3 days"))
        XCTAssertNil(QuestionKind.daysUntil("how long until my pizza is ready", now: now))
    }

    func testEditRequests() {
        for t in ["fix the grammar", "Fix the grammar in what I just wrote.", "fix my spelling in this", "can you make that shorter", "make this sound more professional",
                  "translate this paragraph to Spanish", "proofread this"] { XCTAssertTrue(PhraseBook.isEdit(t), t) }
        for t in ["make it bigger", "make it louder", "translate this page to English", "how do I fix my grammar", "fix my wifi", "make a new tab"] { XCTAssertFalse(PhraseBook.isEdit(t), t) }
    }
}
