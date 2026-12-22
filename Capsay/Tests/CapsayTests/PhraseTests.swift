import XCTest
@testable import Capsay

/// Where each sentence would go, in the order ConversationModel.respond tries them. Nothing is run.
@MainActor
func route(_ heard: String) -> String {
    let said = Correction.misheard(heard)
    let text = Correction.strip(said) ?? said
    if let step = PhraseBook.match(text) { return "quick \(step)" }
    if CommandRouter.asksWhatHappened(text) { return "history" }
    if let f = SpokenMath.request(text) { return "graph \(f)" }
    if let s = QuickCommand.searchThenClick(text) ?? QuickCommand.playVideo(text) ?? QuickCommand.watchOnYouTube(text) { return "video \(s.count)" }
    let assistant = AssistantRequest.parse(text, routines: [])
    if let a = assistant, !a.isSiri { return "assistant \(a)" }
    if let d = DirectRequest.parse(text, shortcuts: []) { return "direct \(d)" }
    if let a = assistant, a.isSiri { return "siri \(a)" }
    if case .clock = QuestionKind.of(text) { return "clock" }
    if TabSwitcher.wanted(text) != nil || TabSwitcher.closing(text) != nil { return "tab" }
    if TaskHint.isTask(text) { return "task" }
    if let step = QuickCommand.parse(text, appExists: { ["spotify", "notes", "messages", "calendar", "safari", "opera gx", "mail", "discord", "music", "finder", "photos"].contains($0.lowercased()) }) { return "quick \(step)" }
    let kind = QuestionKind.of(text)
    if kind == .page { return "page" }
    if kind == .live { return "live" }
    return CommandRouter.isCommand(text) ? "MODEL-command" : "MODEL-chat"
}

final class PhraseDump: XCTestCase {
    @MainActor func testDump() throws {
        guard let path = ProcessInfo.processInfo.environment["PHRASES"] else { throw XCTSkip("no phrase file") }
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            print("ROUTE \(line) => \(route(String(line)).prefix(110))")
        }
    }
}

final class PhraseBookTests: XCTestCase {
    @MainActor func testEverydayWordingsNeedNoModel() {
        let phrases = ["open up Spotify", "can you open Spotify for me", "pull up my messages", "take me back", "refresh this page", "scroll down a bit",
                       "go to the next tab", "louder", "skip the ad", "go to the next song", "play a video", "zoom in", "full screen",
                       "turn dark mode off", "move this window to the right", "take a note saying call the dentist", "search cats on YouTube"]
        for said in phrases { XCTAssertFalse(route(said).hasPrefix("MODEL") || route(said) == "tab", "\(said) -> \(route(said))") }
    }

    func testListedPhrasesNeverDoAnythingDestructive() {
        for said in ["get rid of Spotify", "empty the trash", "close all tabs", "delete this", "send it"] {
            XCTAssertNil(PhraseBook.match(said), said)
        }
    }

    /// Whatever the model picks, quitting and messaging ask first.
    func testRiskyStepsAsk() {
        for action in [MacAction.system(.quit("Opera GX")), .message(to: "Mom", text: "hi")] {
            let verdict = ActionPolicy.verdict(action, ActionContext(bundleID: "com.operasoftware.OperaGX"))
            if case .run = verdict { XCTFail("\(action) runs without asking") }
        }
    }
}

final class ScreenQuestionTests: XCTestCase {
    func testScreenNamedAfterTheQuestion() {
        for text in ["what are the definitions of the stuff I need to know for the exam, based on my screen?",
                     "Can you define the terms on this page?", "explain the second bullet in this pdf",
                     "when is it due according to the page"] {
            XCTAssertEqual(QuestionKind.of(text), .page, text)
        }
        for text in ["how do I take a screenshot of my screen", "what is a bipartite graph", "share my screen",
                     "how to add a table in this document"] {
            XCTAssertNotEqual(QuestionKind.of(text), .page, text)
        }
    }
}

final class HesitationTests: XCTestCase {
    func testHesitationsDropBeforeCleanup() {
        XCTAssertEqual(TranscriptionPipeline.withoutHesitations("Um, can we do three? Uh, actually two."), "Can we do three, actually two.")
        XCTAssertEqual(TranscriptionPipeline.withoutHesitations("Are you coming? No, I can't."), "Are you coming? No, I can't.")
        for text in ["uh-huh", "Go to UM campus", "um"] { XCTAssertEqual(TranscriptionPipeline.withoutHesitations(text).lowercased(), text.lowercased()) }
    }
}

final class VoiceShortcutTests: XCTestCase {
    func testScratch() {
        for text in ["Scratch that.", "undo that", "Okay, delete that!"] { XCTAssertTrue(VoiceShortcuts.isScratch(text), text) }
        for text in ["scratch that itch", "delete that file", "I said scratch that"] { XCTAssertFalse(VoiceShortcuts.isScratch(text), text) }
    }
    func testSnippets() {
        let saved = "my email = a@b.com\nmy address=1 High St, Columbus"
        XCTAssertEqual(VoiceShortcuts.snippet(for: "My email.", in: saved), "a@b.com")
        XCTAssertEqual(VoiceShortcuts.snippet(for: "Type my address", in: saved), "1 High St, Columbus")
        XCTAssertNil(VoiceShortcuts.snippet(for: "send my email to Bob", in: saved))
    }
}
