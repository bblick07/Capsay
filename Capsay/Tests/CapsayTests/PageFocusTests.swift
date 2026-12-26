import XCTest
@testable import Capsay

final class PageFocusTests: XCTestCase {
    /// A course page: about 5,000 characters, with the answers scattered through it.
    static let page: String = {
        var lines = ["Canvas", "Dashboard", "CSE 1321 Programming and Problem Solving", "Fall 2026", "Instructor: Maria Lopez"]
        let filler = ["Read the posted chapter and bring one written question to the discussion section.",
                      "Lab machines are open to everyone with a student card during building hours.",
                      "Slides are uploaded after class, usually by the evening."]
        for week in 1...14 {
            lines.append("Week \(week) module")
            lines += filler
            if week == 9 { lines += ["Final project proposal", "Due December 4 at 11:59 PM", "Worth 150 points"] }
            if week == 12 { lines += ["Office hours", "Tuesdays 2 to 4 PM in Atrium 305"] }
        }
        lines.append("Lost password help desk: extension 4999")
        return lines.joined(separator: "\n")
    }()

    func testKeepsTheAnswerAndCutsTheRest() {
        for (question, answer) in [("when is my final project proposal due?", "December 4"), ("where are office hours?", "Atrium 305"),
                                   ("what's the help desk extension", "4999"), ("who is the instructor?", "Maria Lopez")] {
            let text = PageFocus.pick(Self.page, question: question)
            XCTAssertTrue(text.contains(answer), question)
            XCTAssertLessThanOrEqual(text.count, PageFocus.limit + 60, question)
        }
    }

    func testUnclearQuestionsGetTheWholePage() {
        for question in ["summarize this page", "define these terms", "what's the latest message?", "what did my dad send me?", "what does it say?", "how do I submit the project proposal?",
                         "how many weeks are there?", "is there anything on zebras?"] {
            XCTAssertEqual(PageFocus.pick(Self.page, question: question), Self.page, question)
        }
        XCTAssertEqual(PageFocus.pick("short page", question: "what's due?"), "short page")
    }

    func testSummariesReachTheEndOfALongPage() {
        XCTAssertTrue(QuestionKind.wantsWholePage("summarize the article"))
        XCTAssertFalse(QuestionKind.wantsWholePage("summarize what's on my screen"))
        XCTAssertFalse(QuestionKind.wantsWholePage("when is it due?"))
        let long = String(repeating: "Some sentence here. ", count: 2000) + "The very last words."
        let sample = PageReader.spread(long, limit: 8000)
        XCTAssertLessThanOrEqual(sample.count, 8100)
        XCTAssertTrue(PageReader.spread(String(repeating: "a", count: 9000), limit: 8000).count <= 8100)
        XCTAssertEqual(PageReader.spread("short", limit: 8000), "short")
        let passage = "This sentence is long enough to count as a passage."
        XCTAssertEqual(PageReader.trim([passage, passage, String(repeating: "b", count: 3000), "References", "cited"]).count, 2)
    }

    func testFollowUpsKeepWhatWasRead() {
        let first = PageFocus.excerpt(Self.page, question: "when is my final project proposal due?", after: nil)
        let next = PageFocus.excerpt(Self.page, question: "where are office hours?", after: .init(page: Self.page, text: first))
        XCTAssertTrue(next.hasPrefix(first))
        XCTAssertTrue(next.contains("Atrium 305"))
        XCTAssertEqual(PageFocus.excerpt(Self.page, question: "summarize this page", after: .init(page: Self.page, text: first)), Self.page)
        XCTAssertEqual(PageFocus.excerpt(Self.page, question: "where are office hours?", after: .init(page: Self.page, text: Self.page)), Self.page)
    }

    func testNoticesAMissingAnswer() {
        XCTAssertTrue(PageFocus.saysMissing("I don't see that on the screen."))
        XCTAssertTrue(PageFocus.saysMissing("The price is not listed on this page."))
        XCTAssertFalse(PageFocus.saysMissing("It's due December 4 at 11:59 PM."))
    }

    func testPagesMatchByAddress() {
        let url = URL(string: "https://www.youtube.com/results?search_query=lo+fi")!
        XCTAssertTrue(ScreenSettle.samePage("https://youtube.com/results?search_query=lo%20fi", url))
        XCTAssertFalse(ScreenSettle.samePage("https://www.youtube.com/", url))
        XCTAssertTrue(ScreenSettle.samePage("https://www.amazon.com/", URL(string: "https://www.amazon.com")!))
    }

    func testHardWordsStillFound() {
        let found = HardWords.soundalikes("onomonopea").map(\.word)
        XCTAssertTrue(found.contains("onomatopoeia"))
        XCTAssertEqual(found, found.sorted())
    }

    /// CAPSAY_LIVE=1: the same questions against the real model, whole page and excerpt.
    func testLiveAnswers() async throws {
        guard ProcessInfo.processInfo.environment["CAPSAY_LIVE"] == "1" else { throw XCTSkip("needs Ollama") }
        let model = OllamaModel(name: "qwen3-vl:4b-instruct", size: 0, capabilities: ["vision", "completion"])
        for question in ["when is my final project proposal due?", "where are office hours?", "how much is the final project proposal worth?", "what's on my screen?", "what is the textbook price?"] {
            for text in [Self.page, PageFocus.pick(Self.page, question: question)] {
                let start = Date()
                nonisolated(unsafe) var first: TimeInterval?, reply = ""
                try await ConversationEngine.read(text, question: question, about: nil, app: "Opera GX", model: model) { piece in
                    if first == nil { first = Date().timeIntervalSince(start) }
                    reply += piece
                }
                print("LIVE \(text.count) chars, first words \(String(format: "%.2f", first ?? -1)) s, missing=\(PageFocus.saysMissing(reply)): \(question) -> \(reply)")
            }
        }
    }

    /// CAPSAY_LIVE=1: real documents, questions worded differently from the text, nothing cached.
    func testLiveHard() async throws {
        guard ProcessInfo.processInfo.environment["CAPSAY_LIVE"] == "1" else { throw XCTSkip("needs Ollama") }
        let model = OllamaModel(name: "qwen3-vl:4b-instruct", size: 0, capabilities: ["vision", "completion"])
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let readme = String(try String(contentsOf: root.deletingLastPathComponent().appending(path: "README.md"), encoding: .utf8).prefix(5200))
        let overview = String(try String(contentsOf: root.appending(path: "Docs/Capsay-Product-Overview.md"), encoding: .utf8).prefix(5200))
        for (page, question) in [(readme, "does this work without internet?"), (readme, "how do I install it on a Mac?"), (readme, "what key do I hold to talk?"),
                                 (readme, "can it control my computer?"), (overview, "how much memory do I need?"), (overview, "what version is this?"),
                                 (overview, "is it free?"), (overview, "which speech model does it use?")] {
            for (kind, text) in [("FULL", page), ("PART", PageFocus.pick(page, question: question))] {
                let start = Date()
                nonisolated(unsafe) var first: TimeInterval?, reply = ""
                try await ConversationEngine.read("\(UUID().uuidString.prefix(6))\n" + text, question: question, about: nil, app: "Opera GX", model: model) { piece in
                    if first == nil { first = Date().timeIntervalSince(start) }
                    reply += piece
                }
                print("HARD \(kind) \(text.count) \(String(format: "%.2f", first ?? -1))s missing=\(PageFocus.saysMissing(reply)) | \(question) -> \(reply)")
            }
        }
    }
}
