import EventKit
import AppKit

setlinebuf(stdout)
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--siri-report") { exit(SiriReport.run(arguments)) }
if arguments.contains("--ax-report") { exit(AXReport.run(arguments)) }
if arguments.first == "--strip-gguf", arguments.count == 3 {
    do { try ActionModelMaker.strip(URL(fileURLWithPath: arguments[1]), to: URL(fileURLWithPath: arguments[2])); exit(0) }
    catch { print(error.localizedDescription); exit(1) }
}
// Capsay --try-ai "question" ...: what Ask AI's model replies, with timings.
// Add -actionModel <name> for one model.
if arguments.first == "--try-ai" {
    Task.detached {
        do {
            let model = try await ActionEngine.resolve(UserDefaults.standard.string(forKey: "actionModel") ?? "", progress: { _ in })
            let clock = ContinuousClock(), began = clock.now
            await ActionEngine.warm(model)
            print("\(model.name): loaded in \(began.duration(to: clock.now))")
            let flags = Set(arguments.indices.filter { arguments[$0].hasPrefix("-") && !arguments[$0].hasPrefix("--") }.map { $0 + 1 })
            for (i, text) in arguments.enumerated().dropFirst() where !text.hasPrefix("-") && !flags.contains(i) {
                let start = clock.now
                var first: Duration?, reply = ""
                try await ActionEngine.reply(to: [ChatMessage(role: .user, text: text)], model: model) { piece in
                    if first == nil { first = start.duration(to: clock.now) }
                    reply += piece
                }
                print("\n> \(text)\n\(reply.trimmingCharacters(in: .whitespacesAndNewlines))\n  [first words \(first.map { "\($0)" } ?? "-"), done \(start.duration(to: clock.now))]")
            }
            exit(0)
        } catch { print(error.localizedDescription); exit(1) }
    }
    dispatchMain()
}
// Capsay --list-calendars <out file>: every event calendar EventKit shows Capsay, and the next 3 days of events.
if arguments.first == "--list-calendars", arguments.count >= 2 {
    let store = EKEventStore()
    Task.detached {
        let ok = (try? await store.requestFullAccessToEvents()) ?? false
        var out = "access: \(ok) status: \(EKEventStore.authorizationStatus(for: .event).rawValue)\n"
        for c in store.calendars(for: .event) { out += "calendar: \(c.title) type \(c.type.rawValue) source \(c.source.title) (\(c.source.sourceType.rawValue))\n" }
        let start = Calendar.current.startOfDay(for: Date())
        for e in store.events(matching: store.predicateForEvents(withStart: start, end: start.addingTimeInterval(4 * 86400), calendars: nil)) {
            out += "event: \(e.startDate!) \(e.title ?? "-") [\(e.calendar?.title ?? "-")]\n"
        }
        try? out.write(toFile: arguments[1], atomically: true, encoding: .utf8)
        exit(0)
    }
    dispatchMain()
}
// Capsay --try-route "text" ...: which built-in rule takes each sentence, if any.
if arguments.first == "--try-route" {
    for text in arguments.dropFirst() {
        let quick = QuickCommand.parse(text, appExists: { AppFinder.installed($0) != nil }).map { "\($0)" } ?? "model"
        print("\(text) -> quick: \(quick), kind: \(QuestionKind.of(text)), task: \(TaskHint.isTask(text))")
    }
    exit(0)
}
// Capsay --plan <model> <requests.json>: what each request would be taken as, in the same order as ConversationModel.respond. Does nothing.
if arguments.first == "--plan", arguments.count >= 3 {
    Task { @MainActor in
        guard let model = try? await OllamaClient.localModels().first(where: { $0.name == arguments[1] }),
              let cases = try? JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[2]))) else { print("no model or cases"); exit(1) }
        await ActionEngine.warm(model)
        for heard in cases {
            let text = Correction.misheard(heard), said = Correction.strip(text) ?? text
            var out = "", kind = QuestionKind.of(said)
            if case .clock(let answer) = kind { kind = .ordinary; out = "clock: \(answer)" }
            if let f = SpokenMath.request(said, onDesmos: false, last: nil) { out = "graph: \(f)" }
            else if TaskExtras.isJob(said) { out = "JOB (extras)" }
            else if PhraseBook.isEdit(said) { out = "edit selection" }
            else if let step = PhraseBook.match(said) { out = "phrase: \(step)" }
            else if let steps = QuickCommand.searchThenClick(said) ?? QuickCommand.playVideo(said) ?? QuickCommand.watchOnYouTube(said) ?? QuickCommand.sideBySide(said, appExists: { AppFinder.installed($0) != nil }) { out = "steps: \(steps)" }
            else if let a = AssistantRequest.parse(said, routines: []), !a.isSiri { out = "assistant: \(a)" }
            else if let d = DirectRequest.parse(said, shortcuts: []) { out = "direct: \(d)" }
            else if FileFinder.mayAsk(said), !ActionEngine.performing, QuickCommand.parse(said, appExists: { AppFinder.installed($0) != nil }) == nil, let f = try? await FileFinder.ask(said, model: model) { out = "file: \(f)" }
            else if let a = AssistantRequest.parse(said, routines: []) { out = "siri: \(a)" }
            else if out.isEmpty {
                if CommandRouter.sendsFile(said) { out = "sends file" }
                else if TabSwitcher.wanted(said) != nil || TabSwitcher.closing(said) != nil { out = "tab: \(TabSwitcher.wanted(said) ?? TabSwitcher.closing(said) ?? "")" }
                else if TaskHint.isTask(said) { out = "JOB" }
                else if let step = QuickCommand.parse(said, appExists: { AppFinder.installed($0) != nil }) { out = "quick: \(step)" }
                else if kind == .page { out = "read page" }
                else if kind == .live, !CommandRouter.isCommand(said) || said.range(of: #"(?i)\b(?:check|look up|find out|see)\b"#, options: .regularExpression) != nil { out = "look up" }
                else {
                    var reply = ""
                    let ask = !CommandRouter.isCommand(said) && ConversationModel.isQuestion(said) && !ActionEngine.performing
                    do {
                        let turn = [ChatMessage(role: .user, text: said)]
                        if ask { try await ConversationEngine.reply(to: turn, model: model) { reply += $0 } } else { try await ActionEngine.reply(to: turn, model: model) { reply += $0 } }
                    } catch { reply = "ERROR \(error.localizedDescription)" }
                    out = (ask ? "answer: " : "model: ") + reply.replacingOccurrences(of: "\n", with: " ").prefix(260)
                }
            }
            print("\(heard)\n    \(out)"); fflush(stdout)
        }
        exit(0)
    }
    dispatchMain()
}
// Capsay --try-task <model> "goal" <controls file: role|label|x,y,w,h per line> [picture.jpg] [steps file]:
// the next step the task loop would take on that screen.
if arguments.first == "--try-task", arguments.count >= 4 {
    Task { @MainActor in
        do {
            let models = try await OllamaClient.localModels()
            guard let model = models.first(where: { $0.name == arguments[1] }) else { print("no model \(arguments[1])"); exit(1) }
            var screen = TaskAgent.Screen()
            screen.app = NSRunningApplication.current
            screen.window = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let dummy = AXUIElementCreateApplication(1)
            for line in try String(contentsOfFile: arguments[3], encoding: .utf8).split(separator: "\n") {
                let parts = line.split(separator: "|").map(String.init)
                guard parts.count == 3 else { continue }
                let n = parts[2].split(separator: ",").compactMap { Double($0) }
                screen.controls.append(AXScanner.Node(element: dummy, role: parts[0], labels: [parts[1]], box: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), url: nil, inWeb: true, inHeading: false, order: screen.controls.count))
            }
            if arguments.count > 4, arguments[4] != "-", let data = FileManager.default.contents(atPath: arguments[4]) { screen.picture = data.base64EncodedString() }
            if let text = ProcessInfo.processInfo.environment["CAPSAY_SCREEN_TEXT"] { screen.text = String(text.prefix(900)) }
            let agent = TaskAgent(executor: ActionExecutor(), model: model,
                                  sees: screen.picture != nil || ProcessInfo.processInfo.environment["CAPSAY_SEES"] != nil, contextTokens: 8192)
            if arguments.count > 5 { agent.pretend(steps: try String(contentsOfFile: arguments[5], encoding: .utf8).split(separator: "\n").map(String.init)) }
            let start = Date()
            let reply = try await agent.ask(goal: arguments[2], screen: screen)
            print(reply.trimmingCharacters(in: .whitespacesAndNewlines), String(format: "  [%.1f s]", Date().timeIntervalSince(start)),
                  agent.lastStats.map { "\($0.key)=\(Int($0.value))" }.sorted().joined(separator: " "))
            if arguments.count > 6, let text = try? String(contentsOfFile: arguments[6], encoding: .utf8) { _ = text }
            exit(0)
        } catch { print(error.localizedDescription); exit(1) }
    }
    dispatchMain()
}
// Capsay --try-follow <model> [[last request, what was done, words], ...] as JSON: how each is taken.
if arguments.first == "--try-follow", arguments.count >= 3 {
    Task { @MainActor in
        guard let model = try? await OllamaClient.localModels().first(where: { $0.name == arguments[1] }), let cases = try? JSONDecoder().decode([[String]].self, from: Data(arguments[2].utf8)) else { print("no model or cases"); exit(1) }
        for c in cases {
            guard !ConversationModel.isComplete(FollowUp.bare(Correction.strip(c[2]) ?? c[2]), shortcuts: []), FollowUp.mayBe(c[2]) else { print("new\tnot asked"); continue }
            let r = try? await FollowUp.read(c[2], after: .init(request: c[0], done: c[1]), model: model)
            print("\(r?.kind.rawValue ?? "failed")\t\(r?.request ?? "")"); fflush(stdout)
        }
        exit(0)
    }
    dispatchMain()
}
// Capsay --graph-line <pid>: the calculator line the cursor is in, and all of them. Only looks.
if arguments.first == "--graph-line", arguments.count >= 2, let pid = pid_t(arguments[1]) {
    AXScanner.exposeWebContent(pid)
    Thread.sleep(forTimeInterval: 1)
    print("trusted", AXIsProcessTrusted(), "| before", AXScanner.graphLine(pid: pid) ?? "none")
    let start = Date()
    print(AXScanner.graphLines(pid: pid).map(\.name), String(format: "%.2fs", Date().timeIntervalSince(start)))
    exit(0)
}
// Capsay --try-change <model> [[last formula, shape or "", words], ...] as JSON: what each makes of the last graph.
if arguments.first == "--try-change", arguments.count >= 3 {
    Task { @MainActor in
        guard let model = try? await OllamaClient.localModels().first(where: { $0.name == arguments[1] }), let cases = try? JSONDecoder().decode([[String]].self, from: Data(arguments[2].utf8)) else { print("no model or cases"); exit(1) }
        for c in cases {
            let (words, rest) = GraphChange.split(c[2])
            var out = "not about it"
            if GraphChange.mayBe(c[2], isShape: !c[1].isEmpty), SpokenMath.request(words, onDesmos: true) == nil, !TaskExtras.isJob(words) || GraphChange.refersBack(words) {
                switch try? await GraphChange.ask(words, last: SpokenMath.written(c[0]) ?? "", shape: c[1].isEmpty ? nil : c[1], model: model) {
                case .change(let f, _): out = "change " + SpokenMath.plain(f)
                case .add(let f, _): out = "add " + SpokenMath.plain(f)
                case .other: out = "other"
                case nil: out = "failed"
                }
            }
            print(out + (rest.map { " | " + $0 } ?? "")); fflush(stdout)
        }
        exit(0)
    }
    dispatchMain()
}
// Stress suite entry points (scripts/stress). All of them are dry runs.
if arguments.first == "--sim-task", arguments.count >= 3 {
    Task { @MainActor in await StressHarness.simTask(model: arguments[1], goal: arguments[2]) }
    dispatchMain()
}
// Capsay --try-ask <model> "user" "assistant" ... "user": the question model's reply to the last turn.
if arguments.first == "--try-ask", arguments.count >= 3 {
    Task { @MainActor in
        let installed = (try? await OllamaClient.installedModels()) ?? []
        guard let model = installed.first(where: { $0.name == arguments[1] }) else { print("no model"); exit(1) }
        let turns = Array(arguments.dropFirst(2))
        let history = turns.enumerated().map { ChatMessage(role: $0.offset % 2 == 0 ? .user : .assistant, text: $0.element) }
        var reply = ""
        try? await ConversationEngine.reply(to: history, model: model) { reply += $0 }
        print(reply)
        exit(0)
    }
    dispatchMain()
}
// Capsay --try-read <model> <cases.json: [[page text, question, picture path or ""], ...]>: answers from a page or picture.
if arguments.first == "--try-read", arguments.count >= 3 {
    Task { @MainActor in
        let installed = (try? await OllamaClient.installedModels()) ?? []
        guard let model = installed.first(where: { $0.name == arguments[1] }),
              let data = FileManager.default.contents(atPath: arguments[2]),
              let cases = try? JSONDecoder().decode([[String]].self, from: data) else { print("no model or cases"); exit(1) }
        for item in cases where item.count >= 3 {
            let picture = item[2].isEmpty ? nil : FileManager.default.contents(atPath: item[2])?.base64EncodedString()
            var reply = ""
            let start = Date()
            do { try await ConversationEngine.read(item[0], question: item[1], about: nil, picture: picture, model: model) { reply += $0 } }
            catch { reply = "ERROR: \(error.localizedDescription)" }
            print("\(String(format: "%.1f", Date().timeIntervalSince(start)))s \(item[1])\n   \(reply.replacingOccurrences(of: "\n", with: " "))")
        }
        exit(0)
    }
    dispatchMain()
}
if arguments.first == "--try-chat", arguments.count >= 2 {
    Task { @MainActor in await StressHarness.chat(model: arguments[1]) }
    dispatchMain()
}
// Capsay --sort-words <file.json>: [[goal, doing, words], ...], how each is taken in the middle of a task.
if arguments.first == "--sort-words", arguments.count >= 2 {
    Task.detached {
        do {
            let model = try await ActionEngine.resolve("", progress: { _ in })
            let cases = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
            for c in cases {
                let start = Date()
                let kind = try await TaskWords.sort(c[2], goal: c[0], doing: c[1], waiting: [], model: model)
                print("\(kind.rawValue)\t\(String(format: "%.2f", Date().timeIntervalSince(start)))\t\(c[2])")
            }
            exit(0)
        } catch { print(error.localizedDescription); exit(1) }
    }
    dispatchMain()
}
// Capsay --notes-like "Capsay test": prints only the lines of the Notes window that contain those words. Types and clicks nothing.
if arguments.first == "--notes-like", arguments.count >= 2 {
    Task { @MainActor in await StressHarness.notesLike(arguments[1]) }
    NSApplication.shared.run()
}

// Capsay --run-real "request" ...: does each one for real on this Mac, answering no to every confirmation.
if arguments.first == "--run-real", arguments.count >= 2 {
    NSApplication.shared.setActivationPolicy(.accessory)
    let requests = arguments.dropFirst().prefix { !$0.hasPrefix("-") }
    Task { @MainActor in await StressHarness.real(Array(requests)) }
    NSApplication.shared.run()
}
if arguments.first == "--stress-barge" {
    Task { @MainActor in await StressHarness.barge(rounds: Int(arguments.dropFirst().first ?? "5") ?? 5) }
    dispatchMain()
}
if arguments.first == "--stress-thrash", arguments.count >= 4 {
    Task { @MainActor in await StressHarness.thrash(rounds: Int(arguments[1]) ?? 30, clip: arguments[2], model: arguments[3]) }
    dispatchMain()
}
// Capsay --bench-ax <bundle id> <out.json>: times the task snapshot and settle check on that app's
// front window (read only). Launch it with `open -n -a Capsay --args ...` so it has Capsay's Accessibility permission.
if arguments.first == "--bench-ax", arguments.count >= 3 {
    func ms(_ start: Date) -> Double { Date().timeIntervalSince(start) * 1000 }
    var out: [String: Any] = ["trusted": AXIsProcessTrusted()]
    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: arguments[1]).first {
        let pid = app.processIdentifier
        let wasOn = AXScanner.isEnhanced(pid)
        if AXScanner.isChromium(app) { AXScanner.exposeWebContent(pid, enhanced: true) }
        defer { if !wasOn { AXScanner.endEnhanced(pid) } }
        // How long until the page shows up in the tree after turning it on.
        let exposed = Date()
        var firstPage = -1.0
        while Date().timeIntervalSince(exposed) < 3 {
            if !AXScanner.snapshot(pid: pid).url.isEmpty { firstPage = ms(exposed); break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        out["page_appears_after_ms"] = firstPage
        var snaps: [Double] = [], prints: [Double] = [], old: [Double] = []
        var last = AXScanner.Snapshot()
        for _ in 0..<8 {
            var t = Date(); last = AXScanner.snapshot(pid: pid); snaps.append(ms(t))
            t = Date(); _ = AXScanner.fingerprint(pid: pid); prints.append(ms(t))
        }
        for _ in 0..<3 { // the two reads tasks used before
            let t = Date(); _ = AXScanner.controls(pid: pid, limit: 70); _ = PageReader.read(pid: pid); old.append(ms(t))
        }
        out["app"] = app.localizedName ?? ""
        out["snapshot_ms"] = snaps; out["fingerprint_ms"] = prints; out["old_two_reads_ms"] = old
        out["controls"] = last.controls.count; out["text_chars"] = last.text.count; out["visited"] = last.visited; out["url"] = last.url
        out["sample"] = last.controls.prefix(12).map { "\($0.role) \($0.labels[0].prefix(40))" + ($0.value.map { " = \($0.prefix(20))" } ?? "") }
    } else { out["error"] = "app not running" }
    if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]) { try? data.write(to: URL(fileURLWithPath: arguments[2])) }
    exit(0)
}
if arguments.first == "--make-action-model" {
    Task.detached {
        do { _ = try await ActionEngine.resolve("") { print(String(format: "\r%.0f%%", $0 * 100), terminator: "") }; print("Ready: \(ActionEngine.preferred[0])"); exit(0) }
        catch { print(error.localizedDescription); exit(1) }
    }
    dispatchMain()
}
if arguments.contains(where: { ["--download", "--transcribe", "--restore-capslock"].contains($0) }) {
    Task.detached { exit(await CommandLineMode.run(arguments)) }
    dispatchMain()
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
