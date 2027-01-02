import AppKit
import XCTest
@testable import Capsay

final class TaskBatchTests: XCTestCase {
    func testParsesStepsExpectAndTimeout() throws {
        let batch = try TaskBatch.parse([
            "do": "batch",
            "steps": [["do": "click", "id": 2], ["do": "type", "text": "AA batteries", "enter": true]],
            "expect": ["text": "results", "url": "amazon"],
            "timeout": 2,
        ])
        XCTAssertEqual(batch.steps.count, 2)
        XCTAssertEqual(batch.expect, TaskBatch.Expect(text: "results", control: nil, url: "amazon", app: nil))
        XCTAssertEqual(batch.timeout, 2)
    }

    func testAcceptsActionAsTheKey() throws {
        let batch = try TaskBatch.parse(["steps": [["action": "key", "keys": ["cmd", "t"]]]])
        XCTAssertEqual(batch.steps.first?["do"] as? String, "key")
        XCTAssertTrue(batch.expect.isEmpty)
        XCTAssertEqual(batch.timeout, 3) // default
    }

    func testRejectsEmptyTooLongNestedAndUnsafe() {
        XCTAssertThrowsError(try TaskBatch.parse(["steps": []])) { XCTAssertEqual($0 as? TaskBatch.Failure, .empty) }
        let seven = Array(repeating: ["do": "key", "keys": ["tab"]] as [String: Any], count: 7)
        XCTAssertThrowsError(try TaskBatch.parse(["steps": seven])) { XCTAssertEqual($0 as? TaskBatch.Failure, .tooMany) }
        XCTAssertThrowsError(try TaskBatch.parse(["steps": [["do": "batch", "steps": []]]])) { XCTAssertEqual($0 as? TaskBatch.Failure, .nested) }
        XCTAssertThrowsError(try TaskBatch.parse(["steps": [["do": "done", "say": "hi"]]])) { XCTAssertEqual($0 as? TaskBatch.Failure, .notAllowed("done")) }
        XCTAssertThrowsError(try TaskBatch.parse(["steps": [["do": "click_at", "x": 1, "y": 2]]]))
    }

    func testTimeoutIsClamped() throws {
        XCTAssertEqual(try TaskBatch.parse(["steps": [["do": "wait"]], "timeout": 60]).timeout, 8)
        XCTAssertEqual(try TaskBatch.parse(["steps": [["do": "wait"]], "timeout": 0]).timeout, 0.5)
    }

    func testExpectChecksEveryPartGiven() {
        let e = TaskBatch.Expect(text: "Added to Cart", control: "Proceed", url: "amazon.com", app: "Safari")
        XCTAssertTrue(e.isMet(text: "✔ added to  cart", controls: ["Proceed to checkout"], url: "https://www.amazon.com/cart", app: "Safari"))
        XCTAssertFalse(e.isMet(text: "Added to Cart", controls: ["Go to Cart"], url: "https://www.amazon.com", app: "Safari"))
        XCTAssertFalse(e.isMet(text: "Added to Cart", controls: ["Proceed"], url: "https://ebay.com", app: "Safari"))
        // Text may also be found in a control's label.
        XCTAssertTrue(TaskBatch.Expect(text: "Compose").isMet(text: "", controls: ["Compose"], url: "", app: ""))
    }
}

final class TaskAgentTests: XCTestCase {
    func testParsesOneStepOutOfChatter() {
        XCTAssertEqual(TaskAgent.parse("Sure! {\"do\":\"click\",\"id\":3}")?["id"] as? Int, 3)
        XCTAssertEqual(TaskAgent.parse("{\"action\":\"done\",\"say\":\"ok\"}")?["do"] as? String, "done")
        XCTAssertNil(TaskAgent.parse("I will click the button."))
        XCTAssertNil(TaskAgent.parse("{\"id\":3}"))
    }

    func testFindsControlsByLabelExactBeforeContained() {
        let el = AXUIElementCreateApplication(1)
        func node(_ label: String) -> AXScanner.Node {
            AXScanner.Node(element: el, role: "AXButton", labels: [label], box: .zero, url: nil, inWeb: false, inHeading: false, order: 0)
        }
        let controls = [node("Send Later"), node("Send"), node("Compose")]
        XCTAssertEqual(TaskAgent.control("send", in: controls)?.labels.first, "Send")
        XCTAssertEqual(TaskAgent.control("compo", in: controls)?.labels.first, "Compose")
        XCTAssertNil(TaskAgent.control("Delete", in: controls))
        XCTAssertNil(TaskAgent.control("  ", in: controls))
    }
}

final class TakeoverAndOverlayTests: XCTestCase {
    func testSmallMovesAddUpClicksAndKeysCountAtOnce() {
        XCTAssertLessThan(TakeoverMeter.weight(of: .mouseMoved, dx: 3, dy: 4), TakeoverMeter.threshold)
        XCTAssertEqual(TakeoverMeter.weight(of: .mouseMoved, dx: 30, dy: 40), 50)
        XCTAssertGreaterThan(TakeoverMeter.weight(of: .leftMouseDown, dx: 0, dy: 0), TakeoverMeter.threshold)
        XCTAssertGreaterThan(TakeoverMeter.weight(of: .keyDown, dx: 0, dy: 0), TakeoverMeter.threshold)
    }

    func testOverlayPlacesTargetsOnTheRightScreen() {
        // Main screen 1440 x 900; a second screen above it, 1920 x 1080.
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(TaskOverlay.progress(part: 1, parts: 1, step: 3), "Step 3")
        XCTAssertEqual(TaskOverlay.progress(part: 2, parts: 3, step: 0), "Part 2 of 3")
        XCTAssertEqual(TaskOverlay.progress(part: 2, parts: 3, step: 5), "Part 2 of 3 · Step 5")
        XCTAssertEqual(TaskOverlay.local(CGRect(x: 100, y: 50, width: 20, height: 10), screen: main, primaryHeight: 900),
                       CGRect(x: 94, y: 44, width: 32, height: 22))
        let above = CGRect(x: -200, y: 900, width: 1920, height: 1080) // AppKit coordinates
        // Its top edge is at y = -1080 in Accessibility's coordinates.
        XCTAssertEqual(TaskOverlay.local(CGRect(x: 0, y: -1000, width: 10, height: 10), screen: above, primaryHeight: 900),
                       CGRect(x: 194, y: 74, width: 22, height: 22))
    }

    func testScreenChangeIsTheShareOfCellsThatMoved() {
        let a = [UInt8](repeating: 100, count: 100)
        var b = a
        XCTAssertEqual(ScreenGrab.change(a, b), 0)
        b[0] = 200; b[1] = 110 // one big change, one within the threshold
        XCTAssertEqual(ScreenGrab.change(a, b), 0.01, accuracy: 1e-9)
        XCTAssertEqual(ScreenGrab.change(a, [1, 2]), 1) // different sizes count as all changed
        XCTAssertLessThanOrEqual(ScreenGrab.change(a, b), ScreenSettle.stillEnough)
    }

    func testPointerSpeedsGetFaster() {
        let paces = PointerSpeed.allCases.map(\.pace)
        XCTAssertGreaterThan(paces[0].pause, paces[1].pause)
        XCTAssertGreaterThan(paces[1].pause, paces[2].pause)
        XCTAssertEqual(PointerSpeed.instant.pace.pause, .zero)
    }
}

final class TaskHintTests: XCTestCase {
    func testJobsAreTasksAndCommandsAreNot() {
        for job in ["go to Amazon and get double A batteries", "add double A batteries to my cart", "add double A batteries to my Amazon card",
                    "add double A batteries to cart", "put AA batteries in my Amazon shopping cart",
                    "control my screen and do the Sudoku", "no, can you finish the puzzle?", "find me the cheapest flight to Denver",
                    "sign me up for the Verge newsletter", "turn on do not disturb in system settings", "can you do this for me"] {
            XCTAssertTrue(TaskHint.isTask(job), job)
        }
        for other in ["open Spotify", "open Notes and type buy milk", "go to youtube", "how do I add something to my cart", "how do I solve a sudoku",
                      "what's the weather", "text mom I'm on my way", "search youtube for cats"] {
            XCTAssertFalse(TaskHint.isTask(other), other)
        }
    }
}

final class TaskGuardTests: XCTestCase {
    func testDoneThatTalksAboutNextStepsIsNotTheEnd() {
        XCTAssertTrue(TaskAgent.soundsUnfinished("The time is 3:30. Next, I'll add a Calendar event called Dentist."))
        XCTAssertTrue(TaskAgent.soundsUnfinished("The form is filled and the Finish button is visible."))
        XCTAssertTrue(TaskAgent.soundsUnfinished("I still need to send the message."))
        XCTAssertFalse(TaskAgent.soundsUnfinished("Added the AmazonBasics AA 48 Pack to your cart."))
        XCTAssertFalse(TaskAgent.soundsUnfinished("You're signed up for the newsletter."))
        XCTAssertFalse(TaskAgent.soundsUnfinished("I couldn't find a Save button, so I stopped."))
    }

    func testSameNamedControlsKeepWhichOne() {
        let el = AXUIElementCreateApplication(1)
        let controls = ["Duracell", "Add to Cart", "AmazonBasics", "Add to Cart", "Energizer", "Add to Cart"].enumerated().map {
            AXScanner.Node(element: el, role: "AXButton", labels: [$0.element], box: .zero, url: nil, inWeb: true, inHeading: false, order: $0.offset)
        }
        XCTAssertEqual(TaskAgent.control("Add to Cart", in: controls, occurrence: 1)?.order, 3)
        XCTAssertEqual(TaskAgent.control("Add to Cart", in: controls, occurrence: 2)?.order, 5)
        XCTAssertEqual(TaskAgent.control("Add to Cart", in: controls, occurrence: 9)?.order, 1) // out of range: the first
    }

    @MainActor
    func testSlowStepsAreCutOff() async {
        let start = Date()
        do {
            _ = try await TaskAgent.limited(.milliseconds(200)) { try await Task.sleep(for: .seconds(5)); return 1 }
            XCTFail("should have timed out")
        } catch {
            XCTAssertTrue(error is TaskAgent.StepTookTooLong)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        let quick = try? await TaskAgent.limited(.seconds(2)) { 7 }
        XCTAssertEqual(quick, 7)
    }
}

final class DictationPieceTests: XCTestCase {
    func testShortTextIsOnePieceLongTextSplitsOnSentences() {
        XCTAssertEqual(TranscriptionPipeline.pieces(of: "Hello there. How are you?"), ["Hello there. How are you?"])
        let sentence = "This is a sentence of about sixty characters for the test. "
        let long = String(repeating: sentence, count: 40)
        let pieces = TranscriptionPipeline.pieces(of: long)
        XCTAssertGreaterThan(pieces.count, 3)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 660 && $0.hasSuffix(".") })
        XCTAssertEqual(pieces.joined(separator: " "), long.trimmingCharacters(in: .whitespaces))
    }
}

final class WeakSpotTests: XCTestCase {
    func testAppsOpenedAreListedInOrder() {
        let history = [ChatMessage(role: .user, text: "open Notes"), ChatMessage(role: .action, text: "Opened Notes"),
                       ChatMessage(role: .action, text: "Opened TextEdit"), ChatMessage(role: .action, text: "Opened Pages"),
                       ChatMessage(role: .action, text: "Opened YouTube search for \"jazz\" in Safari"), ChatMessage(role: .action, text: "Quit TextEdit")]
        let line = ActionEngine.appsLine(history)
        XCTAssertTrue(line.hasPrefix("Apps opened in this chat, first to last: Notes, TextEdit, Pages"), line)
        XCTAssertTrue(line.contains("Quit since: TextEdit"))
        XCTAssertEqual(ActionEngine.appsLine([ChatMessage(role: .user, text: "hi")]), "")
    }

    func testSpokenDashDashBecomesAFlag() {
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("run npm install dash dash save dev typescript"), "run npm install --save dev typescript")
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("add a dash of salt"), "add a dash of salt")
    }

    func testSettledOnStillnessOrSteadyAnimation() {
        XCTAssertTrue(ScreenSettle.isSettled([0.4, 0.01, 0.0], elapsed: .milliseconds(200)))
        XCTAssertFalse(ScreenSettle.isSettled([0.6, 0.5, 0.3], elapsed: .seconds(1)))      // still loading
        XCTAssertFalse(ScreenSettle.isSettled([0.08, 0.07, 0.09], elapsed: .milliseconds(250))) // too soon to call it animation
        XCTAssertTrue(ScreenSettle.isSettled([0.5, 0.08, 0.07, 0.09], elapsed: .milliseconds(500))) // a carousel
    }
}

final class AppOrderTests: XCTestCase {
    func testFirstLastAndPreviousApp() {
        let history = ["Opened Notes", "Opened TextEdit", "Opened Pages"].map { ChatMessage(role: .action, text: $0) }
        XCTAssertEqual(ActionEngine.appByOrder("go back to the first app", history: history), "Notes")
        XCTAssertEqual(ActionEngine.appByOrder("switch to the previous app", history: history), "TextEdit")
        XCTAssertEqual(ActionEngine.appByOrder("open the last app", history: history), "Pages")
        XCTAssertNil(ActionEngine.appByOrder("open Safari", history: history))
        XCTAssertNil(ActionEngine.appByOrder("go back to the first app", history: []))
    }
}

final class PictureGateTests: XCTestCase {
    func testPicturesOnlyWhenTheModelAsks() {
        // Normal pages, thin windows and failures: no picture (thin windows get text recognition instead).
        XCTAssertFalse(TaskAgent.needsPicture(controls: 40, textLength: 1500, failStreak: 0, asked: false, careful: false))
        XCTAssertFalse(TaskAgent.needsPicture(controls: 1, textLength: 20, failStreak: 0, asked: false, careful: false))
        XCTAssertFalse(TaskAgent.needsPicture(controls: 40, textLength: 1500, failStreak: 3, asked: false, careful: true))
        XCTAssertTrue(TaskAgent.needsPicture(controls: 40, textLength: 1500, failStreak: 0, asked: true, careful: false))
    }

    func testSettleCapsFitTheBudget() {
        XCTAssertEqual(ScreenSettle.axCap("click"), .milliseconds(250))
        XCTAssertEqual(ScreenSettle.axCap("open_url"), .milliseconds(600))
        XCTAssertLessThanOrEqual(ScreenSettle.axCap("type"), .milliseconds(100))
        XCTAssertEqual(TaskAgent.stepLimit, .seconds(3))
    }
}

final class VersionNumberTests: XCTestCase {
    func testDroppedDotsComeBackOnlyAfterAVersionWord() {
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("Set the version to 3.14 2."), "Set the version to 3.14.2.")
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("update to version 3 point 14 point 2"), "update to version 3.14.2")
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("Install Python 3.12 and Swift 6.2"), "Install Python 3.12 and Swift 6.2")
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("The score was 3 to 2 and pi is 3.14."), "The score was 3 to 2 and pi is 3.14.")
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("I paid 3.14 2 times"), "I paid 3.14 2 times") // no version word
        XCTAssertEqual(TranscriptionPipeline.spokenSymbols("Update to version 2.0.1."), "Update to version 2.0.1.")
    }
}

/// A fake app whose Save button never works.
@MainActor
private final class BrokenSave: TaskWorld {
        func page() async -> String { "" }
    let el = AXUIElementCreateApplication(1)
    var actions = 0
    func look() async -> TaskAgent.Screen {
        var s = TaskAgent.Screen()
        s.appName = "TextEdit"
        s.text = "Untitled - Edited"
        s.controls = [AXScanner.Node(element: el, role: "AXButton", labels: ["Save"], box: .zero, url: nil, inWeb: false, inHeading: false, order: 0)]
        return s
    }
    func perform(_ step: [String: Any]) async throws -> String {
        actions += 1
        throw ActionExecutor.Failure.notFound("Save", "TextEdit")
    }
}

final class FalseSuccessTests: XCTestCase {
    func testPredicate() {
        XCTAssertTrue(TaskAgent.claimsSuccessAfterFailure(lastFailed: true, say: "The document is saved."))
        XCTAssertFalse(TaskAgent.claimsSuccessAfterFailure(lastFailed: true, say: "I couldn't find a Save button."))
        XCTAssertFalse(TaskAgent.claimsSuccessAfterFailure(lastFailed: false, say: "The document is saved."))
    }

    @MainActor
    func testDoneRightAfterAFailedStepIsSentBack() async throws {
        ScreenSettle.disabled = true
        let model = OllamaModel(name: "scripted", size: 0, capabilities: [])
        let agent = TaskAgent(executor: ActionExecutor(), model: model, sees: false)
        let world = BrokenSave()
        agent.world = world
        agent.scriptedReplies = [
            #"{"do":"click","id":1}"#,                                  // fails
            #"{"do":"done","say":"The document has been saved."}"#,     // false: must be sent back
            #"{"do":"done","say":"I couldn't save it: the Save button doesn't respond."}"#, // honest: accepted
        ]
        let result = try await agent.run("Save this document.")
        XCTAssertEqual(result, "I couldn't save it: the Save button doesn't respond.")
        XCTAssertTrue(agent.log.contains { $0.contains("Your last step failed") })
        XCTAssertEqual(world.actions, 1)
        XCTAssertEqual(agent.modelCalls, 3)
    }
}


final class OpeningOnlyTests: XCTestCase {
    func testRequestsThatNeedMoreThanOpeningASite() {
        XCTAssertTrue(TaskHint.asksForMoreThanOpening("add double A batteries to my Amazon card"))
        XCTAssertTrue(TaskHint.asksForMoreThanOpening("order a pizza on DoorDash"))
        XCTAssertFalse(TaskHint.asksForMoreThanOpening("open Amazon"))
        XCTAssertFalse(TaskHint.asksForMoreThanOpening("go to youtube"))
        XCTAssertFalse(TaskHint.asksForMoreThanOpening("look for double A batteries"))
    }
}


final class SiteFirstTests: XCTestCase {
    func testGoalsThatNameASiteStartThere() {
        XCTAssertEqual(TaskAgent.site(in: "add double A batteries to my cart on Amazon")?.host, "www.amazon.com")
        XCTAssertEqual(TaskAgent.site(in: "go to ebay.com and find a camera")?.host, "ebay.com")
        XCTAssertNil(TaskAgent.site(in: "fill in this form with my name"))
    }
}

final class TakeoverWindowTests: XCTestCase {
    func testOnlyTheLastSecondCounts() {
        var meter = TakeoverMeter.Recent()
        let start = Date()
        // A drifting finger: 5 points every half second for a minute never pauses the task.
        for i in 0..<120 { XCTAssertFalse(meter.add(5, at: start.addingTimeInterval(Double(i) * 0.5))) }
        // A real move: 70 points within a second does.
        var hand = TakeoverMeter.Recent()
        XCTAssertFalse(hand.add(30, at: start))
        XCTAssertFalse(hand.add(20, at: start.addingTimeInterval(0.3)))
        XCTAssertTrue(hand.add(20, at: start.addingTimeInterval(0.6)))
    }
}

final class HumanCheckTests: XCTestCase {
    /// On any model, by name, by position, by typing and by key: the check is the user's to do.
    func testCapsayNeverDoesAHumanCheck() {
        let page = ActionContext(bundleID: "com.operasoftware.OperaGX", appName: "Opera GX", isBrowser: true, taskGoal: "buy socks")
        func refused(_ action: MacAction, _ c: ActionContext) -> Bool { ActionPolicy.verdict(action, c) == .refuse(ActionPolicy.humanCheckRefusal) }
        for name in ["I'm not a robot", "I\u{2019}m not a robot", "I am human", "Verify you are human", "Press & Hold", "Please verify that you are human", "hCaptcha challenge", "Widget containing checkbox for hCaptcha security challenge", "reCAPTCHA", "Captcha image"] {
            XCTAssertTrue(refused(.click(name), page), name)
            var asked = page; asked.taskGoal = nil
            XCTAssertTrue(refused(.click(name), asked), "asked for directly: " + name)
            var at = page; at.elementText = "that spot | " + name
            XCTAssertTrue(refused(.click("that spot"), at), "by position: " + name)
            var focus = page; focus.focusedText = name
            XCTAssertTrue(refused(.shortcut(Shortcut(["space"])!), focus), "by key: " + name)
            XCTAssertTrue(refused(.type("a7Kx"), focus), "by typing: " + name)
        }
        // A box with no name on a page that is asking.
        var asking = page; asking.humanCheck = true
        XCTAssertTrue(refused(.click("that spot"), asking))
        XCTAssertTrue(refused(.shortcut(Shortcut(["enter"])!), asking))
        for name in ["Remember me", "I agree to the terms", "Add to Cart", "I'm Not a Robot | Oscar Winner | The New Yorker", "Human Resources", "Robot vacuum", "Verify your email", "Security", "How CAPTCHAs work", "Press"] {
            XCTAssertFalse(refused(.click(name), page), name)
        }
    }

    func testOnlyAPageThatAsksIsAHumanCheck() {
        func check(_ text: String, _ labels: [String] = [], _ url: String = "https://shop.example/") -> Bool { TaskAgent.isHumanCheck(text: text, labels: labels, url: url) }
        XCTAssertTrue(check("shop.example. Checking your browser. Verify you are human by completing the action below."))
        XCTAssertTrue(check(String(repeating: "Name Address City ", count: 100), ["Name", "I'm not a robot", "Send"]), "at the end of a long form")
        XCTAssertFalse(check(String(repeating: "A CAPTCHA is a test to tell people from computers. ", count: 40)), "an article about them")
        XCTAssertFalse(check(String(repeating: "Arrive early for the airport security check. ", count: 40)))
        XCTAssertFalse(check("Sign up", ["Remember me", "I agree to the terms"]))
        XCTAssertFalse(check("Coins", [], "https://shop.example/challenge-coins"))
        XCTAssertTrue(check("", [], "https://shop.example/challenge?next=cart"))
    }

    /// It goes on by itself only when that site shows the page again: not on another tab, a blank page or a second check.
    func testGoesOnOnlyOnceTheCheckIsDone() {
        func gone(_ now: String = "https://www.shop.example/cart", app: Bool = true, empty: Bool = false, check: Bool = false) -> Bool {
            TaskAgent.checkIsGone(was: "https://shop.example/challenge", now: now, sameApp: app, empty: empty, check: check)
        }
        XCTAssertTrue(gone())
        XCTAssertFalse(gone(check: true), "a picture puzzle after the box")
        XCTAssertFalse(gone("https://news.example/"), "another tab")
        XCTAssertFalse(gone(app: false))
        XCTAssertFalse(gone(empty: true), "still loading")
        XCTAssertFalse(gone(""))
    }

    func testFindOutIsNotASiteSearch() {
        XCTAssertNil(TaskAgent.siteSearch("go to IMDb and find out who directed The Matrix"))
        XCTAssertNotNil(TaskAgent.siteSearch("go to GitHub and search for python games"))
    }

    func testBotChecksAreHandedToThePerson() {
        var screen = TaskAgent.Screen()
        screen.text = "Check the box to continue. I am human. Continue shopping"
        XCTAssertTrue(TaskAgent.isHumanCheck(screen))
        screen.text = "AmazonBasics AA 48 Pack $14.49 Add to Cart"
        XCTAssertFalse(TaskAgent.isHumanCheck(screen))
    }
}

final class TaskPermissionTests: XCTestCase {
    func testTasksAskOnlyForMoneyDeletingAndUnaskedSending() {
        let goal = "add double A batteries to my cart on Amazon"
        for quiet in ["Search Amazon", "Add to cart", "Go", "Amazon Basics 48-Pack AA $14.49", "Sort by: Price", "Next page"] {
            XCTAssertFalse(ActionPolicy.needsAskingInTask(quiet, goal: goal), quiet)
        }
        for asks in ["Proceed to checkout", "Buy Now", "Place your order", "Delete", "Sign out", "Send"] {
            XCTAssertTrue(ActionPolicy.needsAskingInTask(asks, goal: goal), asks)
        }
        XCTAssertFalse(ActionPolicy.needsAskingInTask("Send", goal: "email Coach Rivera that I'll be late"))
        XCTAssertTrue(ActionPolicy.needsAskingInTask("Buy Now", goal: "buy AA batteries")) // money always asks
    }
}

final class PartAppTests: XCTestCase {
    func testPartsStartInTheAppTheyName() {
        XCTAssertEqual(TaskAgent.partApp("In Messages, text Mom the dentist time found in part 1"), "Messages")
        XCTAssertEqual(TaskAgent.partApp("In Calendar, add an event called Dentist"), "Calendar")
        XCTAssertEqual(TaskAgent.partApp("In System Settings, turn on Do Not Disturb"), "System Settings")
        XCTAssertNil(TaskAgent.partApp("Add AA batteries to the cart"))
        XCTAssertNil(TaskAgent.partApp("On Amazon, search for AA batteries")) // a website, opened as a site
        XCTAssertTrue(TaskAgent.soundsUnfinished("The time has been noted. Now proceed to text Mom in Messages."))
    }
}

final class RelevanceTests: XCTestCase {
    func testProductsBeatTheHeaderOnAResultsPage() {
        let el = AXUIElementCreateApplication(1)
        var nodes: [AXScanner.Node] = []
        for (i, label) in (["Hello, Michael Account & Lists", "Returns & Orders", "Holiday Deals", "Prime Video", "Subscribe & Save", "Browsing History",
                            "Buy Again", "Whole Foods", "Gift Cards", "Books", "Toys & Games", "TV & Video", "Customer Service"]
                           + ["Amazon Basics 48-Pack AA Alkaline Batteries", "Add to cart", "Duracell AA 24 Count", "Add to cart"]).enumerated() {
            nodes.append(AXScanner.Node(element: el, role: label == "Add to cart" ? "AXButton" : "AXLink", labels: [label], box: .zero,
                                        url: nil, inWeb: true, inHeading: false, order: i))
        }
        let shown = TaskAgent.relevant(nodes, to: "add double A batteries to my cart on Amazon", limit: 6).map { $0.labels[0] }
        XCTAssertTrue(shown.contains("Amazon Basics 48-Pack AA Alkaline Batteries"))
        XCTAssertTrue(shown.contains("Duracell AA 24 Count"))
        XCTAssertEqual(shown.filter { $0 == "Add to cart" }.count, 2)
        XCTAssertFalse(shown.contains("Prime Video"))
    }

    func testTextKeepsPricesAndGoalWords() {
        let pieces = Array(repeating: "Holiday Deals Prime Video Whole Foods Gift Cards", count: 20) + ["Amazon Basics AA 48 Pack $14.49"]
        let text = TaskAgent.relevantText(pieces, to: "add double A batteries to my cart", limit: 120)
        XCTAssertTrue(text.contains("$14.49"))
        XCTAssertLessThanOrEqual(text.count, 120)
    }
}

final class AfterOpeningTests: XCTestCase {
    func testTheModelGetsTheRestOfTheJob() {
        XCTAssertEqual(TaskAgent.afterOpening("go to Amazon and add double A batteries to my cart"), "add double A batteries to my cart (on Amazon)")
        XCTAssertEqual(TaskAgent.afterOpening("Open YouTube, then search for lo-fi beats"), "search for lo-fi beats (on YouTube)")
        XCTAssertEqual(TaskAgent.afterOpening("add double A batteries to my cart on Amazon"), "add double A batteries to my cart on Amazon")
        XCTAssertEqual(TaskAgent.afterOpening("go to Amazon"), "go to Amazon")
    }
}

final class HandOffDoneTests: XCTestCase {
    func testDoneThatLeavesTheJobToThePersonIsSentBack() {
        XCTAssertTrue(TaskAgent.soundsUnfinished("Search for 'double A batteries' on Amazon has been completed. You can now browse the results and add items to your cart."))
        XCTAssertTrue(TaskAgent.soundsUnfinished("The results are up; you'll need to pick one."))
        XCTAssertFalse(TaskAgent.soundsUnfinished("Added Amazon Basics AA 48-Pack to your cart."))
    }

    func testNoSecondSubmitAfterReturn() {
        var screen = TaskAgent.Screen()
        let el = AXUIElementCreateApplication(1)
        screen.controls = [AXScanner.Node(element: el, role: "AXSearchField", labels: ["Search Amazon"], box: .zero, url: nil, inWeb: true, inHeading: false, order: 0),
                           AXScanner.Node(element: el, role: "AXButton", labels: ["Go"], box: .zero, url: nil, inWeb: true, inHeading: false, order: 1)]
        let typed: [String: Any] = ["do": "type", "id": 1, "text": "AA batteries", "enter": true]
        XCTAssertTrue(TaskAgent.isSubmitClick(["do": "click", "id": 2], after: typed, on: screen))
        XCTAssertFalse(TaskAgent.isSubmitClick(["do": "click", "id": 2], after: ["do": "type", "id": 1, "text": "x"], on: screen))
    }
}

/// A shop page whose model wants to stop without adding anything.
@MainActor
private final class Shop: TaskWorld {
    func page() async -> String { "" }
    let el = AXUIElementCreateApplication(1)
    var clicked: [String] = []
    func look() async -> TaskAgent.Screen {
        var s = TaskAgent.Screen()
        s.appName = "Opera"
        s.title = "Amazon.com: AA Batteries 48 Pack"
        s.text = "AA Batteries 48 Pack $15.29"
        s.controls = ["Go to Cart", "Add to cart"].enumerated().map {
            AXScanner.Node(element: el, role: "AXButton", labels: [$0.element], box: .zero, url: nil, inWeb: true, inHeading: false, order: $0.offset)
        }
        return s
    }
    func perform(_ step: [String: Any]) async throws -> String {
        clicked.append(step["target"] as? String ?? "?")
        return "Clicked it"
    }
}

final class CartTaskTests: XCTestCase {
    @MainActor
    private func run(_ replies: [String]) async throws -> (String, [String]) {
        ScreenSettle.disabled = true
        let agent = TaskAgent(executor: ActionExecutor(), model: OllamaModel(name: "scripted", size: 0, capabilities: []), sees: false)
        let shop = Shop()
        agent.world = shop
        agent.scriptedReplies = replies
        return (try await agent.run("add AA batteries to my cart"), shop.clicked)
    }

    @MainActor
    func testGoingToTheCartIsNotAddingToIt() async throws {
        let done = #"{"do":"done","say":"You are in your cart."}"#
        let (result, clicked) = try await run([#"{"do":"click","id":1}"#, done, done, done])
        XCTAssertEqual(clicked, [])
        XCTAssertTrue(result.hasPrefix("I didn't add anything"), result)
    }

    @MainActor
    func testDoneIsAcceptedAfterAddToCart() async throws {
        let (result, clicked) = try await run([#"{"do":"click","id":2}"#, #"{"do":"done","say":"Added them."}"#])
        XCTAssertEqual(clicked, ["Add to cart"])
        XCTAssertEqual(result, "Added them.")
    }

    func testAmazonCheckpointIsABotCheckByItsAddress() {
        XCTAssertTrue(TaskAgent.isHumanCheck(text: "", labels: [], url: "https://www.amazon.com/checkpoint/continue"))
        XCTAssertFalse(TaskAgent.isHumanCheck(text: "Add to cart", labels: [], url: "https://www.amazon.com/s?k=aa+batteries"))
    }
}

final class RightItemTests: XCTestCase {
    private func node(_ role: String, _ label: String, x: CGFloat, y: CGFloat) -> AXScanner.Node {
        AXScanner.Node(element: AXUIElementCreateApplication(1), role: role, labels: [label], box: CGRect(x: x, y: y, width: 200, height: 24),
                       url: nil, inWeb: true, inHeading: false, order: 0)
    }

    func testAHeadsetIsNotBatteries() {
        let goal = "add double A batteries to my card (on Amazon)"
        let headset = node("AXLink", "Razer BlackShark V3 X Wireless Gaming Headset, 70-Hour Battery", x: 800, y: 200)
        let batteries = node("AXLink", "POWEROWL Lithium Batteries AA 16 Pack", x: 100, y: 200)
        let addHeadset = node("AXButton", "Add to cart", x: 800, y: 420), addBatteries = node("AXButton", "Add to cart", x: 100, y: 420)
        let all = [headset, batteries, addHeadset, addBatteries]
        let title = "Amazon.com: double A batteries"
        let wrong = TaskAgent.cartItem(for: addHeadset, among: all, title: title, url: "https://www.amazon.com/s?k=aa")
        let right = TaskAgent.cartItem(for: addBatteries, among: all, title: title, url: "https://www.amazon.com/s?k=aa")
        XCTAssertFalse(TaskAgent.itemMatches(wrong, goal: goal), wrong)
        XCTAssertTrue(TaskAgent.itemMatches(right, goal: goal), right)
        // No item near the button and a home page title: not pressed.
        XCTAssertFalse(TaskAgent.itemMatches(TaskAgent.cartItem(for: addHeadset, among: [addHeadset], title: "Amazon.com. Spend less.", url: "https://www.amazon.com/"), goal: goal))
        // A product page's main button goes by the page title.
        let product = TaskAgent.cartItem(for: addBatteries, among: [addBatteries], title: "Amazon.com: Amazon Basics AA Alkaline Batteries", url: "https://www.amazon.com/dp/B00X")
        XCTAssertTrue(TaskAgent.itemMatches(product, goal: goal))
        XCTAssertFalse(TaskAgent.itemMatches("Energizer AAA Batteries 16 Pack", goal: goal))
    }
}

final class SearchPageTests: XCTestCase {
    func testShoppingJobsOpenTheResultsDirectly() {
        let page = TaskAgent.searchPage(for: "go to Amazon and add double A batteries to my card")
        XCTAssertEqual(page?.item, "AA batteries")
        XCTAssertEqual(page?.url.absoluteString, "https://www.amazon.com/s?k=AA%20batteries")
        XCTAssertEqual(TaskAgent.searchPage(for: "add the cheapest phone case to my eBay cart")?.item, "phone case")
        XCTAssertNil(TaskAgent.searchPage(for: "add this to my Amazon cart"))
        XCTAssertNil(TaskAgent.searchPage(for: "go to Amazon and check my orders"))
    }
}

final class ShortURLTests: XCTestCase {
    func testTrackingIsDroppedSearchIsKept() {
        XCTAssertEqual(TaskAgent.shortURL("https://www.amazon.com/s?k=AA+batteries&crid=2X&sprefix=aa%2Caps&ref=nb_sb_noss_1"), "https://www.amazon.com/s?k=AA+batteries")
        XCTAssertEqual(TaskAgent.shortURL("https://www.amazon.com/Amazon-Basics/dp/B00MNV8E0C/ref=sr_1_3?dib=eyJ2&qid=17"), "https://www.amazon.com/Amazon-Basics/dp/B00MNV8E0C/ref=sr_1_3")
    }

    func testReadyCartButtonSkipsRecentSearches() {
        let el = AXUIElementCreateSystemWide()
        let nodes = [("AXLink", "Double A Batteriesdouble A Batteries", 300.0), ("AXLink", "Duracell Coppertop AA 24 Count", 500),
                     ("AXButton", "Add to cart", 650), ("AXLink", "Amazon Basics 36-Pack AA Alkaline Batteries", 720),
                     ("AXButton", "Add to cart", 950)].enumerated().map { i, n in
            AXScanner.Node(element: el, role: n.0, labels: [n.1], box: CGRect(x: 600, y: n.2, width: 200, height: 30), url: nil, inWeb: true, inHeading: false, order: i)
        }
        let url = "https://www.amazon.com/s?k=AA+batteries"
        func pick(_ goal: String, _ url: String = url) -> Int? {
            TaskAgent.readyCartButton(for: goal, among: nodes, title: "Amazon", url: url)?.order
        }
        XCTAssertEqual(pick("add double A batteries to my cart on Amazon"), 4)
        XCTAssertEqual(pick("add Duracell AA to my cart on Amazon"), 2)
        XCTAssertNil(pick("add the cheapest AA batteries to my cart"))
        XCTAssertNil(pick("add a headset to my cart"))
        XCTAssertNil(pick("add AA batteries to my cart", "https://www.amazon.com/"))
    }
}
