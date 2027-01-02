import AppKit
import Darwin

/// Hidden entry points for the stress suite (scripts/stress). Nothing here runs in normal use, and
/// every one turns on the dry run: no click, key or message reaches the Mac.
@MainActor
enum StressHarness {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_000_000 : -1
    }

    static func emit(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            print(String(decoding: data, as: UTF8.self)); fflush(stdout)
        }
    }

    static func model(_ name: String) async throws -> OllamaModel {
        guard let model = try await OllamaClient.installedModels().first(where: { $0.name == name }) else { throw OllamaClient.Failure.notLocal(name) }
        return model
    }

    // MARK: Simulated world

    /// The screen and the effect of each step come from the test script over standard input and output.
    final class PipeWorld: TaskWorld {
        let dummy = AXUIElementCreateApplication(1)
        var goal = ""
        private var whole = ""
        func page() async -> String { whole }
        /// Answers arrive in the order asked. One reader hands them out, so a step the task gave
        /// up waiting for still gets its own answer, and the next question gets the next one.
        private var waiting: [CheckedContinuation<String?, Never>] = []
        private var reading = false

        private func ask(_ line: String) async -> [String: Any] {
            print("@@" + line); fflush(stdout)
            let reply: String? = await withCheckedContinuation { waiting.append($0); readNext() }
            guard let reply, let object = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else { return [:] }
            return object
        }

        private func readNext() {
            guard !reading, !waiting.isEmpty else { return }
            reading = true
            Task {
                let line = await Task.detached(operation: { readLine() }).value
                reading = false
                if !waiting.isEmpty { waiting.removeFirst().resume(returning: line) }
                readNext()
            }
        }

        func look() async -> TaskAgent.Screen {
            let o = await ask("LOOK")
            var screen = TaskAgent.Screen()
            screen.appName = o["app"] as? String
            screen.url = o["url"] as? String ?? ""
            screen.text = o["text"] as? String ?? ""
            screen.window = CGRect(x: 0, y: 0, width: 1440, height: 900)
            // A long page: only what is in view, cut to size as on the real screen.
            if let pieces = o["pieces"] as? [String] { screen.text = TaskAgent.relevantText(pieces, to: goal, limit: 300) }
            whole = o["page"] as? String ?? ""
            screen.moreBelow = o["below"] as? Bool ?? false
            screen.moreAbove = o["above"] as? Bool ?? false
            for (i, c) in (o["controls"] as? [[String]] ?? []).enumerated() where c.count == 2 {
                screen.controls.append(AXScanner.Node(element: dummy, role: c[0], labels: [c[1]], box: CGRect(x: 10, y: 10 + i * 30, width: 100, height: 24),
                                                      url: nil, inWeb: true, inHeading: false, order: i))
            }
            return screen
        }

        func perform(_ step: [String: Any]) async throws -> String {
            let json = String(decoding: (try? JSONSerialization.data(withJSONObject: step, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
            let o = await ask("DO " + json)
            if o["ok"] as? Bool == true { return o["done"] as? String ?? "Done" }
            let message = o["message"] as? String ?? "failed"
            switch o["error"] as? String {
            case "notFound": throw ActionExecutor.Failure.notFound(message, "the app")
            case "covered": throw ActionExecutor.Failure.covered
            case "noApp": throw ActionExecutor.Failure.noApp(message)
            case "refused": throw ActionExecutor.Failure.refused(message)
            case "moved": throw ActionExecutor.Failure.moved
            case "cancelled": throw ActionExecutor.Failure.cancelled
            default: throw MacAction.Failure.invalid(message)
            }
        }
    }

    /// Capsay --sim-task <model> "goal": runs the real task loop against the script's world.
    static func simTask(model name: String, goal: String) async {
        ActionExecutor.dryRun = true
        ScreenSettle.disabled = true
        do {
            let model = try await model(name)
            let executor = ActionExecutor()
            let agent = TaskAgent(executor: executor, model: model, sees: ProcessInfo.processInfo.environment["CAPSAY_SEES"] != nil)
            let world = PipeWorld()
            agent.world = world
            world.goal = goal
            let env = ProcessInfo.processInfo.environment
            executor.lastFormula = env["CAPSAY_LAST"].flatMap { SpokenMath.written($0) }
            agent.earlier = env["CAPSAY_EARLIER"].map { [$0] } ?? []
            // CAPSAY_TURN="2|send it to Jake instead": said once two steps are done, and taken as the panel takes it.
            var now = goal
            if let said = env["CAPSAY_TURN"]?.split(separator: "|", maxSplits: 1).map(String.init), said.count == 2, let at = Int(said[0]) {
                var count = 0
                agent.onDone = { _, _ in
                    count += 1
                    guard count == at else { return }
                    agent.pause()
                    Task { @MainActor in
                        if let new = try? await TaskWords.rewrite(goal, with: said[1], model: model) { now = new; agent.turn(to: new, words: said[1]) } else { agent.steer(said[1]) }
                        agent.resume()
                    }
                }
            }
            let start = Date()
            let summary: String
            do { summary = try await agent.run(goal) } catch { summary = "ERROR: \(error.localizedDescription)" }
            emit(["result": summary, "seconds": Date().timeIntervalSince(start), "modelCalls": agent.modelCalls,
                  "modelSeconds": agent.modelSeconds, "goal": now, "steps": agent.log, "parts": agent.parts, "footprintMB": footprintMB(), "timings": agent.timings])
        } catch { emit(["result": "ERROR: \(error.localizedDescription)"]) }
        exit(0)
    }

    // MARK: Multi-turn chat

    /// Capsay --try-chat <model>: one line per turn on standard input. "DONE: x" records what an
    /// action did, as the panel does; anything else is the user speaking. Prints each reply.
    static func chat(model name: String) async {
        ActionExecutor.dryRun = true
        do {
            let model = try await model(name)
            var history: [ChatMessage] = []
            while let line = await Task.detached(operation: { readLine() }).value {
                if line.hasPrefix("DONE: ") {
                    history.append(ChatMessage(role: .action, text: String(line.dropFirst(6))))
                    continue
                }
                history.append(ChatMessage(role: .user, text: line))
                var reply = ""
                let start = Date()
                try await ActionEngine.reply(to: history, model: model) { reply += $0 }
                let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if !MacAction.looksLikeJSON(text) { history.append(ChatMessage(role: .assistant, text: text)) }
                emit(["turn": line, "reply": text, "seconds": Date().timeIntervalSince(start)])
            }
        } catch { emit(["error": error.localizedDescription]) }
        exit(0)
    }

    static func notesLike(_ words: String) async {
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.Notes" }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes"), let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init()) else { exit(1) }
        try? await Task.sleep(for: .seconds(4))
        let shot = AXScanner.snapshot(pid: app.processIdentifier, controlLimit: 400, textLimit: 20000, seconds: 5, maxVisited: 20000, rows: true)
        for (i, c) in shot.controls.enumerated() {
            let all = c.labels.joined(separator: " | ")
            if all.contains(words) || c.value?.contains(words) == true { emit(["at": i, "role": c.role, "labels": all, "value": c.value ?? ""]) } else if ActionPolicy.isTextRole(c.role) { emit(["at": i, "role": c.role, "length": c.value?.count ?? 0, "focused": c.focused, "box": "\(c.box)", "labels": c.labels.map(\.count)]) } else if c.role == "AXButton" { emit(["button": c.labels[0]]) }
        }
        for c in shot.controls where c.role == "AXRow" { emit(["row": "\(c.box)", "name": c.box.minX > -600 && c.labels[0].contains(", ") ? "(a note)" : c.labels.joined(separator: " | "), "value": c.value ?? ""]) }
        // Folder names only: rows of notes carry a time.
        emit(["folders": shot.controls.filter { $0.role == "AXRow" && !$0.labels[0].contains(", ") }.map { $0.labels[0] }])
        emit(["window": "\(AXScanner.window(app.processIdentifier).map(AXScanner.frame) ?? .zero)", "controls": shot.controls.count, "textLines": shot.text.split(separator: "\n").filter { $0.contains(words) }.map(String.init)])
        if !running { app.terminate() }
        exit(0)
    }

    // MARK: Real requests

    /// Capsay --run-real "request" ...: each request through the app's own path, for real, on this Mac.
    /// Every confirmation is answered no, so nothing is sent, called, bought, deleted or quit.
    static func real(_ requests: [String]) async {
        ReplySpeaker.silent = true
        ActionPolicy.unattended = true
        ActionExecutor.testBrowser = UserDefaults.standard.string(forKey: "testBrowser").flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        let conversation = ConversationModel()
        conversation.speakReplies = false
        if ProcessInfo.processInfo.arguments.contains("-trace") { TaskAgent.trace = { emit(["trace": $0]) } }
        conversation.open()
        try? await Task.sleep(for: .seconds(30)) // the model loads and warms up
        // Only what the test opened is closed again; whatever was already running is the user's.
        let theirs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let browser = UserDefaults.standard.string(forKey: "testBrowser") ?? "com.operasoftware.OperaGX"
        guard var window = await TabSwitcher.testWindow(in: browser), let theirTabs = await TabSwitcher.tabsOutside(window, in: browser) else {
            emit(["noTestWindow": true]) // nothing runs in the user's own windows
            exit(3)
        }
        emit(["tabsAtStart": theirTabs.count])
        for request in requests {
            // "open Photos @@ then open Notes": the second part is said in hands-free while the first runs.
            let parts = request.components(separatedBy: " @@ "), text = parts[0]
            var said = parts.dropFirst().first
            conversation.handsFree = said != nil
            NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
            // A heavy page can keep the browser from answering for a while, or a test may have closed its own window.
            var ready = await TabSwitcher.bringForward(window, in: browser)
            for _ in 0..<4 where !ready { try? await Task.sleep(for: .seconds(2)); ready = await TabSwitcher.bringForward(window, in: browser) }
            if !ready, let new = await TabSwitcher.testWindow(in: browser) { window = new; emit(["newTestWindow": true]); ready = true }
            guard ready else { emit(["noTestWindow": true]); exit(3) }
            try? await Task.sleep(for: .seconds(1))
            conversation.clear()
            let start = Date()
            var declined: [String] = [], timedOut = false
            conversation.submit(text)
            repeat {
                try? await Task.sleep(for: .milliseconds(100))
                if let words = said, conversation.hearsTask {
                    said = nil
                    try? await Task.sleep(for: .seconds(1.5))
                    let before = VolumeDip.current
                    conversation.startListening() // the same calls as the open microphone
                    conversation.speechBegan()
                    try? await Task.sleep(for: .seconds(1))
                    let during = VolumeDip.current
                    VolumeDip.up()
                    conversation.cancelTurn()
                    conversation.hear(words, raw: words)
                    emit(["said": words, "volume": [before ?? -1, during ?? -1, VolumeDip.current ?? -1]])
                }
                if let card = conversation.confirmation { declined.append(card.question); conversation.resolveConfirmation(false) }
                if Date().timeIntervalSince(start) > 130 { timedOut = true; conversation.clear() }
            } while !timedOut && conversation.status != .ready
            let seconds = Date().timeIntervalSince(start)
            try? await Task.sleep(for: .seconds(2))
            emit(["request": request, "seconds": seconds, "timedOut": timedOut, "declined": declined,
                  "front": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
                  "messages": conversation.messages.dropFirst().map { "\($0.role == .action ? ($0.isError ? "✗" : "✓") : "says"): \($0.text)" }])
            // Asked politely, never forced: an app with something unsaved may stay open.
            func opened() -> [NSRunningApplication] {
                NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !theirs.contains($0.processIdentifier) && $0.processIdentifier != getpid() }
            }
            opened().forEach { $0.terminate() }
            for _ in 0..<20 where !opened().isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            await TabSwitcher.clearTestWindow(window, in: browser)
            let now = await TabSwitcher.tabsOutside(window, in: browser)
            emit(["tabsLeft": now.map { theirTabs.intersection($0).count } ?? -1, "tabsAtStart": theirTabs.count, "extraTabs": now.map { $0.subtracting(theirTabs).count } ?? -1])
            if case let left = opened(), !left.isEmpty { emit(["leftOpen": left.map { $0.localizedName ?? "" }]) }
        }
        await TabSwitcher.closeTestWindow(window, in: browser)
        exit(0)
    }

    // MARK: Barge-in

    /// Capsay --stress-barge <rounds>: asks, then cuts in at random moments with new questions,
    /// on the real conversation engine (silent voice, dry run). Reports anything left running
    /// and any text that kept arriving in a reply after it was cut off.
    static func barge(rounds: Int) async {
        ActionExecutor.dryRun = true
        ReplySpeaker.silent = true
        let conversation = ConversationModel()
        conversation.speakReplies = true
        conversation.open()
        try? await Task.sleep(for: .seconds(4)) // let the model load, as it does while you talk
        let questions = ["Explain how a rainbow forms, in detail.", "Actually, tell me about volcanoes instead.",
                         "No wait, describe how bees make honey.", "Forget that, how do airplanes stay up?",
                         "Last one: why is the ocean salty?", "Explain photosynthesis step by step.",
                         "Tell me the history of the bicycle.", "How does a refrigerator work?"]
        var leaks = 0, overlaps = 0
        var cutAt: [Double] = []
        let begin = Date()
        for round in 0..<rounds {
            conversation.submit(questions[round % questions.count])
            let wait = Double.random(in: 0.15...1.2)
            try? await Task.sleep(for: .seconds(wait))
            cutAt.append(wait)
            // Cut in: what the bubbles say now must not change afterwards.
            conversation.startListening()
            // What was shown at the moment of cutting in must not change afterwards.
            let before = conversation.messages.map(\.text)
            try? await Task.sleep(for: .milliseconds(100))
            if conversation.isSpeaking { overlaps += 1 } // speech must have stopped
            try? await Task.sleep(for: .milliseconds(300))
            let after = conversation.messages.prefix(before.count).map(\.text)
            if Array(after) != before { leaks += 1 }
            conversation.listeningStopped()
        }
        // The last one runs to the end.
        conversation.submit("In one sentence, what is 2 plus 2?")
        var waited = 0.0
        while conversation.status != .ready, waited < 60 { try? await Task.sleep(for: .milliseconds(100)); waited += 0.1 }
        let finalReply = conversation.messages.last(where: { $0.role == .assistant })?.text ?? ""
        try? await Task.sleep(for: .seconds(1))
        emit(["rounds": rounds, "leakedText": leaks, "speechStillPlaying": overlaps, "finalReply": finalReply,
              "finalSeconds": waited, "statusAtEnd": "\(conversation.status)", "stillSpeaking": conversation.isSpeaking,
              "totalSeconds": Date().timeIntervalSince(begin), "messages": conversation.messages.count, "footprintMB": footprintMB()])
        exit(0)
    }

    // MARK: Mixed load

    /// Capsay --stress-thrash <rounds> <clip.wav> <model>: dictation, chat and a task step back
    /// to back, timing each stage and the memory Capsay itself holds.
    static func thrash(rounds: Int, clip: String, model name: String) async {
        ActionExecutor.dryRun = true
        do {
            let pipeline = TranscriptionPipeline()
            try await pipeline.loadSpeech(.parakeetV3, progress: { _ in })
            try await pipeline.loadCleanup(.s1Mini, styling: .semiFormal, ollamaModel: "", progress: { _ in })
            let samples = try AudioRecorder.load(file: URL(fileURLWithPath: clip))
            let model = try await model(name)
            let agent = TaskAgent(executor: ActionExecutor(), model: model, sees: false)
            var screen = TaskAgent.Screen()
            screen.appName = "Safari"
            screen.url = "https://shop.example.com"
            let dummy = AXUIElementCreateApplication(1)
            for (i, label) in ["Search", "Go", "Cart", "Duracell AA 24 Pack", "Add to Cart", "AmazonBasics AA 48 Pack", "Add to Cart"].enumerated() {
                screen.controls.append(AXScanner.Node(element: dummy, role: i == 0 ? "AXTextField" : "AXButton", labels: [label],
                                                      box: .zero, url: nil, inWeb: true, inHeading: false, order: i))
            }
            screen.text = "Duracell AA 24 Pack $18.99. AmazonBasics AA 48 Pack $14.49."
            var history: [ChatMessage] = []
            let chats = ["what's a good name for a cat", "turn the volume down", "how far is the moon", "open Notes and type hello",
                         "explain gravity in one sentence", "skip this song"]
            for round in 0..<rounds {
                var row: [String: Any] = ["round": round]
                var t = Date()
                let heard = try await pipeline.process(samples, vocabulary: [], bypassCleanup: false)
                row["dictationMs"] = Date().timeIntervalSince(t) * 1000
                row["sttMs"] = heard.sttMs
                row["cleanupMs"] = heard.cleanupMs
                t = Date()
                history.append(ChatMessage(role: .user, text: chats[round % chats.count]))
                var first: Double?
                var reply = ""
                try await ActionEngine.reply(to: history, model: model) { piece in
                    if first == nil { first = Date().timeIntervalSince(t) * 1000 }
                    reply += piece
                }
                row["chatFirstMs"] = first ?? -1
                row["chatMs"] = Date().timeIntervalSince(t) * 1000
                if !MacAction.looksLikeJSON(reply) { history.append(ChatMessage(role: .assistant, text: reply)) }
                if history.count > 12 { history.removeFirst(history.count - 12) }
                t = Date()
                _ = try await agent.ask(goal: "add the cheapest AA batteries to my cart", screen: screen)
                row["taskStepMs"] = Date().timeIntervalSince(t) * 1000
                t = Date()
                _ = QuickCommand.parse("open Spotify", appExists: { _ in true })
                _ = TaskHint.isTask("add AA batteries to my cart")
                row["routeMs"] = Date().timeIntervalSince(t) * 1000
                row["footprintMB"] = footprintMB()
                emit(row)
            }
        } catch { emit(["error": error.localizedDescription]) }
        exit(0)
    }
}
