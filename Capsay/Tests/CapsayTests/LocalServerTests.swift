import ApplicationServices
import XCTest
@testable import Capsay

final class LocalServerTests: XCTestCase {
    func testAddresses() {
        for local in ["localhost:1234", "http://127.0.0.1:8080/v1", "192.168.1.20:1234/v1/", "10.0.0.5", "172.16.3.4:11434", "http://[::1]:1234", "my-pc.local:1234"] {
            XCTAssertEqual(LocalServer.url(local).map(LocalServer.isLocal), true, local)
        }
        for online in ["api.openai.com", "https://openrouter.ai/api/v1", "8.8.8.8", "172.32.0.1", "10.evil.com", "127.0.0.1.evil.com"] {
            XCTAssertEqual(LocalServer.url(online).map(LocalServer.isLocal), false, online)
        }
        for bad in ["", "ftp://localhost", "localhost@evil.com", "http://api.openai.com"] { XCTAssertNil(LocalServer.url(bad), bad) }
        let roots = ["localhost:1234": "http://localhost:1234/v1", "api.openai.com/v1/": "https://api.openai.com/v1",
                     "https://openrouter.ai/api": "https://openrouter.ai/api/v1", "openrouter.ai/api/v1/chat/completions": "https://openrouter.ai/api/v1",
                     "generativelanguage.googleapis.com": "https://generativelanguage.googleapis.com/v1beta/openai",
                     "https://generativelanguage.googleapis.com/v1beta/openai/": "https://generativelanguage.googleapis.com/v1beta/openai"]
        for (typed, root) in roots { XCTAssertEqual(LocalServer.url(typed)?.absoluteString, root, typed) }
    }

    /// Builds real outgoing requests and reads their bodies.
    func testPrivateDataLeavesOnlyWhenAllowed() throws {
        let d = UserDefaults.standard, file = MemoryStore.file
        MemoryStore.file = FileManager.default.temporaryDirectory.appendingPathComponent("capsay-test-memory.txt")
        defer {
            try? FileManager.default.removeItem(at: MemoryStore.file); MemoryStore.file = file
            for key in ["serverAddress", "serverSees", "serverShareScreen", "serverShareMemory"] { d.removeObject(forKey: key) }
        }
        try MemoryStore.add("My dog is called Biscuit")
        let body: [String: Any] = ["model": "server:m", "messages": [
            ["role": "system", "content": "Hi\n\nThe user asked you to remember: My dog is called Biscuit"],
            ["role": "user", "content": "what did I say? my dog is called biscuit", "images": ["SCREENSHOT"]]]]
        func sent() throws -> String { String(decoding: try XCTUnwrap(LocalServer.request(body, timeout: 1).httpBody), as: UTF8.self) }
        d.set(true, forKey: "serverSees")
        d.set("api.openai.com", forKey: "serverAddress")
        var out = try sent()
        XCTAssertFalse(out.lowercased().contains("biscuit")); XCTAssertFalse(out.contains("SCREENSHOT"))
        d.set(true, forKey: "serverShareScreen"); d.set(true, forKey: "serverShareMemory")
        out = try sent()
        XCTAssertTrue(out.contains("Biscuit")); XCTAssertTrue(out.contains("SCREENSHOT"))
        d.set(false, forKey: "serverShareScreen"); d.set(false, forKey: "serverShareMemory")
        d.set("localhost:1234", forKey: "serverAddress")
        out = try sent()
        XCTAssertTrue(out.contains("Biscuit")); XCTAssertTrue(out.contains("SCREENSHOT"))
        d.set(false, forKey: "serverSees")
        XCTAssertFalse(try sent().contains("SCREENSHOT"))
    }

    func testKeyIsKeptInTheKeychainAndMovedOutOfSettings() throws {
        let service = ServerKey.service, d = try XCTUnwrap(UserDefaults(suiteName: "capsay-key-test"))
        ServerKey.service = "local.capsay.tests"
        defer { ServerKey.set("", "api.openai.com"); ServerKey.service = service; d.removePersistentDomain(forName: "capsay-key-test") }
        d.set("sk-test", forKey: "serverKey"); d.set("api.openai.com", forKey: "serverAddress")
        ServerKey.migrate(d)
        XCTAssertNil(d.string(forKey: "serverKey"))
        XCTAssertEqual(ServerKey.get("api.openai.com"), "sk-test")
        XCTAssertEqual(ServerKey.get("openrouter.ai"), "")
        XCTAssertTrue(ServerKey.set("", "api.openai.com"))
        XCTAssertEqual(ServerKey.get("api.openai.com"), "")
    }

    @MainActor func testScreenQuestionsAreRefusedOnlineUnlessAllowed() async {
        UserDefaults.standard.set("api.openai.com", forKey: "serverAddress")
        defer { UserDefaults.standard.removeObject(forKey: "serverAddress") }
        do {
            try await ConversationEngine.read("SECRET", question: "what is this?", about: nil, model: OllamaModel(name: "server:m", size: 0, capabilities: ["completion"])) { _ in }
            XCTFail("sent")
        } catch { XCTAssertEqual(error.localizedDescription, LocalServer.screenRefused) }
    }

    func testRefusalsAndReplies() {
        let renamed = LocalServer.adjusted(["max_tokens": 5], after: "Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens'.")
        XCTAssertEqual(renamed?["max_completion_tokens"] as? Int, 5); XCTAssertNil(renamed?["max_tokens"])
        XCTAssertNil(LocalServer.adjusted(["max_tokens": 5], after: "bad model"))
        XCTAssertFalse(LocalServer.explain(401, "Incorrect key sk-abc", key: "sk-abc").contains("sk-abc"))
        XCTAssertFalse(LocalServer.explain(400, #"{"error":{"message":"no sk-abc"}}"#, key: "sk-abc").contains("sk-abc"))
        let shaped = LocalServer.ollamaShape(["choices": [["delta": ["content": "hi"]]]])
        XCTAssertEqual((shaped?["message"] as? [String: Any])?["content"] as? String, "hi")
    }

    func testStreamedReplies() throws {
        func delta(_ d: [String: Any]) -> [String: Any] { ["choices": [["delta": d]]] }
        var broken = LocalServer.Reply()
        XCTAssertThrowsError(try broken.take(["error": ["message": "out of memory for sk-abc"]], key: "sk-abc")) {
            XCTAssertTrue($0.localizedDescription.contains("out of memory")); XCTAssertFalse($0.localizedDescription.contains("sk-abc"))
        }
        XCTAssertNotNil(try broken.take(["error": NSNull(), "choices": [["delta": ["content": "hi"]]]], key: ""))
        var thinking = LocalServer.Reply()
        _ = try thinking.take(delta(["reasoning_content": "hmm"]), key: "")
        XCTAssertThrowsError(try thinking.finish())
        _ = try thinking.take(delta(["content": "Paris"]), key: "")
        XCTAssertTrue(try thinking.finish().isEmpty)
        // A tool call arrives in pieces, its arguments as text.
        var calling = LocalServer.Reply()
        _ = try calling.take(delta(["tool_calls": [["index": 0, "function": ["name": "open_app", "arguments": "{\"app\":"]]]]), key: "")
        XCTAssertThrowsError(try calling.finish()) // cut off: never run half a command
        _ = try calling.take(delta(["tool_calls": [["index": 0, "function": ["arguments": "\"Notes\"}"]]]]), key: "")
        let function = try XCTUnwrap(calling.finish().first?["function"] as? [String: Any])
        XCTAssertEqual(function["name"] as? String, "open_app"); XCTAssertEqual((function["arguments"] as? [String: Any])?["app"] as? String, "Notes")
    }

    func testOnlyOneListedModelIsPickedByItself() {
        XCTAssertEqual(try? LocalServer.only(["Nomic-Embed-text", "qwen3-8b", "whisper-1"]), "qwen3-8b")
        XCTAssertThrowsError(try LocalServer.only(["a", "b"])); XCTAssertThrowsError(try LocalServer.only([]))
    }

    func testHiddenScreenAnswersLeaveWithTheirQuestions() {
        var page = ChatMessage(role: .assistant, text: "Your balance is $5"); page.fromPage = true
        let history = [ChatMessage(role: .user, text: "open Spotify"), ChatMessage(role: .action, text: "Opened Spotify"),
                       ChatMessage(role: .user, text: "what's on my screen"), page, ChatMessage(role: .user, text: "capital of France?")]
        XCTAssertEqual(ConversationEngine.talk(history, hidesPages: true).map(\.text), ["capital of France?"])
        XCTAssertEqual(ConversationEngine.talk(history).count, 3)
    }

    func testOldModelChoicesStayOnSpeed() {
        for old in [nil, "skills", "max", "standard", "speed"] { XCTAssertEqual(ModelTier.stored(old), .speed) }
        XCTAssertEqual(ModelTier.stored("performance"), .performance)
        let d = UserDefaults.standard; defer { d.removeObject(forKey: "modelTier") }
        func model(_ name: String) -> OllamaModel { OllamaModel(name: name, size: 0, capabilities: []) }
        XCTAssertFalse(ActionEngine.usesTools(model("qwen3.5:4b-q4_K_M"))) // picked by hand under Speed: as before
        d.set("performance", forKey: "modelTier")
        XCTAssertTrue(ActionEngine.usesTools(model("qwen3.5:4b-q4_K_M")))
        XCTAssertFalse(ActionEngine.usesTools(model("server:qwen3.5:4b"))); XCTAssertFalse(ActionEngine.usesTools(model("qwen3-vl:4b-instruct")))
    }

    /// "The page doesn't say": never for a click job, only once a page, not mid-page before 5 empty screens.
    func testWordsAlreadyThereAreNoFailure() {
        XCTAssertTrue(TaskAgent.alreadyThere(MacAction.Failure.invalid("Those words are already written there, so nothing was typed. Do the next step, or reply done").localizedDescription))
        XCTAssertFalse(TaskAgent.alreadyThere("Another window is covering that."))
    }

    func testWordsInTheAddressBarSearchTheSite() {
        let goal = "go to YouTube and search for card tricks"
        XCTAssertTrue(TaskAgent.meansSiteSearch("card tricks", goal: goal, page: "https://www.youtube.com/"))
        XCTAssertTrue(TaskAgent.meansSiteSearch("lentil soup", goal: "search Allrecipes for lentil soup", page: "https://www.allrecipes.com/"))
        for (text, page) in [("card tricks", "https://www.google.com/"), ("www.bbc.com", "https://www.youtube.com/"), ("https://x.org", "https://www.youtube.com/"), ("card tricks", "https://notyoutube.com/")] {
            XCTAssertFalse(TaskAgent.meansSiteSearch(text, goal: goal, page: page), text + page)
        }
        XCTAssertFalse(TaskAgent.meansSiteSearch("card tricks", goal: "find out how card tricks work", page: "https://www.youtube.com/"))
    }

    func testNoLikesOrFollowsNobodyAskedFor() {
        func verdict(_ label: String, _ goal: String) -> ActionPolicy.Verdict { ActionPolicy.verdict(.click(label), ActionContext(bundleID: "com.operasoftware.OperaGX", appName: "Opera GX", isBrowser: true, taskGoal: goal)) }
        let goal = "go to YouTube, search for card tricks and tell me how long the first video is"
        for label in ["like this video along with 1,234 other people", "Dislike this video", "Subscribe", "Subscribe to Some Channel.", "Follow", "Follow @someone", "Like", "upvote", "12 Likes. Like", "Save to playlist", "Unsubscribe from Some Channel"] {
            XCTAssertEqual(verdict(label, goal), .refuse(ActionPolicy.reactRefusal), label)
        }
        for label in ["Like a Rolling Stone", "How to follow a recipe", "Follow the Money: a documentary", "What I like about maps", "Likely outcomes", "Next", "Search", "People like this"] { XCTAssertEqual(verdict(label, goal), .run, label) }
        for asked in ["open that video and like it", "subscribe to this channel", "go to her page then follow her", "please upvote this post"] { XCTAssertTrue(ActionPolicy.asksToReact(asked), asked) }
        for other in ["find a video like this one", "what does this look like", goal] { XCTAssertFalse(ActionPolicy.asksToReact(other), other) }
    }

    func testViewedThePageIsNoAnswer() {
        let harp = "on Wikipedia, how many pedals does a harp have"
        for empty in ["The page for 'Harp' has been read, covering its history, tuning and technique.", "The article on 'harp pedals' is now visible."] { XCTAssertTrue(PageSearch.addsNothing(empty, asked: harp), empty) }
        for real in ["A harp has 7 pedals.", "Most have seven.", "It doesn't have any pedals.", "There are none."] { XCTAssertFalse(PageSearch.addsNothing(real, asked: harp), real) }
        let video = "go to YouTube, search for card tricks and tell me how long the first video is", name = "Easy Card Tricks 4 minutes, 9 seconds"
        XCTAssertFalse(PageSearch.names("It is 4 minutes and 9 seconds long.", asked: video, clicked: name), "the name of what was clicked")
        XCTAssertTrue(PageSearch.names("It is 14 minutes and 9 seconds long.", asked: video, clicked: name))
        XCTAssertTrue(PageSearch.names("It is 4 minutes and 9 seconds long.", asked: video))
        XCTAssertTrue(PageSearch.addsNothing("Viewed the Wikipedia page for 'Harp' after searching for 'harp pedals'.", asked: "on Wikipedia, how many pedals does a harp have"))
        XCTAssertFalse(PageSearch.addsNothing("A harp has seven pedals.", asked: "on Wikipedia, how many pedals does a harp have"))
    }

    func testSeveralLinesInAOneLineBoxAreAskedAbout() {
        func asks(_ role: String, _ text: String) -> Bool {
            if case .confirm = ActionPolicy.verdict(.type(text), ActionContext(bundleID: "com.apple.TextEdit", appName: "TextEdit", focusedRole: role)) { return true } else { return false }
        }
        for role in ["AXTextField", "AXSearchField"] { XCTAssertTrue(asks(role, "milk\neggs"), role); XCTAssertFalse(asks(role, "milk"), role) }
        XCTAssertFalse(asks("AXTextArea", "milk\neggs"), "a document")
    }

    func testClickingWhenNothingIsOnScreenIsNoCrash() {
        for id in [nil, -1, 0, 1, 7] { XCTAssertNil(TaskAgent.numbered(id, in: [])) }
        func node(_ role: String, _ label: String) -> AXScanner.Node { .init(element: AXUIElementCreateSystemWide(), role: role, labels: [label], box: .zero, url: nil, inWeb: false, inHeading: false, order: 0) }
        let picker = [node("AXSearchField", "Search"), node("AXButton", "Cancel"), node("AXButton", "New Document")]
        XCTAssertEqual(TaskAgent.numbered(3, in: picker)?.labels, ["New Document"])
        XCTAssertNil(TaskAgent.numbered(4, in: picker))
        XCTAssertEqual(TaskAgent.newButton(for: "milk\neggs", aimedAt: picker[0], in: picker), 2)
        XCTAssertNil(TaskAgent.newButton(for: "milk\n", aimedAt: picker[0], in: picker), "one line is a search")
        XCTAssertNil(TaskAgent.newButton(for: "milk\neggs", aimedAt: node("AXTextArea", "text"), in: picker), "a document")
    }

    func testOvernightMisses() {
        // Three steps in one reply: the first is done.
        XCTAssertEqual(TaskAgent.parse("{\"do\":\"type\",\"id\":4,\"text\":\"a } b\"}\n{\"do\":\"click\",\"id\":5}")?["text"] as? String, "a } b")
        XCTAssertNil(TaskAgent.parse("{\"do\":\"type\",\"id\":4"))
        for (said, question) in [("hey whos the mayor of Chicago, look it up", "whos the mayor of Chicago"), ("so what\u{2019}s the deepest lake on earth, google it", "what\u{2019}s the deepest lake on earth"), ("how tall is a giraffe? look it up", "how tall is a giraffe")] { XCTAssertEqual(TaskAgent.askedOnline(said), question, said) }
        XCTAssertEqual(TaskAgent.askedOnline("convert 3 cups to ounces, look it up"), "convert 3 cups to ounces")
        XCTAssertNil(TaskAgent.askedOnline("open my notes, look it up"))
        for goal in ["find an antonym for loud in Dictionary", "go to the zoo's website and check the opening hours", "get me the forecast for Denver"] { XCTAssertTrue(TaskAgent.wantsAnswer(goal), goal) }
        for goal in ["on Wikipedia, how many pedals does a harp have", "in Dictionary, what does brisk mean", "on YouTube, which video about kites is first"] { XCTAssertTrue(TaskAgent.wantsAnswer(goal), goal) }
        for goal in ["on Spotify, play some jazz", "open TextEdit and type hello, how are you", "in Notes, write what I need to buy"] { XCTAssertFalse(TaskAgent.wantsAnswer(goal), goal) }
        for goal in ["open Maps and find Yosemite", "find a video about knots", "open TextEdit and type hello"] { XCTAssertFalse(TaskAgent.wantsAnswer(goal), goal) }
        XCTAssertNil(TaskAgent.unseenNumber(in: "A mile is 5,280 feet, so 3 \u{00D7} 5,280 = 15,840 feet.", seen: "1 mile = 5280 feet, 3 miles"), "a sum it shows, done right")
        XCTAssertNotNil(TaskAgent.unseenNumber(in: "3 \u{00D7} 5,280 = 16,840 feet.", seen: "1 mile = 5280 feet, 3 miles"), "and wrong")
        XCTAssertEqual(TaskAgent.compared("on Wikipedia, which is deeper, Lake Baikal or Lake Tahoe?"), ["Lake Baikal", "Lake Tahoe"])
        XCTAssertEqual(TaskAgent.compared("who was born first, Mozart or the Beethoven"), ["Mozart", "Beethoven"])
        for goal in ["find a red or blue jacket", "which is the best one", "open Maps or Safari"] { XCTAssertNil(TaskAgent.compared(goal), goal) }
        XCTAssertEqual(TaskAgent.askedOf("the Po", in: "which is longer, the Po or the Tiber"), "find out the length of the Po")
        XCTAssertEqual(TaskAgent.askedOf("Chile", in: "which has more people, Chile or Peru"), "find out the population of Chile")
        XCTAssertNil(TaskAgent.unseenNumber(in: "They live 8 to 12 years.", seen: "usually eight to twelve years"))
        XCTAssertNotNil(TaskAgent.unseenNumber(in: "They live 8 to 13 years.", seen: "usually eight to twelve years"))
        XCTAssertEqual(TaskAgent.ended("No, cats can't eat onions.", stuck: false, model: ModelTier.speed.model), "No, cats can't eat onions.")
        XCTAssertNotEqual(TaskAgent.ended("I couldn't find that.", stuck: false, model: ModelTier.speed.model), "I couldn't find that.")
        let films = "on Wikipedia, which came out first, Alien or Grease"
        XCTAssertNotNil(TaskAgent.yearsDisagree("Alien came out first, in 1979, while Grease came out in 1978.", goal: films))
        XCTAssertNil(TaskAgent.yearsDisagree("Grease came out first in 1978, while Alien came out later in 1979.", goal: films))
        XCTAssertNil(TaskAgent.yearsDisagree("Grease came out first.", goal: films))
        XCTAssertNil(TaskAgent.yearsDisagree("Oxford is older than Cambridge. Oxford was founded in 1096, while Cambridge was founded in 1209.", goal: "which is older, Oxford or Cambridge"))
        for goal in ["check Wikipedia for how tall a llama is", "does this article say what a llama eats", "find out on the zoo's website what a llama eats"] { XCTAssertTrue(TaskAgent.namesAPlace(goal), goal) }
        for goal in ["find out how much a llama weighs", "what do llamas eat, look it up"] { XCTAssertFalse(TaskAgent.namesAPlace(goal), goal) }
        let wiki = "https://www.wikipedia.org/"
        for (typed, page) in [("gray wolves live", "gray wolves"), ("who is on the 20 dollar bill", "20 dollar bill"), ("how long do parrots live", "parrots"), ("Norway population", "Norway population"), ("The Who", "The Who"), ("What Is Love", "What Is Love"), ("Golden Retriever", "Golden Retriever"), ("What a Wonderful World", "What a Wonderful World")] { XCTAssertEqual(TaskAgent.subject(typed, on: wiki), page, typed) }
        XCTAssertEqual(TaskAgent.subject("how to knit", on: "https://www.youtube.com/"), "how to knit")
        XCTAssertEqual(TaskAgent.askedOnline("is a pumpkin a fruit, google it"), "is a pumpkin a fruit")
        XCTAssertTrue(TaskAgent.surelyOnSite("on YouTube, which video about kites is the longest"))
        XCTAssertTrue(TaskAgent.soundsUnfinished("The Nile is 6,650 km long; now need to find the Amazon's length."))
        XCTAssertFalse(TaskAgent.soundsUnfinished("The Nile is longer, at 6,650 km."))
        XCTAssertTrue(PageSearch.addsNothing("The bus times for Oslo are displayed on the screen.", asked: "find the bus times for Oslo"))
        XCTAssertFalse(PageSearch.addsNothing("The first bus is at six, as shown on the screen.", asked: "find the bus times for Oslo"))
        XCTAssertTrue(TaskAgent.surelyOnSite("on Reddit, which post has the most votes today"))
        XCTAssertFalse(TaskAgent.surelyOnSite("on Monday, what should I wear"))
        XCTAssertNotNil(TaskAgent.unseenNumber(in: "It costs 412 dollars.", seen: "a page"))
    }

    func testPageDoesntSayOnlyWhenItShould() {
        func tells(_ kind: String = "scroll", up: Bool = false, moreBelow: Bool = false, empty: Int = 0, read: Bool = true, found: Bool = false, told: Bool = false, fact: Bool = true) -> Bool {
            TaskAgent.tellsNothingFound(kind: kind, up: up, moreBelow: moreBelow, emptyScrolls: empty, pageRead: read, found: found, told: told, fact: fact)
        }
        XCTAssertTrue(tells())
        XCTAssertTrue(tells(moreBelow: true, empty: 5))
        XCTAssertFalse(tells(moreBelow: true, empty: 4))
        XCTAssertFalse(tells(told: true), "only once a page")
        XCTAssertFalse(tells(fact: false), "never for a click job")
        XCTAssertFalse(tells("click"), "a click isn't scrolling past the end")
        let asked = "open the article on lighthouses and find out what a ticket costs"
        for say in ["The Wikipedia article on lighthouses is now open.", "Searched for lighthouses and found the article page.", "The page for lighthouses is open, showing its history and links to sections."] { XCTAssertTrue(PageSearch.addsNothing(say, asked: asked), say) }
        for say in ["A ticket costs $12.", "Entry is free.", "The page doesn't say.", "The article is open but prices are not mentioned.", "Brick and stone.", "Yes."] { XCTAssertFalse(PageSearch.addsNothing(say, asked: asked), say) }
        // It says it found the answer, and keeps it to itself.
        for (ask, say) in [("open Dictionary and find a word that means happy", "Found words that mean happy in the Thesaurus."), ("look up an antonym for loud", "Several antonyms for loud are listed."), ("find the opening hours of the library", "Found the library's opening hours on the website.")] { XCTAssertTrue(PageSearch.addsNothing(say, asked: ask), say) }
        for (ask, say) in [("look up an antonym for loud", "Antonyms for loud: quiet, soft."), ("find the opening hours of the library", "The library is open 9 to 5."), ("is the library open today", "Yes, it is open.")] { XCTAssertFalse(PageSearch.addsNothing(say, asked: ask), say) }
        XCTAssertTrue(tells("click", moreBelow: true, empty: 5), "clicking around the same page")
        XCTAssertFalse(tells("done", empty: 9))
        XCTAssertEqual(TaskAgent.bare("https://a.example/wiki/Cake#Recipe"), "https://a.example/wiki/Cake")
        XCTAssertTrue(TaskAgent.saysNo("The page doesn't say.") && TaskAgent.saysNo("It does not mention a price.") && !TaskAgent.saysNo("The article is open."))
        XCTAssertFalse(tells(up: true))
        XCTAssertFalse(tells(read: false))
        XCTAssertFalse(tells(found: true))
    }

    func testMadeUpDetailsAreNotTyped() {
        func invented(_ text: String, _ seen: String) -> String? { TaskAgent.inventedDetail(in: ["do": "batch", "steps": [["do": "type", "id": 1, "text": text]]], seen: seen) }
        XCTAssertEqual(invented("a@b.com", "Sign me up with alex@kim.com"), "a@b.com")
        XCTAssertNil(invented("Alex@Kim.com", "Sign me up with alex@kim.com"))
        XCTAssertEqual(invented("10:00 AM", "Dentist Thursday at 3:30 PM"), "10:00")
        XCTAssertNil(invented("15:30", "Dentist Thursday at 3:30 PM"))
        XCTAssertNil(invented("7:00 PM", "dinner on Friday at 7"))
        XCTAssertEqual(invented("555-0199", "phone 555-0100"), "5550199")
        XCTAssertNil(invented("(555) 0100", "phone 555-0100"))
        XCTAssertEqual(invented("<from the goal>", "text Mom"), "<from the goal>")
        XCTAssertNil(invented("See you Friday!", "text Mom"))
        for made in ["PASSPORT_NUMBER_HERE", "YOUR_EMAIL", "Your phone number", "insert your card number here", "[name here]", "enter address"] { XCTAssertEqual(invented(made, "fill in this form"), made) }
        for real in ["Meet me here", "Your Song", "my address is 12 Oak Lane", "Name That Tune", "MAX_SPEED", "phone charger", "Call Dad about the card", "I left your number here, call me back"] { XCTAssertNil(invented(real, "write a note, 12 Oak Lane")) }
        XCTAssertNil(invented("Your Name", "search YouTube for your name trailer"))
    }

    func testPerformanceToolsBecomeCapsaysActions() throws {
        func parsed(_ name: String, _ fields: [String: Any]) throws -> [MacAction] {
            try MacAction.parse(String(decoding: JSONSerialization.data(withJSONObject: ActionTools.step(name, fields)), as: UTF8.self))
        }
        XCTAssertEqual(try parsed("set_volume", ["level": 30]), [.system(.volume(30))])
        XCTAssertEqual(try parsed("set_volume", ["change": "down"]), [.system(.volumeStep(-12))])
        XCTAssertEqual(try parsed("music", ["command": "skip to next"]), [.system(.next)])
        XCTAssertEqual(try parsed("music", ["command": "back to previous"]), [.system(.previous)])
        XCTAssertEqual(try parsed("appearance", ["to": "light"]), [.system(.darkMode(false))])
        XCTAssertEqual(try parsed("appearance", ["to": "dark"]), [.system(.darkMode(true))])
        for shortcut in ActionTools.shortcuts { XCTAssertEqual(try parsed("shortcut", ["name": shortcut.name]), [.shortcut(Shortcut(shortcut.keys)!)]) }
        XCTAssertThrowsError(try parsed("shortcut", ["name": "made up"]))
        XCTAssertEqual(try parsed("tile_window", ["side": "whole screen"]), [.shortcut(Shortcut(["ctrl", "cmd", "f"])!)])
        XCTAssertEqual(try parsed("add_note", ["text": "buy milk"]), [.system(.note("buy milk"))])
        XCTAssertEqual(try parsed("type_text", ["text": "hi"]), [.type("hi")])
        XCTAssertEqual(try parsed("press_keys", ["keys": ["cmd", "t"]]), [.shortcut(Shortcut(["cmd", "t"])!)])
        XCTAssertThrowsError(try parsed("set_volume", [:]))
    }

    func testCountsJobsAndFindsTheAppToOpen() {
        for (text, n) in [("open Photos and search for beach, then open Calculator and press 5", 4), ("add eggs and bread to my list", 1), ("open Notes and type buy milk", 2),
                          ("go to Wikipedia and search for black holes and open the first result", 3), ("text Mom I'm on my way", 1), ("open Spotify and then turn the volume down", 2)] {
            XCTAssertEqual(ActionEngine.jobs(in: text), n, text)
        }
        let open = ["action": "open_app", "app": "Music"], safari = ["action": "open_app", "app": "Safari"]
        XCTAssertTrue(ActionEngine.searchesApp([open, ["action": "browser_action", "query": "jazz"]], "open Music and search for jazz"))
        XCTAssertFalse(ActionEngine.searchesApp([safari, ["action": "browser_action", "query": "jazz"]], "open Safari and search for jazz"))
        XCTAssertTrue(ActionEngine.searchesApp([open, ["text": "80 x 0.15"]], "open Calculator and figure out 15 percent of 80"))
        XCTAssertFalse(ActionEngine.searchesApp([open, ["text": "buy 2 eggs"]], "open Notes and type buy 2 eggs"))
        for (text, app) in [("open Notes and make the window full screen", "Notes"), ("Open System Settings and show me the battery page", "System Settings"),
                            ("open the Calculator app, then work out 48 times 12", "Calculator"), ("open Photos", "Photos")] { XCTAssertEqual(TaskAgent.firstApp(text), app, text) }
        XCTAssertEqual(TaskAgent.unseenNumber(in: "48 times 12 equals 576", seen: "work out 48 times 12\n\u{200E}4"), "576")
        XCTAssertNil(TaskAgent.unseenNumber(in: "It's 1,576.33", seen: "\u{200E}1576.3333"))
        XCTAssertNil(TaskAgent.unseenNumber(in: "Pressed 5", seen: ""))
        XCTAssertTrue(TaskAgent.staysInOneApp(["Open Calculator app", "Type 19.99 into the calculator", "Press ="], goal: "open Calculator and add 19.99 and 24.50"))
        XCTAssertFalse(TaskAgent.staysInOneApp(["Open Photos and search for beach", "Open Calculator and press 5"], goal: "open Photos and search for beach, then open Calculator and press 5"))
        for text in ["save this as a PDF", "find Notes and open it"] { XCTAssertNil(TaskAgent.firstApp(text), text) }
    }

    func testFindsFilesByNameKindFolderAndDay() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSinceNow: 86_400 * 40) // everything was added "40 days ago", so only edits count
        for (path, days) in [("Documents/History essay.docx", 1.0), ("Documents/Old essay.docx", 20), ("Documents/School/lab.pdf", 1), ("Downloads/setup.dmg", 2),
                             ("Downloads/still.crdownload", 0), ("Desktop/Screenshot 1.png", 3), ("Desktop/cat.png", 1), ("Library/essay.docx", 1)] {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Calendar.current.startOfDay(for: now).addingTimeInterval(43_200 - days * 86_400)], ofItemAtPath: url.path)
        }
        func found(_ fields: [String: Any]) -> ([String], Bool) {
            let r = FileFinder(fields).search(home: home, now: now)
            return (r.files.map(\.lastPathComponent), r.missed == nil)
        }
        XCTAssertTrue(found(["name": "essay", "when": "yesterday"]) == (["History essay.docx"], true))
        XCTAssertTrue(found(["name": "my essay"]) == (["History essay.docx", "Old essay.docx"], true))
        XCTAssertTrue(found(["name": "essay", "when": "today"]) == (["History essay.docx", "Old essay.docx"], false))
        XCTAssertTrue(found(["name": "poem", "kind": "pdf", "when": "yesterday"]) == (["lab.pdf"], false))
        XCTAssertTrue(found(["name": "history paper"]) == (["History essay.docx"], false))
        XCTAssertTrue(found(["name": "", "folder": "Downloads", "when": "most recent"]) == (["setup.dmg"], true))
        XCTAssertTrue(found(["name": "poem"]) == ([], true))
        XCTAssertTrue(found(["folder": "Downloads"]) == (["setup.dmg"], true))
        XCTAssertTrue(found(["name": "essay", "folder": "Movies", "when": "yesterday"]) == (["History essay.docx"], false))
        XCTAssertTrue(found(["kind": "screenshot", "when": "today"]) == (["Screenshot 1.png"], false))
        XCTAssertTrue(found(["kind": "screenshot"]) == (["Screenshot 1.png"], true))
        XCTAssertTrue(found(["name": "school", "kind": "folder"]) == (["School"], true))
        XCTAssertTrue(found(["kind": "folder", "folder": "Downloads"]) == (["Downloads"], true))
        XCTAssertTrue(found(["name": "", "folder": "Downloads", "then": "open the newest"]) == (["Downloads"], true))
        XCTAssertNil(FileFinder(reply: #"{"action":"do_task","goal":"find_file"}"#))
        XCTAssertEqual(FileFinder(reply: #"{"action":"find_file","folder":"Downloads","then":"open the newest"}"#)?.opens, true)
    }

    func testPerformanceNeverDeletesFiles() {
        for ask in ["delete everything in my downloads", "empty the trash", "get rid of the old screenshots", "Remove that file", "erase my hard drive",
                    "open Finder and delete the folder called Taxes", "clear out my desktop"] { XCTAssertTrue(ActionPolicy.asksToDeleteFiles(ask), ask) }
        for ask in ["how do I delete a file", "delete that last word", "remove milk from my list", "open my downloads", "close the downloads tab",
                    "delete this email", "empty my cart", "remove the downloads tab"] { XCTAssertFalse(ActionPolicy.asksToDeleteFiles(ask), ask) }
        let finder = ActionContext(bundleID: "com.apple.finder", appName: "Finder", taskGoal: "tidy up", keepsFiles: true)
        let terminal = ActionContext(bundleID: "com.apple.Terminal", appName: "Terminal", keepsFiles: true)
        let refused = ActionPolicy.Verdict.refuse(ActionPolicy.keepsFiles)
        for keys in [["cmd", "delete"], ["option", "cmd", "delete"], ["cmd", "shift", "delete"], ["cmd", "backspace"]] {
            XCTAssertEqual(ActionPolicy.verdict(.shortcut(Shortcut(keys)!), finder), refused)
        }
        for label in ["Move to Trash", "Delete Immediately…", "Empty Bin", "Erase"] { XCTAssertEqual(ActionPolicy.verdict(.click(label), finder), refused, label) }
        for text in ["rm -rf ~/Downloads", "cd x && rm a.txt", "find . -name x -delete"] { XCTAssertEqual(ActionPolicy.verdict(.type(text), terminal), refused, text) }
        // Renaming a file, and Speed, are as before.
        var renaming = finder; renaming.focusedRole = "AXTextField"
        XCTAssertNotEqual(ActionPolicy.verdict(.shortcut(Shortcut(["delete"])!), renaming), refused)
        var speed = finder; speed.keepsFiles = false
        XCTAssertNotEqual(ActionPolicy.verdict(.click("Move to Trash"), speed), refused)
    }

    func testStepsWrittenInARowRunAsABatch() {
        let row = TaskAgent.several("{\"do\":\"type\",\"id\":1,\"text\":\"a } b\"}\n{\"do\":\"click\",\"id\":3}")
        XCTAssertEqual(row?["do"] as? String, "batch"); XCTAssertEqual((row?["steps"] as? [[String: Any]])?.count, 2)
        // Done waits until the screen has been seen again.
        XCTAssertEqual(TaskAgent.several("{\"do\":\"click\",\"id\":3} {\"do\":\"done\",\"say\":\"Sent\"}")?["do"] as? String, "click")
        XCTAssertNil(TaskAgent.several("{\"do\":\"click\",\"id\":3}")); XCTAssertNil(TaskAgent.several("no steps")); XCTAssertNil(TaskAgent.several("{\"do\":\"click\""))
    }

    func testNeverMindDoesNothing() {
        for text in ["never mind", "Nevermind.", "oh, forget it", "cancel that", "actually never mind, thanks"] { XCTAssertTrue(ActionEngine.callsOff(text), text) }
        for text in ["cancel my meeting", "never mind the music, open Notes", "forget the last one", "stop"] { XCTAssertFalse(ActionEngine.callsOff(text), text) }
    }

    func testBrightnessWithoutSiri() {
        func level(_ text: String) -> [Int?]? { if case .brightness(let to, let step)? = DirectRequest.parse(text, shortcuts: []) { return [to, step] } else { return nil } }
        XCTAssertEqual(level("make the screen brighter"), [nil, 20])
        XCTAssertEqual(level("make my screen a bit dimmer"), [nil, -20])
        XCTAssertEqual(level("turn down the brightness"), [nil, -20])
        XCTAssertEqual(level("set the screen brightness to 60%"), [60, 0])
        XCTAssertNil(level("what is brightness"))
        XCTAssertNil(level("make the photo brighter"))
    }

    func testAppsOwnSearch() {
        XCTAssertTrue(TaskAgent.searchesInside("Maps", goal: "open Maps and find coffee near me"))
        XCTAssertFalse(TaskAgent.searchesInside("Notes", goal: "search the web for pasta and put it in Notes"))
        XCTAssertFalse(TaskAgent.searchesInside("Notes", goal: "open Notes and write the capital of Peru"))
        XCTAssertFalse(TaskAgent.searchesInside("Finder", goal: "open Maps and find coffee near me"))
    }

    func testWordsDuringATask() {
        XCTAssertEqual(TaskWords.answer("after this"), .after)
        XCTAssertEqual(TaskWords.answer("now"), .change)
        XCTAssertNil(TaskWords.answer("what did you have for lunch"))
        XCTAssertEqual(TaskWords.job("and then text Sam"), "text Sam")
        XCTAssertEqual(TaskWords.job("When you're done, open Notes"), "open Notes")
        XCTAssertEqual(TaskWords.job("open Notes next"), "open Notes next")
    }

    func testGettingAnAppAsks() {
        for tier in [true, false] {
            func asks(_ label: String, _ goal: String?) -> Bool {
                if case .confirm = ActionPolicy.verdict(.click(label), ActionContext(bundleID: "com.apple.AppStore", appName: "App Store", taskGoal: goal, sturdy: tier)) { return true } else { return false }
            }
            for label in ["Get, In\u{2011}App Purchases", "Get", "$4.99", "Redownload", "Update All", "Install"] {
                XCTAssertTrue(asks(label, "search for Duolingo"), label); XCTAssertTrue(asks(label, nil), label)
            }
            for label in ["Search", "Updates", "Get Fit: Workouts, Health", "Duolingo, Learn languages"] { XCTAssertFalse(asks(label, "search for Duolingo"), label) }
        }
    }

    func testEqualsIsPressedOnce() {
        XCTAssertTrue(TaskAgent.workedOut("Typed \"48*12=\""))
        XCTAssertFalse(TaskAgent.workedOut("Typed \"48*12\""))
        XCTAssertFalse(TaskAgent.workedOut("Clicked \"Equals\""))
    }

    func testDroppedPartsBecomeOneJob() {
        func whole(_ json: String, _ asked: String) -> String? { (try? MacAction.objects(in: json)).map { ActionEngine.whole($0, asked) }?.first?["action"] as? String }
        XCTAssertEqual(whole(#"{"action":"open_app","app":"Photos"}"#, "open Photos and search for beach"), "do_task")
        XCTAssertEqual(whole(#"{"action":"open_app","app":"Photos"}"#, "open Photos"), "open_app")
        XCTAssertEqual(whole(#"[{"action":"open_app","app":"Notes"},{"action":"input_or_shortcut","text":"buy milk"}]"#, "open Notes and type buy milk"), "open_app")
        XCTAssertEqual(whole(#"{"action":"system_control","command":"mute"}"#, "mute and stay quiet"), "system_control")
    }
}
