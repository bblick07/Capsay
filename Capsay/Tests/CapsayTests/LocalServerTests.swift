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
    func testPageDoesntSayOnlyWhenItShould() {
        func tells(_ kind: String = "scroll", up: Bool = false, moreBelow: Bool = false, empty: Int = 0, read: Bool = true, found: Bool = false, told: Bool = false, fact: Bool = true) -> Bool {
            TaskAgent.tellsNothingFound(kind: kind, up: up, moreBelow: moreBelow, emptyScrolls: empty, pageRead: read, found: found, told: told, fact: fact)
        }
        XCTAssertTrue(tells())
        XCTAssertTrue(tells(moreBelow: true, empty: 5))
        XCTAssertFalse(tells(moreBelow: true, empty: 4))
        XCTAssertFalse(tells(told: true), "only once a page")
        XCTAssertFalse(tells(fact: false), "never for a click job")
        XCTAssertFalse(tells("click"))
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
