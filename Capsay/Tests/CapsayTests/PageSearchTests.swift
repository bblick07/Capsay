import XCTest
@testable import Capsay

final class PageSearchTests: XCTestCase {
    func testFindsTheRightPassageAnywhereOnThePage() {
        let filler = (0..<60).map { "The breed was shown at event number \($0) by many owners who liked the dog. " }.joined()
        let page = filler + "\nA study found a life expectancy of 12.7 years for the breed.\n" + filler
        let passages = PageSearch.passages(page)
        XCTAssertTrue(passages.allSatisfy { $0.count <= 400 })
        XCTAssertTrue(PageSearch.best(passages, words: ["life expectancy", "lifespan", "breed"])[0].contains("12.7"))
        XCTAssertTrue(PageSearch.best(passages, words: ["volcano"]).isEmpty)
        // "How many": the passage with the number beats twenty that only repeat the word.
        let harp = (1...20).map { "Harp pedals and the harp pedal board, part \($0) of harp pedals" } + ["A concert harp has seven pedals"]
        XCTAssertFalse(PageSearch.best(harp, words: ["harp", "pedals", "board"]).contains(harp[20]))
        XCTAssertEqual(PageSearch.best(harp, words: ["harp", "pedals", "board"], asked: "on Wikipedia, how many pedals does a harp have").first, harp[20])
        XCTAssertEqual(PageSearch.best(harp, words: ["harp", "pedals", "board"], asked: "on Wikipedia, how many pedals does a harp have").count, 12)
        XCTAssertNil(PageSearch.counting("how old is the Great Pyramid"))
    }

    func testAnAnswerHasToSaySomethingFromThePage() {
        let found = "In 2024, production was led by Brazil with 30% of the total.", asked = "find out which country grows the most coffee"
        XCTAssertTrue(PageSearch.tells("Brazil grows the most.", from: found, asked: asked))
        XCTAssertFalse(PageSearch.tells("The article has been read and the information is provided.", from: found, asked: asked))
        XCTAssertTrue(PageSearch.tells("The page doesn't say.", from: found, asked: asked))
        XCTAssertTrue(PageSearch.tells("Octopuses have three hearts.", from: "They have three hearts", asked: "how many hearts"))
    }

    func testAKeyGivenAsTheStep() {
        XCTAssertEqual(TaskAgent.parse(#"{"do":"enter"}"#)?["keys"] as? [String], ["enter"])
        XCTAssertEqual(TaskAgent.parse(#"{"do":"scroll","direction":"down"}"#)?["do"] as? String, "scroll")
    }
}

final class SpeedAdviceTests: XCTestCase {
    func testSpeedSaysWhenToTryPerformance() {
        let speed = ModelTier.speed.model, performance = ModelTier.performance.model
        for (say, stuck) in [("I kept trying the same thing without getting further, so I stopped.", true), ("I couldn't find the button", false), ("The button is not visible on this page.", false), ("Booking not successful; try again.", false)] {
            XCTAssertTrue(TaskAgent.ended(say, stuck: stuck, model: speed).contains("Performance"), say)
            XCTAssertEqual(TaskAgent.ended(say, stuck: stuck, model: performance), say)
            XCTAssertEqual(TaskAgent.ended(say, stuck: stuck, model: "llama3:8b"), say)
        }
        for say in ["Saturn has 293 known moons.", "Sent the screenshot to Jordan", "The page does not contain information about the cost."] { XCTAssertEqual(TaskAgent.ended(say, stuck: false, model: speed), say) }
    }
}

final class EverydayRequestTests: XCTestCase {
    private func day(_ s: String) -> Date { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.date(from: s)! }

    func testHolidays() {
        for (name, year, want) in [("easter", 2027, "2027-03-28"), ("easter", 2024, "2024-03-31"), ("easter", 2038, "2038-04-25"), ("good friday", 2027, "2027-03-26"), ("thanksgiving", 2027, "2027-11-25"),
                                   ("mother's day", 2027, "2027-05-09"), ("memorial day", 2027, "2027-05-31"), ("labor day", 2027, "2027-09-06")] {
            XCTAssertEqual(Holidays.date(name, in: year, american: true), day(want), name)
        }
        XCTAssertNil(Holidays.date("thanksgiving", in: 2027, american: false))
        let now = day("2026-12-31")
        XCTAssertTrue(Holidays.answer("what day is easter next year", now: now, american: true)!.contains("28"))
        XCTAssertTrue(Holidays.answer("when is thanksgiving", now: now, american: true)!.contains("25"))
        XCTAssertNil(Holidays.answer("when is my dentist appointment", now: now, american: true))
    }

    func testAStandInBecomesAScreenJob() {
        func job(_ step: [String: Any], _ asked: String) -> Bool { ActionEngine.whole([step], asked).first?["action"] as? String == "do_task" }
        func control(_ command: String) -> [String: Any] { ["action": "system_control", "command": command] }
        for (command, asked) in [("note rename this file to homework", "rename this file to homework"), ("sleep", "put my computer to sleep"), ("quit Music", "close everything except Safari"),
                                 ("tile left", "make the window smaller"), ("dark mode on", "make the window smaller")] { XCTAssertTrue(job(control(command), asked), asked) }
        for (command, asked) in [("note the code is blue", "make a note that the code is blue"), ("quit Spotify", "close Spotify"), ("quit TextEdit", "close the one we're not using"), ("tile left", "put this on the left"),
                                 ("dark mode on", "make it darker"), ("reminder feed the cat at 6", "don't let me forget to feed the cat at 6"), ("mute", "turn the volume off")] { XCTAssertFalse(job(control(command), asked), asked) }
        XCTAssertTrue(job(["action": "send_message", "to": "Sam", "text": "I'll be late"], "email Sam that I'll be late"))
        XCTAssertFalse(job(["action": "send_message", "to": "Sam", "text": "I'll be late"], "tell Sam I'll be late"))
        XCTAssertEqual(ActionEngine.whole([["action": "do_task", "goal": "Email Mom"]], "send this link to Mom").first?["goal"] as? String, "send this link to Mom")
    }

    func testSideBySideAndNotes() {
        let apps = { (n: String) in ["safari", "notes"].contains(n.lowercased()) }
        for text in ["put Safari on the left and Notes on the right", "Notes on the right and Safari on the left", "put Safari and Notes side by side please", "Safari on the left side, Notes on the right side"] {
            XCTAssertEqual(QuickCommand.sideBySide(text, appExists: apps), [.openApp("Safari"), .system(.tileLeft), .openApp("Notes"), .system(.tileRight)], text)
        }
        for text in ["put the vase on the left and the lamp on the right", "put Safari on the left"] { XCTAssertNil(QuickCommand.sideBySide(text, appExists: apps), text) }
        for (text, note) in [("jot down milk eggs and bread", "milk eggs and bread"), ("make a note that the code is blue", "the code is blue"), ("note to self, call the bank", "call the bank")] {
            XCTAssertEqual(QuickCommand.parse(text, appExists: { _ in false }), .system(.note(note)), text)
        }
        XCTAssertNil(QuickCommand.parse("write down this address", appExists: { _ in false }))
        XCTAssertNil(QuickCommand.parse("select all and delete it", appExists: { _ in false }))
        XCTAssertFalse(FileFinder.mayAsk("open a new document")); XCTAssertFalse(FileFinder.mayAsk("open my documents folder")); XCTAssertTrue(FileFinder.mayAsk("find the essay I wrote last week"))
    }

    func testOnlyARealReplyCountsAsOne() {
        XCTAssertTrue(OllamaClient.isBroken(nil)); XCTAssertTrue(OllamaClient.isBroken(["done": true]))
        XCTAssertFalse(OllamaClient.isBroken(["done": true, "eval_count": 1])); XCTAssertFalse(OllamaClient.isBroken(["done": true, "done_reason": "load"]))
    }

    /// Thursday, December 31, 2026, 4:30 pm.
    private var now: Date { Calendar.current.date(byAdding: .minute, value: 16 * 60 + 30, to: day("2026-12-31"))! }
    private func parse(_ s: String) -> DirectRequest? { DirectRequest.parse(s, now: now) }
    private func at(_ s: String, _ h: Int, _ m: Int = 0) -> Date { Calendar.current.date(byAdding: .minute, value: h * 60 + m, to: day(s))! }

    func testRemindersAndTimers() {
        func reminder(_ s: String) -> (String, When?)? { if case .reminder(let t, let w)? = parse(s) { return (t, w) }; return nil }
        for (said, title, date, every) in [("remind me every Monday to water the plants", "Water the plants", day("2027-01-04"), "week"), ("remind me every day at 8 am to stretch", "Stretch", at("2027-01-01", 8), "day"),
                                           ("remind me the day after tomorrow to buy milk", "Buy milk", day("2027-01-02"), ""), ("remind me at half past six to start dinner", "Start dinner", at("2026-12-31", 18, 30), ""),
                                           ("remind me at quarter to seven to leave", "Leave", at("2026-12-31", 18, 45), ""), ("remind me on the 12th to pay rent", "Pay rent", day("2027-01-12"), "")] {
            let got = reminder(said)
            XCTAssertEqual(got?.0, title, said); XCTAssertEqual(got?.1?.date, date, said); XCTAssertEqual(got?.1?.every ?? "", every, said)
        }
        XCTAssertNil(parse("set two timers, 5 minutes and 10 minutes"))
        XCTAssertEqual(parse("set a timer for 1 hour and 5 minutes"), .startTimer(seconds: 3900, label: ""))
    }

    func testEvents() {
        for (said, title, date, minutes) in [("schedule lunch with Priya on Tuesday from 12 to 1", "Lunch with Priya", at("2027-01-05", 12), 60), ("put a meeting on my calendar for next Wednesday at 2:30 pm", "meeting", at("2027-01-06", 14, 30), 60),
                                             ("add a dentist appointment at 8 am on the 12th", "Dentist appointment", at("2027-01-12", 8), 60), ("add a two hour study session tonight at 7", "Study session", at("2026-12-31", 19), 120),
                                             ("add flight to Denver January 9th at 6:15 in the morning", "Flight to Denver", at("2027-01-09", 6, 15), 60), ("schedule a meeting from 9 to 5 pm on Friday", "meeting", at("2027-01-01", 9), 480),
                                             ("add dentist appointment Friday at 3", "Dentist appointment", at("2027-01-01", 15), 60)] {
            guard case .addEvent(let t, let w, let m)? = parse(said) else { XCTFail(said); continue }
            XCTAssertEqual(t.lowercased(), title.lowercased(), said); XCTAssertEqual(w.date, date, said); XCTAssertEqual(m, minutes, said)
        }
        for said in ["add bread to my shopping list", "add this song to my playlist", "add eggs", "add a note about the meeting"] { if case .addEvent? = parse(said) { XCTFail(said) } }
    }

    func testCalendarQuestionsStayOnTheCalendar() {
        XCTAssertEqual(parse("what am I doing this weekend"), .agenda(.days(day("2027-01-02"), 2)))
        XCTAssertEqual(parse("what's on my calendar next week"), .agenda(.days(day("2027-01-04"), 7)))
        XCTAssertEqual(parse("what am I doing tomorrow"), .agenda(.day(day("2027-01-01"))))
        XCTAssertEqual(parse("when is my dentist appointment"), .agenda(.find("dentist appointment")))
        XCTAssertEqual(parse("what's on my calendar this week"), .agenda(.week))
        XCTAssertNil(parse("what am I doing wrong"))
    }

    func testClockAndThis() {
        func clock(_ s: String) -> String? { if case .clock(let a) = QuestionKind.of(s, now: now) { return a }; return nil }
        XCTAssertEqual(clock("how long until 5 pm"), "30 minutes."); XCTAssertEqual(clock("how long until noon"), "19 hours and 30 minutes.")
        XCTAssertTrue(clock("what time will it be in 3 hours")!.hasPrefix("7:30")); XCTAssertNil(clock("how long until dinner is ready"))
        XCTAssertTrue(clock("what day is January 20th")!.hasPrefix("Wednesday")); XCTAssertTrue(clock("what day of the week was July 4 1999")!.hasPrefix("Sunday"))
        XCTAssertNil(clock("when was the first moon landing"))
        for s in ["what does this mean", "who is this", "explain this", "summarize this", "how do I spell this"] { XCTAssertEqual(QuestionKind.of(s, now: now), .page, s) }
        XCTAssertTrue(PhraseBook.isEdit("turn this into bullet points")); XCTAssertEqual(PhraseBook.match("make this bold"), .shortcut(Shortcut(["cmd", "b"])!))
        for s in ["share this with Sam", "send this link to Mom", "text that article to Priya"] { XCTAssertTrue(ConversationModel.sharesThis(s), s) }
        for s in ["send that to Sam", "text Sam that I'm late", "send my love to Mom"] { XCTAssertFalse(ConversationModel.sharesThis(s), s) }
    }

    func testMessyRequests() {
        let none = { (_: String) in false }
        XCTAssertEqual(QuickCommand.parse("tell mom I'll be home by six", appExists: none), .message(to: "mom", text: "I'll be home by six"))
        XCTAssertEqual(QuickCommand.parse("let my sister know I'm late", appExists: none), .message(to: "my sister", text: "I'm late"))
        for s in ["tell me a joke", "let me know when it's done", "tell Siri I'm home", "tell the time", "tell Marcus to call me"] { XCTAssertNil(QuickCommand.parse(s, appExists: none), s) }
        func job(_ step: [String: Any], _ asked: String) -> Bool { ActionEngine.whole([step], asked).first?["action"] as? String == "do_task" }
        XCTAssertTrue(job(["action": "send_message", "to": "contact name", "text": "hello"], "type hello and send it"))
        XCTAssertTrue(job(["action": "system_control", "command": "volume up"], "I'm cold")); XCTAssertTrue(ActionEngine.isRemark("I'm cold"))
        XCTAssertFalse(job(["action": "system_control", "command": "volume up"], "I can't hear it"))
        XCTAssertEqual(QuestionKind.of("what's Apple stock at"), .live); XCTAssertEqual(QuestionKind.of("who's the president"), .live)
        XCTAssertTrue(TaskHint.isTask("reply yes")); XCTAssertEqual(PhraseBook.match("next slide"), .shortcut(Shortcut(["right"])!))
        XCTAssertEqual(DirectRequest.parse("shuffle my playlist"), .shuffle(true))
    }

    func testRepeats() {
        for (said, every) in [("every weekday at 7 am", "weekday"), ("every other day", "other day"), ("every other Tuesday at 4", "other week"), ("every year", "year"), ("every Monday", "week"), ("every single day", "day"), ("monthly", "month")] {
            XCTAssertEqual(When.repeating(said)?.every, every, said)
        }
        XCTAssertNil(When.repeating("everything today"))
        let friday = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 20))!
        guard case .reminder(let title, let when?)? = DirectRequest.parse("remind me every weekday at 7 am to pack my bag", now: friday) else { return XCTFail() }
        XCTAssertEqual(title, "Pack my bag"); XCTAssertEqual(Calendar.current.component(.weekday, from: when.date), 2)
    }

    func testWrongKeyOrTool() {
        func job(_ step: [String: Any], _ asked: String) -> Bool { ActionEngine.whole([step], asked).first?["action"] as? String == "do_task" }
        func keys(_ k: String...) -> [String: Any] { ["action": "input_or_shortcut", "shortcut": k] }
        XCTAssertTrue(job(keys("cmd", "w"), "close all tabs")); XCTAssertFalse(job(keys("cmd", "w"), "get rid of this tab"))
        XCTAssertTrue(job(keys("cmd", "s"), "bookmark this page")); XCTAssertFalse(job(keys("cmd", "s"), "save my work"))
        XCTAssertTrue(job(keys("ctrl", "cmd", "f"), "move this window to the other screen")); XCTAssertFalse(job(keys("ctrl", "cmd", "f"), "make it fullscreen"))
        XCTAssertFalse(job(keys("cmd", "c"), "copy the link")); XCTAssertFalse(job(keys("cmd", "shift", "t"), "reopen the tab I just closed"))
        XCTAssertTrue(job(["action": "system_control", "command": "quit this"], "delete this")); XCTAssertFalse(job(["action": "system_control", "command": "quit Notes"], "close Notes"))
        XCTAssertTrue(job(["action": "click_ui_element", "label": "this"], "open this")); XCTAssertTrue(job(["action": "browser_action", "query": "download picture", "site": "google"], "download this picture"))
        XCTAssertFalse(job(["action": "browser_action", "query": "Spotify download", "site": "google"], "download Spotify"))
        XCTAssertEqual(ActionEngine.whole([["action": "do_task", "goal": "Email Sam: 214 Oak Street"]], "send Sam the address 214 Oak Street").first?["goal"] as? String, "send Sam the address 214 Oak Street")
        guard case .reminder(let title, let when?)? = DirectRequest.reminding("soccer practice at 5 every Thursday") else { return XCTFail() }
        XCTAssertEqual(title, "Soccer practice"); XCTAssertEqual(when.every, "week")
    }

    func testAboutCapsayAndTheDay() {
        for s in ["who made you", "are you recording me", "what's your name", "do you save my voice"] { XCTAssertTrue(ActionEngine.aboutItself(s).contains("independent"), s) }
        for s in ["can you open Notes", "what's the weather", "will you send it to Sam", "thank you"] { XCTAssertEqual(ActionEngine.aboutItself(s), "", s) }
        guard case .agenda? = DirectRequest.parse("what was I supposed to do today") else { return XCTFail() }
        XCTAssertEqual(DirectRequest.parse("what do I have to do today"), .reminders)
        XCTAssertEqual(QuestionKind.of("what's the answer to number 3"), .page); XCTAssertEqual(QuestionKind.of("quiz me on this"), .page); XCTAssertNotEqual(QuestionKind.of("what's the answer to life"), .page)
        XCTAssertEqual(PhraseBook.match("show me my downloads folder"), .openApp("Downloads")); XCTAssertEqual(PhraseBook.match("stop"), .system(.pause))
    }

    /// Odd sentences and huge numbers must never crash the readers that see every request first.
    func testOddWordsNeverCrash() {
        let bits = "remind me|set a timer for|every|monday|tomorrow|at|in|half past|quarter to|on the|31st|32nd|0th|99999999999999999999|0|-5|12:75|25:99|am|pm|to|from|until|how long until|what time will it be in|days|minutes|weeks|years|and a half|a|the|this|that|graph|y equals|x squared|divided by|over|derivative of|put|on the left|and|on the right|open|search for|play|note to self|add|calendar|next weekend|when is|easter|february 30|in 0001|in 9999|next year|cancel|make it|volume|150%|\u{201C}|'|\"|\\|(|)|[|*|+|?|.|,|é|😀|\n|call|text|Sam|how many days until|every other|weekday|for|send|tell|let|know".split(separator: "|").map(String.init)
        var odd = ["", " ", "remind me in 99999999999999999999 days to eat", "set a timer for 99999999999999999999 hours", "set a timer for 0 minutes", "when is easter in 0000", "when is easter in 9999", "how many days until february 30",
                   "set volume to 99999999999", "remind me in 5000000 weeks to eat", "what time will it be in 99999999999 hours", "add lunch from 99 to 98 tomorrow", String(repeating: "a", count: 5000), String(repeating: "and then ", count: 500)]
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<3000 { odd.append((0...next(8)).map { _ in bits[next(bits.count)] }.joined(separator: " ")) }
        for t in odd {
            _ = DirectRequest.parse(t); _ = QuestionKind.of(t); _ = QuickCommand.parse(t, appExists: { _ in true }); _ = QuickCommand.sideBySide(t, appExists: { _ in true })
            _ = PhraseBook.match(t); _ = PhraseBook.isEdit(t); _ = SpokenMath.request(t, onDesmos: true, last: nil); _ = TaskHint.isTask(t); _ = AssistantRequest.parse(t, routines: [])
            _ = FollowUp.mayBe(t); _ = TaskExtras.isJob(t); _ = Correction.strip(Correction.misheard(t)); _ = ActionEngine.whole([["action": "system_control", "command": "note x"]], t); _ = FileFinder.mayAsk(t)
        }
    }

    func testUnattendedNeverSends() {
        XCTAssertFalse(ActionPolicy.needsAskingInTask("Send", goal: "email Sam that I'm late"))
        ActionPolicy.unattended = true; defer { ActionPolicy.unattended = false }
        for label in ["Send", "Post", "Reply", "Like", "Follow", "Add to Cart", "Sign in", "Submit", "Install", "Buy now", "Delete"] { XCTAssertTrue(ActionPolicy.needsAskingInTask(label, goal: "email Sam that I'm late"), label) }
        for label in ["Search", "Next", "Search results", "Show more"] { XCTAssertFalse(ActionPolicy.needsAskingInTask(label, goal: "find a recipe"), label) }
    }

    func testOpensAPersonsChat() {
        for (said, who) in ["open my messages with Dana": "Dana", "open my texts with Dana": "Dana", "show me my conversation with my sister": "my sister", "pull up my chat with Dana Reed": "Dana Reed",
                            "go to my messages with mom": "mom", "open Dana's messages": "Dana", "show me the texts from dad": "dad", "open my messages to Dana": "Dana", "Can you open my messages with Dana, please?": "Dana"] {
            XCTAssertEqual(QuickCommand.parse(said, appExists: { _ in false }), .message(to: who, text: ""), said)
        }
        XCTAssertEqual(QuickCommand.parse("Can you mute the sound, please?", appExists: { _ in false }), .system(.mute(true)))
        for said in ["open my messages", "open the chat with Claude", "open the group chat with Sam and Dana", "find my file called messages with Dana", "show me my messages from yesterday", "open my messages with Dana and say hi",
                     "open today's messages", "open my messages with Dana on Instagram", "open my notes from class"] {
            if case .message? = QuickCommand.parse(said, appExists: { _ in false }) { XCTFail(said) }
        }
    }

    func testDerivativeIsRecognised() {
        for (f, g) in [("2x^{2}+3x+4", "4x+3"), ("x^{3}", "3x^{2}"), ("\\sin\\left(x\\right)", "\\cos\\left(x\\right)"), ("e^{x}", "e^{x}"), ("\\frac{1}{x}", "-\\frac{1}{x^{2}}"), ("\\ln\\left(x\\right)", "\\frac{1}{x}"), ("5x", "5")] {
            XCTAssertTrue(SpokenMath.isDerivative(g, of: f), f)
        }
        for (f, g) in [("x^{2}", "x^{3}"), ("2x^{2}+3x+4", "4x+4"), ("x^{2}+y^{2}=9", "2x"), ("x^{2}", "")] { XCTAssertFalse(SpokenMath.isDerivative(g, of: f), f) }
    }
    func testNameSpelledAnotherWay() {
        let people = ["Dana", "Alayna", "Jon", "Marc", "Sara", "Brian", "Mia"]
        for (said, i) in ["Dayna": 0, "Alaina": 1, "John": 2, "Mark": 3, "Sarah": 4, "Bryan": 5] { XCTAssertEqual(ContactFinder.spelledOtherwise(said, from: people), i, said) }
        for said in ["Dan", "Maria", "Sam", "Nathan", "mom"] { XCTAssertNil(ContactFinder.spelledOtherwise(said, from: people), said) }
        XCTAssertNil(ContactFinder.spelledOtherwise("Sara", from: ["Sarah", "Sera"]))
        XCTAssertEqual(ContactFinder.spelledOtherwise("Lena", from: ["Laina", "Liam", "Lou"]), 0)
    }

    func testQuoteEndsAtASentence() {
        XCTAssertEqual(PageSearch.quote("A black hole is a body. … Another."), "The page says: A black hole is a body.")
        let long = "First sentence that goes on for a good while so that it is clearly longer than eighty letters in all. Second one here. " + String(repeating: "word ", count: 80)
        XCTAssertTrue(PageSearch.quote(long).hasSuffix("Second one here."))
    }

    func testWorksOnTheSiteNamed() {
        func search(_ asked: String) -> Bool { ActionEngine.isStandIn(["action": "browser_action", "query": "x", "site": "google"], for: asked) }
        for said in ["find a pancake recipe on Allrecipes and tell me the ingredients", "how long do golden retrievers live, check Wikipedia", "search Google Maps for coffee shops in Denver",
                     "look up the weather and tell me if I need a coat", "go to eBay and find a used bike"] { XCTAssertTrue(search(said), said) }
        for said in ["who owns Amazon", "what's Amazon's stock price", "look up pancake recipes", "google Amazon return policy", "how big is Target", "search for shoes"] { XCTAssertFalse(search(said), said) }
        XCTAssertEqual(TaskAgent.named(in: "search Google Maps for tacos")?.absoluteString, "https://www.google.com/maps")
        XCTAssertNil(TaskAgent.named(in: "write a note about NASA"))
        XCTAssertEqual(TaskAgent.someWebsite(in: "go to the county library's website and find the hours"), "county library")
        XCTAssertNil(TaskAgent.someWebsite(in: "summarize this website")); XCTAssertNil(TaskAgent.someWebsite(in: "open a new website"))
        XCTAssertTrue(ActionEngine.refuses("I cannot see the screen, so I cannot navigate to Wikipedia", "go to Wikipedia, open the page about Saturn and tell me how many moons it has"))
        XCTAssertFalse(ActionEngine.refuses("I can't see why not! Cats open doors.", "why do cats open doors"))
        XCTAssertFalse(ActionEngine.refuses("Saturn has many moons.", "go on about Saturn"))
    }

    func testLooksItUpInsteadOfMakingItUp() {
        XCTAssertEqual(TaskAgent.lookup("look up how tall Mount Everest is and write it in a new note that says Capsay test three"), "how tall Mount Everest is")
        XCTAssertEqual(TaskAgent.lookup("Search for 'how tall is Mount Everest'"), "how tall is Mount Everest")
        XCTAssertEqual(TaskAgent.lookup("find out when the Super Bowl is and text it to Sam"), "when the Super Bowl is")
        for part in ["search for my essay in Finder", "look up Dana in my contacts", "open Notes", "search my email for the receipt"] { XCTAssertNil(TaskAgent.lookup(part), part) }
        let type = ["do": "type", "text": "8849 meters"] as [String: Any], goal = "look up how tall Mount Everest is and write it in a note\n"
        XCTAssertEqual(TaskAgent.inventedDetail(in: type, seen: goal), "8849")
        XCTAssertNil(TaskAgent.inventedDetail(in: type, seen: goal + "Its height is 8,849 m"))
        XCTAssertNil(TaskAgent.inventedDetail(in: type, seen: "write a note about Mount Everest"))
        var c = ActionContext(); c.bundleID = "com.apple.Notes"; c.focusedRole = "AXTextArea"
        XCTAssertEqual(ActionPolicy.verdict(.type("eggs\nmilk"), c), .run)
        c.bundleID = "com.apple.MobileSMS"
        XCTAssertNotEqual(ActionPolicy.verdict(.type("eggs\nmilk"), c), .run)
    }

    func testSurelyOnSite() {
        for said in ["go to Wikipedia, open the page about Saturn and tell me how many moons it has", "how long do golden retrievers live, check Wikipedia", "open Safari, go to example.com and tell me what the heading says",
                     "find a pancake recipe on Allrecipes and tell me the ingredients", "go to Wikipedia, look up octopus, and summarize the page in two sentences"] { XCTAssertTrue(TaskAgent.surelyOnSite(said), said) }
        for said in ["who owns Amazon", "how do I sell on eBay", "go to YouTube and search for cat videos", "open Reddit", "what is Wikipedia", "tell me about Netflix"] { XCTAssertFalse(TaskAgent.surelyOnSite(said), said) }
        func half(_ asked: String) -> Bool { ActionEngine.isStandIn(["action": "browser_action", "query": "x", "site": "google"], for: asked) }
        XCTAssertTrue(half("look up how tall Mount Everest is and write it in a new note"))
        XCTAssertFalse(half("open Google and search for pancakes")); XCTAssertFalse(half("search for salt and pepper shakers"))
    }

    func testEmptyAnswers() {
        XCTAssertTrue(TaskAgent.onlyEchoes("Found the hourly weather forecast for Chicago.", "go to weather.gov and find the weather for Chicago"))
        XCTAssertFalse(TaskAgent.onlyEchoes("It is 31 degrees and cloudy in Chicago.", "go to weather.gov and find the weather for Chicago"))
        XCTAssertFalse(TaskAgent.onlyEchoes("The top post is a sweet outdoor cat that sparks a debate.", "open Reddit and find the top post in r/aww"))
        XCTAssertFalse(TaskAgent.onlyEchoes("Opened Notes.", "open Notes"))
        XCTAssertTrue(TaskAgent.gaveUpTooSoon("Wikipedia has no specific article for 'golden retriever lifespan'"))
        XCTAssertFalse(TaskAgent.gaveUpTooSoon("Golden retrievers live 10 to 12 years."))
        XCTAssertTrue(TaskAgent.needsPerson("I can't go on until you sign in."))
    }

    func testJustOpens() {
        XCTAssertTrue(TaskAgent.justOpens("open TextEdit", "TextEdit"))
        XCTAssertTrue(TaskAgent.justOpens("please open the Maps app.", "Maps"))
        XCTAssertFalse(TaskAgent.justOpens("open Maps and search for Boston", "Maps"))
        XCTAssertFalse(TaskAgent.justOpens("open Maps search for Boston", "Maps"))
        XCTAssertTrue(TaskAgent.strayBrowser("Safari", goal: "find the population of Japan on Wikipedia"))
        XCTAssertFalse(TaskAgent.strayBrowser("Safari", goal: "open Safari and go to CNN"))
        XCTAssertFalse(TaskAgent.strayBrowser("Google Chrome", goal: "look it up in Chrome"))
        XCTAssertFalse(TaskAgent.strayBrowser("Calculator", goal: "find the population of Japan"))
    }

    func testPlaceName() {
        XCTAssertEqual(TaskAgent.placeName(in: "pull up BBC and read me the top headline"), "BBC")
        XCTAssertEqual(TaskAgent.placeName(in: "Can you go to Good Housekeeping, and tell me the first story"), "Good Housekeeping")
        XCTAssertNil(TaskAgent.placeName(in: "open my email and tell me who wrote"))
        XCTAssertNil(TaskAgent.placeName(in: "open this page and read it"))
        XCTAssertNil(TaskAgent.unknownPlace(in: "open Notes and read me the first note"))
        XCTAssertNil(TaskAgent.unknownPlace(in: "open BBC"))
    }

    func testMadeUpNotes() {
        let both: [[String: Any]] = [["action": "browser_action", "query": "calories in a banana"], ["action": "system_control", "command": "note: 105"]]
        XCTAssertTrue(ActionEngine.writesUnseen(both, "look up how many calories are in a banana and write it in a new note"))
        XCTAssertFalse(ActionEngine.writesUnseen(both, "search for pancakes and add a note to call Sam"))
        XCTAssertTrue(TaskAgent.wantsAnswer("go to Wikipedia, open the page about Saturn and tell me how many moons it has"))
        XCTAssertTrue(TaskAgent.wantsAnswer("who wrote The Great Gatsby, look it up on Wikipedia"))
        XCTAssertFalse(TaskAgent.wantsAnswer("open Notes and write a grocery list"))
    }

    func testSearchesAndSwaps() {
        XCTAssertEqual(TaskAgent.mapsSearch("search Google Maps for coffee shops in Denver")?.url.absoluteString, "https://www.google.com/maps/search/coffee%20shops%20in%20Denver")
        XCTAssertEqual(TaskAgent.mapsSearch("find a bike shop on Google Maps")?.item, "a bike shop")
        XCTAssertEqual(TaskAgent.mapsSearch("open Google Maps and search for the Louvre")?.item, "the Louvre")
        XCTAssertNil(TaskAgent.mapsSearch("open Google Maps"))
        XCTAssertNil(TaskAgent.mapsSearch("open Google Maps and tell me where I am"))
        XCTAssertNotNil(TaskAgent.resultLink("https://www.si.edu/hours", on: "https://www.google.com/search?q=Smithsonian"))
        XCTAssertNil(TaskAgent.resultLink("https://www.google.com/doodles", on: "https://www.google.com/search?q=Smithsonian"))
        XCTAssertNil(TaskAgent.resultLink("https://www.si.edu/hours", on: "https://www.npr.org/"))
        XCTAssertEqual(TaskWords.swapped("open Maps and search for Boston", "no, Chicago"), "open Maps and search for Chicago")
        XCTAssertEqual(TaskWords.swapped("look up golden retrievers", "wait, I meant poodles"), "look up poodles")
        XCTAssertNil(TaskWords.swapped("remind me to call about 5", "no, Sam"))
        XCTAssertNil(TaskWords.swapped("search for Boston", "make the map bigger on the screen please"))
        XCTAssertEqual(TaskAgent.parse(#"{"do":"enter":true}"#)?["do"] as? String, "key")
        XCTAssertTrue(TaskAgent.wantsSummary("look up octopus, and summarize the page"))
    }

    func testNeverReplacesTheirWords() {
        func fill(_ t: String, _ old: String, mine: String = "", _ goal: String = "write milk in my note") -> ActionPolicy.Fill { ActionPolicy.filling(t, over: old, mine: mine, goal: goal) }
        XCTAssertEqual(fill("milk", ""), .fresh)
        XCTAssertEqual(fill("milk", "My packing list"), .append)
        XCTAssertEqual(fill("four fruits", "My packing list", "make a new note that lists four fruits"), .needsNew)
        XCTAssertEqual(fill("Capsay\n- Apple", "Capsay\n• Apple"), .already)
        XCTAssertEqual(fill("milk and eggs", "milk", mine: "milk"), .replace)
        XCTAssertEqual(fill("milk", "My packing list", "replace what this note says with milk"), .replace)
        XCTAssertEqual(fill("milk", "🎉🎉"), .append)
        var c = ActionContext(bundleID: "com.operasoftware.OperaGX", appName: "Opera GX", isBrowser: true, focusedRole: "AXTextArea", sturdy: true)
        let enter = MacAction.shortcut(Shortcut(["enter"])!)
        XCTAssertNotEqual(ActionPolicy.verdict(enter, c), .run)
        c.focusedIsSearch = true
        XCTAssertEqual(ActionPolicy.verdict(enter, c), .run)
        XCTAssertTrue(TaskAgent.writesDown("look up the tallest building in the world and put its height in a new note"))
        XCTAssertFalse(TaskAgent.writesDown("go to Wikipedia and tell me how many moons Saturn has"))
        XCTAssertTrue(ActionEngine.leavesSite([["action": "browser_action", "url": "wikipedia.org"], ["action": "browser_action", "query": "origami"]], "open Wikipedia and search for origami"))
    }

    func testWrittenForReal() {
        XCTAssertEqual(PageSearch.withNext("b … d", in: ["a", "b", "c", "d"]), "b c … d")
        XCTAssertEqual(PageSearch.withNext("d", in: ["a", "b", "c", "d"]), "d")
        XCTAssertTrue(TaskAgent.writesNew("open Notes and make a new note that lists four fruits"))
        XCTAssertFalse(TaskAgent.writesNew("open Notes and read me the first note"))
        let enter = MacAction.shortcut(Shortcut(["enter"])!)
        XCTAssertEqual(ActionPolicy.verdict(enter, ActionContext(bundleID: "com.apple.Notes", focusedRole: "AXTextArea", sturdy: true)), .run)
        XCTAssertNotEqual(ActionPolicy.verdict(enter, ActionContext(bundleID: "com.apple.MobileSMS", focusedRole: "AXTextArea", sturdy: true)), .run)
    }

    func testTheirSiteAndHeadlines() {
        XCTAssertTrue(TaskAgent.theirSite("what does NASA stand for, check their website"))
        XCTAssertFalse(TaskAgent.theirSite("what does NASA stand for"))
        let c = ActionContext(bundleID: "com.operasoftware.OperaGX", appName: "Opera GX", isBrowser: true, elementText: "'Dune: Part Three' Stars Share Their Favorite Moments From the Set", taskGoal: "find who played the Joker", sturdy: true)
        XCTAssertEqual(ActionPolicy.verdict(.click("'Dune: Part Three' Stars Share Their Favorite Moments From the Set"), c), .run)
        var button = c; button.elementText = "Share post"
        XCTAssertNotEqual(ActionPolicy.verdict(.click("Share post"), button), .run)
    }

    /// A note's words once renamed a folder in the sidebar.
    func testNeverRenamesByTyping() {
        let sidebar = ["AXCell", "AXRow", "AXOutline", "AXScrollArea"]
        XCTAssertTrue(ActionPolicy.isSomeonesName(old: "Recipes", mine: "", parents: sidebar, goal: "write 95 in a new note"))
        XCTAssertTrue(ActionPolicy.isSomeonesName(old: "New Folder", mine: "", parents: sidebar, goal: "make a new note"))
        XCTAssertFalse(ActionPolicy.isSomeonesName(old: "Recipes", mine: "", parents: sidebar, goal: "rename the Recipes folder to Food"))
        XCTAssertFalse(ActionPolicy.isSomeonesName(old: "Recipes", mine: "", parents: ["AXGroup", "AXWindow"], goal: "write 95"))
        let enter = MacAction.shortcut(Shortcut(["enter"])!)
        XCTAssertNotEqual(ActionPolicy.verdict(enter, ActionContext(bundleID: "com.apple.Notes", focusedRole: "AXTextField", sturdy: true)), .run)
    }

    func testOpenSum() {
        XCTAssertTrue(ActionPolicy.isOpenSum("64*"))
        XCTAssertFalse(ActionPolicy.isOpenSum("18/100="))
        XCTAssertFalse(ActionPolicy.isOpenSum(""))
    }

    func testTheSiteGoneTo() {
        XCTAssertEqual(TaskAgent.site(in: "go to Wikipedia and tell me how long the Amazon River is")?.host, "www.wikipedia.org")
        XCTAssertNil(TaskAgent.site(in: "how long is the Amazon River"))
        XCTAssertEqual(TaskAgent.site(in: "add batteries to my Amazon cart")?.host, "www.amazon.com")
        XCTAssertEqual(TaskAgent.site(in: "Amazon")?.host, "www.amazon.com")
    }

    func testSiteSearchAndOwnTabs() {
        XCTAssertEqual(TaskAgent.results(for: "Amazon River", on: "https://www.wikipedia.org/")?.absoluteString, "https://en.wikipedia.org/w/index.php?search=Amazon%20River")
        XCTAssertEqual(TaskAgent.results(for: "AT&T", on: "https://www.imdb.com/title/x")?.absoluteString, "https://www.imdb.com/find/?q=AT%26T")
        XCTAssertNil(TaskAgent.results(for: "fees", on: "https://notwikipedia.org/"))
    }

    /// Lost after a search, it went into the browser's settings and changed the default search engine.
    func testLeavesTheBrowserAlone() {
        func own(_ label: String, _ inWeb: Bool, _ page: String, _ goal: String) -> Bool { TaskAgent.isBrowsersOwn(label, role: "AXButton", inWeb: inWeb, page: page, goal: goal) }
        let site = "https://en.wikipedia.org/", goal = "go to Wikipedia and tell me how long the Amazon River is"
        XCTAssertTrue(own("Easy setup", false, site, goal))
        XCTAssertTrue(own("New tab", false, site, goal))
        XCTAssertTrue(own("Make default", true, "opera://settings/searchEngines", goal))
        XCTAssertTrue(own("Make default", true, "chrome://settings", goal))
        XCTAssertFalse(own("Back", false, site, goal))
        XCTAssertFalse(own("Search box", true, "opera://startpage", goal))
        XCTAssertFalse(own("Amazon River", true, site, goal))
        XCTAssertFalse(own("New tab", false, site, "open a new tab"))
        XCTAssertFalse(own("Make default", true, "opera://settings", "make DuckDuckGo my default search engine"))
        XCTAssertTrue(TaskAgent.asksWeb("look up how many ounces are in a gallon"))
        XCTAssertFalse(TaskAgent.asksWeb("look up Saturn"))
    }

    func testStaysOnTheSiteAskedFor() {
        let page = "https://en.wikipedia.org/w/index.php?search=x", goal = "how many bones are in the human body, check Wikipedia"
        XCTAssertTrue(TaskAgent.leads("https://en.wikisource.org/wiki/X", off: page, goal: goal))
        XCTAssertFalse(TaskAgent.leads("https://simple.wikipedia.org/wiki/X", off: page, goal: goal))
        XCTAssertFalse(TaskAgent.leads("https://example.com", off: "https://www.google.com/search?q=x", goal: "find out who wrote Frankenstein"))
        XCTAssertFalse(TaskAgent.leads(nil, off: page, goal: goal))
    }

    func testOnlyWhatWasAsked() {
        XCTAssertTrue(TaskAgent.keepsSomething("Save Recipe", goal: "find a meatloaf recipe and tell me the temperature"))
        XCTAssertFalse(TaskAgent.keepsSomething("Save Recipe", goal: "find a meatloaf recipe and save it"))
        XCTAssertFalse(TaskAgent.keepsSomething("Save Recipe PORK MEATLOAF RECIPES Ann's Sister's Meatloaf", goal: "find a meatloaf recipe"))
        XCTAssertFalse(TaskAgent.keepsSomething("Reviews", goal: "find a meatloaf recipe"))
        XCTAssertFalse(TaskAgent.keepsSomething("Subscribe", goal: "Sign me up for the newsletter on this page"))
        XCTAssertFalse(TaskAgent.keepsSomething("Subscribe", goal: "go to this site and sign me up"))
        XCTAssertTrue(TaskAgent.keepsSomething("SAVE", goal: "find a brownie recipe on Allrecipes and tell me what temperature to bake them at"))
    }

    func testStoriesAndDates() {
        XCTAssertEqual(TaskAgent.stories(["LIVE CBS News 24/7", "New Year's celebrations ring in 2027"], on: "https://www.cbsnews.com/"), ["New Year's celebrations ring in 2027"])
        XCTAssertEqual(TaskAgent.stories(["An unprecedented year for space"], on: "https://www.npr.org/"), ["An unprecedented year for space"])
        XCTAssertEqual(TaskAgent.stories(["ABC News Live: New Year's Eve"], on: "https://abcnews.go.com/"), ["ABC News Live: New Year's Eve"])
        XCTAssertEqual(TaskAgent.dated("who painted the Mona Lisa"), "")
        XCTAssertTrue(TaskAgent.dated("find out when the next full moon is", now: Date(timeIntervalSince1970: 1_798_800_000)).contains("2027"))
        XCTAssertTrue(TaskAgent.looksUpInApp("open Dictionary and look up concise and tell me what it means"))
        XCTAssertTrue(PageSearch.tells("The page title confirms the Volga is the longest river in Europe.", from: ", the longest river in Europe\nVolga - Wikipedia", asked: "what is the longest river in Europe"))
        XCTAssertFalse(PageSearch.tells("The page title explicitly confirms it.", from: "title confirms explicitly", asked: "what is the longest river"))
    }

    func testOwnResult() {
        let google = "https://www.google.com/search?q=x"
        XCTAssertEqual(TaskAgent.ownResult("CBS News", among: [nil, "https://www.google.com/doodles", "https://www.cbsnews.com/"], on: google), 2)
        XCTAssertEqual(TaskAgent.ownResult("the Guardian", among: ["https://en.wikipedia.org/wiki/The_Guardian", "https://www.theguardian.com/us"], on: google), 1)
        XCTAssertEqual(TaskAgent.ownResult("Time", among: ["https://time.is/", "https://time.com/"], on: google), 1)
        XCTAssertNil(TaskAgent.ownResult("county library", among: ["https://www.example.org/"], on: google))
        XCTAssertNil(TaskAgent.ownResult("CBS News", among: ["https://www.cbsnews.com/"], on: "https://www.example.org/"))
        XCTAssertTrue(PageSearch.names("The page confirms the Volga is the answer.", asked: "what is the longest river in Europe"))
        XCTAssertFalse(PageSearch.names("The page has the information.", asked: "what is the longest river in Europe"))
    }

    func testPercentAndPastDates() {
        XCTAssertEqual(TaskAgent.percentSum("open Calculator and work out 15 percent of 240"), "15*240/100=")
        XCTAssertEqual(TaskAgent.percentSum("what's 7.5% of $80"), "7.5*80/100=")
        XCTAssertEqual(TaskAgent.percentSum("15 percent of 240 plus 9"), "15*240/100+9=")
        XCTAssertEqual(TaskAgent.percentSum("20% of $50 minus 3."), "20*50/100-3=")
        XCTAssertNil(TaskAgent.percentSum("15 percent of 240 plus 9 plus 4"))
        XCTAssertNil(TaskAgent.percentSum("15 percent of 240 times 2"))
        for goal in ["15 percent of 240 plus 9", "half of 80 plus 6", "12 percent of 50 times 3"] { XCTAssertNil(TaskAgent.plainSum(goal), goal) }
        XCTAssertNil(TaskAgent.percentSum("work out 1250 divided by 8"))
        let now = Date(timeIntervalSince1970: 1_798_800_000) // January 1, 2027
        XCTAssertTrue(TaskAgent.alreadyOver("It is on Wednesday, December 23, 2026.", goal: "when is the next full moon", now: now))
        XCTAssertFalse(TaskAgent.alreadyOver("It is on January 22, 2027.", goal: "when is the next full moon", now: now))
        XCTAssertFalse(TaskAgent.alreadyOver("It was on July 20, 1969.", goal: "when was the moon landing", now: now))
        XCTAssertTrue(TaskAgent.asksAnew("look up how many ounces are in a pound"))
        XCTAssertFalse(TaskAgent.asksAnew("find out what this article says about Mars"))
    }

    func testHeadlineLabelsAndReplacedWords() {
        XCTAssertEqual(TaskAgent.stories(["SIGN UP FOR OUR NEWSLETTERS", "Trump warns that Iran is misbehaving"], on: "https://www.cnn.com/"), ["Trump warns that Iran is misbehaving"])
        XCTAssertTrue(TaskAgent.wantsHeadlines("open CNN and tell me two headlines", on: "www.cnn.com"))
        XCTAssertFalse(TaskAgent.wantsHeadlines("open CNN and tell me two headlines", on: "google.com/search?q=CNN"))
        XCTAssertEqual(TaskAgent.content("open Maps and search for the Grand Canyon").subtracting(TaskAgent.content("open Maps and search for Yosemite")), ["grand", "canyon"])
    }

    func testLoudLabelsAndThisYear() {
        let heads = ["REAL ESTATE LISTINGS Check home prices", "SUBSCRIBE NOW $1 for the first 4 weeks", "picture-1x1 (5).jpg of the day", "US State Department issues rare warning", "LIVE North America rings in the new year"]
        XCTAssertEqual(TaskAgent.stories(heads, on: "https://www.usatoday.com/"), Array(heads.suffix(2)))
        XCTAssertEqual(TaskAgent.lookup("look up when Easter is this year"), "when Easter is this year")
        XCTAssertNil(TaskAgent.lookup("look up what this says"))
        XCTAssertTrue(TaskAgent.asksAnew("look up when Easter is this year"))
    }

    func testPlainSums() {
        XCTAssertEqual(TaskAgent.plainSum("open Calculator and work out 1000 minus 387"), "1000-387=")
        XCTAssertEqual(TaskAgent.plainSum("work out 19 times 23 plus 4"), "19*23+4=")
        XCTAssertEqual(TaskAgent.plainSum("what's 1,250.5 divided by 8"), "1250.5/8=")
        XCTAssertNil(TaskAgent.plainSum("work out 5 plus 3 squared"))
        XCTAssertNil(TaskAgent.plainSum("work out 15 percent of 240"))
        XCTAssertNil(TaskAgent.plainSum("work out 100 minus 20 percent"))
        XCTAssertNil(TaskAgent.plainSum("work out 2 plus 2, then 3 plus 3"))
    }

    func testNewsNamesAndWeather() {
        XCTAssertEqual(TaskAgent.stories(["Weather in Springfield: 26°F Mostly Clear", "Cities around the globe ring in 2027"], on: "https://www.usatoday.com/"), ["Cities around the globe ring in 2027"])
        XCTAssertNil(AppFinder.installed("Time", fuzzy: false, partial: false))
        XCTAssertNotNil(AppFinder.installed("Time Machine", fuzzy: false, partial: false))
        XCTAssertEqual(TaskAgent.unknownPlace(in: "open Time and tell me the top headline"), "Time")
    }

    func testSiteSearchAndAskedOnline() {
        XCTAssertEqual(TaskAgent.siteSearch("go to GitHub and search for python games")?.url.host, "github.com")
        XCTAssertNil(TaskAgent.siteSearch("open YouTube and search for how to tie a tie"))
        XCTAssertEqual(TaskAgent.siteSearch("go to IMDb and search for Back to the Future")?.url.host, "www.imdb.com")
        XCTAssertEqual(TaskAgent.partApp("In Calculator, multiply 64 by 32 and tell me the answer"), "Calculator")
        XCTAssertNil(TaskAgent.siteSearch("open Wikipedia and search for black holes, then tell me what they are"))
        XCTAssertNil(TaskAgent.siteSearch("open Notes and search for recipes"))
        XCTAssertEqual(TaskAgent.askedOnline("how much does a blue whale weigh? look it up online"), "how much does a blue whale weigh")
        XCTAssertNil(TaskAgent.askedOnline("what's the weather like in Chicago right now, look it up"))
        XCTAssertNil(TaskAgent.askedOnline("who played Indiana Jones, look it up on IMDb"))
        XCTAssertEqual(TaskAgent.someWebsite(in: "pull up the NASA website and tell me what it's about"), "NASA")
        let typed = TaskAgent.several(#"{"do":"type","id":11,"text":"black holes"} / {"do":"enter":true}"#)
        XCTAssertEqual(typed?["do"] as? String, "type")
        XCTAssertEqual(typed?["enter"] as? Bool, true)
    }

    func testHeadlines() {
        XCTAssertTrue(TaskAgent.wantsHeadlines("open Reuters and tell me one headline", on: "https://www.reuters.com/"))
        XCTAssertFalse(TaskAgent.wantsHeadlines("open Reuters and tell me one headline", on: "https://www.google.com/search?q=Reuters"))
        XCTAssertFalse(TaskAgent.wantsHeadlines("who wrote Frankenstein", on: "https://www.reuters.com/"))
        XCTAssertTrue(TaskAgent.surelyOnSite("who played Indiana Jones, look it up on IMDb"))
    }

    func testFindingThePageIsNoAnswer() {
        XCTAssertEqual(TaskWords.swapped("open Maps and search for Fenway Park", "wait, Wrigley Field"), "open Maps and search for Wrigley Field")
        let goal = "what is the tallest waterfall in the world, check Wikipedia"
        XCTAssertTrue(TaskAgent.onlyEchoes("Goal reached: Found the Wikipedia page about the tallest waterfall in the world.", goal))
        XCTAssertTrue(TaskAgent.gaveUpTooSoon("The page 'Tallest waterfall in the world' does not exist."))
        XCTAssertFalse(TaskAgent.onlyEchoes("Angel Falls in Venezuela is the tallest waterfall in the world.", goal))
    }
}
