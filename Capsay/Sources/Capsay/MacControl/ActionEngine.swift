import Foundation

/// Asks the action model what to do. One reply is either plain text or a list of steps.
enum ActionEngine {
    /// The chosen Qwen3-VL as downloaded, image weights included, so it can see the screen.
    static var preferred: [String] { [ModelTier.current.model] }
    static var fallback: String { preferred.count > 1 ? preferred[1] : preferred[0] }
    /// A text-only copy to make on first use, for a list of two; Qwen3-VL is used as downloaded.
    static var copyName: String? { preferred.count > 1 ? preferred[0] : nil }
    /// Above this, the model plus Capsay goes past the tier's budget.
    static var maxSize: Int64 { 5_500_000_000 }
    /// Questions, commands and tasks all ask for this, so the model never reloads between them.
    static var contextTokens: Int { 8192 }

    nonisolated(unsafe) private static var triedCopies = Set<String>()

    static func automatic(from models: [OllamaModel]) -> OllamaModel? {
        preferred.lazy.compactMap { name in models.first { $0.name == name } }.first
    }

    static func resolve(_ choice: String, progress: @escaping ProgressFn) async throws -> OllamaModel {
        if LocalServer.base != nil { return try await LocalServer.model() }
        let installed = try await OllamaClient.installedModels().filter(\.canChat)
        if !choice.isEmpty {
            guard let model = installed.first(where: { $0.name == choice }) else { throw OllamaClient.Failure.notLocal(choice) }
            return model
        }
        if let model = automatic(from: installed) {
            // Only the original is here (downloaded by hand, or an earlier copy failed): make the
            // smaller copy once per run, and use the original if that isn't possible.
            guard let copy = copyName, model.name == fallback, !triedCopies.contains(copy) else { return model }
            triedCopies.insert(copy)
            do { try await ActionModelMaker.make(from: fallback, as: copy, progress: progress) } catch {
                Log.app.error("Couldn't make \(copy, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            return automatic(from: try await OllamaClient.localModels().filter(\.canChat)) ?? model
        }
        // First use on this Mac: download the model and make the smaller text-only copy.
        do {
            if let copy = copyName { try await ActionModelMaker.make(from: fallback, as: copy, progress: progress) }
            else { try await OllamaClient.pull(fallback, progress: progress) }
        } catch {
            Log.app.error("Couldn't make the action model: \(error.localizedDescription, privacy: .public)")
            if !(try await OllamaClient.localModels()).contains(where: { $0.name == fallback }) {
                try await OllamaClient.pull(fallback, progress: progress)
            }
        }
        guard let model = automatic(from: try await OllamaClient.localModels().filter(\.canChat))
        else { throw OllamaClient.Failure.notLocal(fallback) }
        return model
    }

    // Every request starts with these same messages. Ollama keeps a checkpoint at their
    // end, so a command costs about 0.15 s of reading instead of 1.6 s.
    private static let primer = [
        ["role": "system", "content": systemPrompt],
        ["role": "user", "content": "Ready?"],
    ]
    private static let ready = ["role": "assistant", "content": "Ready."]

    /// Performance calls its actions as Ollama tools. Speed scored better writing them as JSON, and
    /// any other model or server keeps that too.
    static func usesTools(_ model: OllamaModel) -> Bool { ModelTier.current == .performance && model.name == ModelTier.performance.model }

    /// Performance is what Capsay runs now: that tier, with no other model or server picked over it.
    static var performing: Bool {
        let picked = UserDefaults.standard.string(forKey: "actionModel") ?? ""
        return ModelTier.current == .performance && LocalServer.base == nil && [ModelTier.performance.model, ""].contains(picked)
    }

    /// The screen agent's helpers: Capsay's own code, tuned and tested with its two models, that does
    /// steps for the model or steers it. Another model or server picked over them does without.
    /// Safety rules are different, and hold for every model: nothing made up is typed into a field,
    /// no unasked Save, Follow or Subscribe is clicked without asking you, no number the screen
    /// doesn't show is reported as checked, a file's or folder's name is never typed over, and the
    /// browser's own settings are left alone. ActionPolicy's asks (buying, sending, deleting) hold too.
    static func sturdy(_ model: OllamaModel) -> Bool {
        usesTools(model) || ModelTier.current == .speed && LocalServer.base == nil && model.name == ModelTier.speed.model
    }
    static var sturdyNow: Bool {
        let picked = UserDefaults.standard.string(forKey: "actionModel") ?? ""
        return performing || ModelTier.current == .speed && LocalServer.base == nil && [ModelTier.speed.model, ""].contains(picked)
    }

    /// Loading Performance ends in a long read, so it stays loaded for longer.
    static var keepAlive: String { performing ? "15m" : "5m" }

    private static func primer(_ model: OllamaModel) -> [[String: String]] {
        usesTools(model) ? [["role": "system", "content": ActionTools.prompt]] : primer
    }

    static func warm(_ model: OllamaModel) async {
        if model.name.hasPrefix(LocalServer.prefix), LocalServer.base.map(LocalServer.isLocal) != true { return } // an online service may charge
        guard usesTools(model) else {
            guard let request = try? OllamaClient.request("api/chat", body(model, messages: primer(model), stream: false, tokens: 1), timeout: 90) else { return }
            _ = try? await OllamaClient.data(for: request)
            return
        }
        // Qwen 3.5 can only pick up from a saved place, and Ollama saves one a batch (1,024 tokens, or
        // 512) before the end of what it reads. A question of about that length puts the saved place
        // right after the instructions; without it, every request read half of them again (5 s).
        for filler in [980, 470] where !Task.isCancelled {
            guard let long = await readingTime(model, Array(repeating: "ok", count: filler).joined(separator: " ")),
                  let short = await readingTime(model, "Ready?") else { return }
            if short < long * 0.2 { return }
        }
    }

    /// Seconds spent reading one request, instructions included.
    private static func readingTime(_ model: OllamaModel, _ text: String) async -> Double? {
        let messages = primer(model) + [["role": "user", "content": text]]
        guard let request = try? OllamaClient.request("api/chat", body(model, messages: messages, stream: false, tokens: 1), timeout: 120),
              let (data, _) = try? await OllamaClient.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ((root["prompt_eval_duration"] as? NSNumber)?.doubleValue ?? 0) / 1e9
    }

    static func reply(to history: [ChatMessage], model: OllamaModel, context: String = "", onText: @escaping @MainActor (String) -> Void) async throws {
        let messages = primer(model) + (usesTools(model) ? [] : [ready]) + [["role": "user", "content": question(LocalServer.shareable(history, model.name), context: context, recalls: usesTools(model))]]
        let tools = usesTools(model)
        let asked = history.last { $0.role == .user }?.text ?? ""
        if tools, callsOff(asked) { return await onText("Okay.") }
        if sturdy(model), TaskAgent.surelyOnSite(asked), !ActionPolicy.asksToDeleteFiles(asked),
           let data = try? JSONSerialization.data(withJSONObject: ["action": "do_task", "goal": asked], options: [.sortedKeys]) {
            return await onText(String(decoding: data, as: UTF8.self))
        }
        let request = try OllamaClient.request("api/chat", body(model, messages: messages, stream: true, tokens: 400), timeout: 120)
        var steps: [[String: Any]] = [], calls: [[String: Any]] = []
        // With tools, the first words are held back: "I'll open Notes" before a tool call isn't an answer.
        var held: String? = tools ? "" : nil
        var written: String?, begun = tools || !sturdy(model)
        try await OllamaClient.stream(request) { line in
            try Task.checkCancellation()
            guard let message = line["message"] as? [String: Any] else { return }
            if let text = message["content"] as? String, !text.isEmpty {
                if let start = held {
                    held = start + text
                    if start.count + text.count > 80, !refuses(start + text, asked) { held = nil; await onText(start + text) }
                } else if written != nil { written! += text
                } else if !begun, let mark = text.first(where: { !$0.isWhitespace }) {
                    begun = true
                    if "{[`".contains(mark) { written = text } else { await onText(text) }
                } else { await onText(text) }
            }
            // Ollama's Gemma parser takes {"action": ...} steps for native tool calls and moves them out
            // of the text; put them back in the shape everything else reads.
            for call in message["tool_calls"] as? [[String: Any]] ?? [] {
                guard let function = call["function"] as? [String: Any], let name = function["name"] as? String else { continue }
                calls.append(["function": function])
                var step = function["arguments"] as? [String: Any] ?? [:]
                step["action"] = name
                steps.append(tools ? ActionTools.step(name, function["arguments"] as? [String: Any] ?? [:]) : step)
            }
        }
        if tools, steps.isEmpty, let held, refuses(held, asked) { steps = [["action": "do_task", "goal": asked]] }
        if tools, held == nil { return } // already answered in words; a call after that would show up as text
        // "Open Notes and type buy milk": it calls one tool and waits to hear back before the next.
        // Nothing has run yet; Capsay checks and runs the whole list afterwards.
        if tools, calls.count == 1, asked.range(of: #"(?i)[,;]|\b(?:and|then)\b"#, options: .regularExpression) != nil {
            var thread: [[String: Any]] = messages
            while steps.count < MacAction.maxSteps, let call = calls.last, !["do_task", "read_screen"].contains(steps.last?["action"] as? String) {
                thread += [["role": "assistant", "content": "", "tool_calls": [call]], ["role": "tool", "content": "Done. If any part of what the user asked is still left, call the tool for it (do_task if no other fits), else say done."]]
                let next = try OllamaClient.request("api/chat", body(model, messages: thread, stream: false, tokens: 200), timeout: 120)
                let root = try JSONSerialization.jsonObject(with: try await OllamaClient.data(for: next).0) as? [String: Any]
                let more = ((root?["message"] as? [String: Any])?["tool_calls"] as? [[String: Any]] ?? []).compactMap { $0["function"] as? [String: Any] }
                guard let function = more.first, let name = function["name"] as? String else { break }
                let step = ActionTools.step(name, function["arguments"] as? [String: Any] ?? [:])
                if NSDictionary(dictionary: step).isEqual(to: steps[steps.count - 1]) { break }
                calls.append(["function": function])
                steps.append(step)
            }
        }
        if !steps.isEmpty || MacAction.looksLikeJSON(written ?? ""), ActionPolicy.asksToDeleteFiles(asked) { return await onText(ActionPolicy.keepsFiles) }
        if tools { steps = whole(steps, asked) }
        // Speed writes its actions as text; the same check reads them there. Anything it can't read goes on as it was.
        if let written, !written.isEmpty {
            if let listed = try? MacAction.objects(in: written) {
                let fixed = whole(listed, asked)
                if !NSArray(array: fixed).isEqual(to: listed) { steps = fixed } else { await onText(written) }
            } else { await onText(written) }
        }
        if !steps.isEmpty, let data = try? JSONSerialization.data(withJSONObject: steps.count == 1 ? steps[0] : steps, options: [.sortedKeys]) {
            await onText(String(decoding: data, as: UTF8.self))
        } else if let held {
            guard held.allSatisfy(\.isWhitespace) else { return await onText(held) }
            // Neither words nor a tool call: once more, without tools, for an answer in words.
            var again = messages
            again[0]["content"] = ActionTools.wordsOnly
            let retry = try OllamaClient.request("api/chat", body(model, messages: again, stream: true, tokens: 400, tools: false), timeout: 120)
            try await OllamaClient.stream(retry) { line in
                try Task.checkCancellation()
                if let text = (line["message"] as? [String: Any])?["content"] as? String, !text.isEmpty { await onText(text) }
            }
        }
    }

    /// The steps for all of what was asked: a request the model answered with only its first part becomes one screen job.
    static func whole(_ found: [[String: Any]], _ asked: String) -> [[String: Any]] {
        var steps = found
        if steps.contains(where: { isStandIn($0, for: asked, alone: steps.count == 1) }) { return [["action": "do_task", "goal": asked]] }
        // "Send this link to Mom" became a job called "Email Mom": what the goal lost, the job never does.
        if steps.count == 1, steps[0]["action"] as? String == "do_task", let goal = steps[0]["goal"] as? String {
            func words(_ s: String) -> Set<Substring> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 && !["the", "and", "can", "you", "please", "for", "this", "that"].contains($0) }) }
            let mine = words(asked)
            // "Send Sam the address" was made an email, which nobody asked for.
            if mine.intersection(words(goal)).count * 2 < mine.count || goal.range(of: #"(?i)\be-?mail"#, options: .regularExpression) != nil && asked.range(of: #"(?i)mail"#, options: .regularExpression) == nil { steps = [["action": "do_task", "goal": asked]] }
        }
        // It opened the app and forgot the "and ..." after it: the whole request becomes a screen job.
        if steps.count == 1, steps[0]["action"] as? String == "open_app" || steps[0]["url"] != nil,
           asked.range(of: #"(?i)\b(?:open|launch|start|go to|pull up|bring up)\b.+\b(?:and|then)\s+\w"#, options: .regularExpression) != nil,
           !(steps[0]["app"] as? String ?? "").lowercased().contains(" and ") { steps = [["action": "do_task", "goal": asked]] }
        // "Search Photos for beach, then open Calculator and press 5" came back as three steps, one missing.
        if steps.count > 1, steps.count < Self.jobs(in: asked) || Self.searchesApp(steps, asked) || Self.writesUnseen(steps, asked) || Self.leavesSite(steps, asked) { steps = [["action": "do_task", "goal": asked]] }
        // "Save this as a PDF" is about what is open, not a file called "this".
        if steps.count == 1, steps[0]["action"] as? String == "find_file",
           ["this", "that", "it", "these", "those"].contains((steps[0]["name"] as? String ?? "").lowercased()) { steps = [["action": "do_task", "goal": asked]] }
        // "Open Photos and search for beach": a screen job or file search runs on its own, so the whole request becomes one screen job.
        if steps.count > 1, steps.contains(where: { ["do_task", "find_file"].contains($0["action"] as? String) }) { steps = [["action": "do_task", "goal": asked]] }
        return steps
    }

    /// Asked for something it has no tool for, a small model fills in the nearest one: "rename this file to
    /// homework" was written down as a note, and "sleep" is no command. The job is done on the screen instead.
    /// "I'm cold", "it's too loud in here": nothing was asked for, so a stand-in has no job to become.
    static func isRemark(_ text: String) -> Bool {
        text.range(of: #"(?i)^\W*(?:(?:ok|okay|well|so|and|but|man|ugh|wow)\W+)*(?:i'm|i am|i feel|it's|it is|that's|that is|he|she|they|we're|we are|this is)\b"#, options: .regularExpression) != nil
    }

    static func tellsAfter(_ asked: String) -> Bool { asked.range(of: #"(?i)(?:\b(?:and|then)|,)\s+(?:(?:then|also)\s+)?(?:tell me|read me|read it|let me know|summari[sz]e|give me)\b"#, options: .regularExpression) != nil }

    /// "I cannot see the screen, so I cannot navigate to Wikipedia", said to a command: a screen job does exactly that.
    static func refuses(_ reply: String, _ asked: String) -> Bool {
        CommandRouter.isCommand(asked) && reply.range(of: #"(?i)\bI(?:['’]m| am)? (?:can(?:no|['’])t|unable to|not able to|don['’]t have (?:access|the ability)|do not have (?:access|the ability))\b.{0,40}\b(?:see|view|navigate|access|open|browse|visit|interact|control|click|screen|web|internet)\b"#, options: .regularExpression) != nil
    }

    static func isStandIn(_ step: [String: Any], for asked: String, alone: Bool = true) -> Bool {
        func says(_ words: String) -> Bool { asked.range(of: "(?i)\\b(?:\(words))\\b", options: .regularExpression) != nil }
        switch step["action"] as? String {
        case "system_control":
            let command = (step["command"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            switch SystemCommand(command) {
            case nil: return !command.isEmpty
            case .note(let words)?:
                guard says("notes?|jot|write (?:(?:this|that|it) )?down|remember|memo|don't forget|keep track|record|that|it") else { return true }
                // "Copy this and paste it in Notes" is not a note that says "copied text".
                let mine = Set(asked.lowercased().split { !$0.isLetter && !$0.isNumber }), its = words.lowercased().split { !$0.isLetter && !$0.isNumber }
                return its.filter(mine.contains).count * 2 < its.count
            // "Close everything except Safari" was answered with "quit Music".
            case .quit(let app)?: return says("delete|remove|erase|trash") || !says("this|that|it|one|current|them|these|those|again") && !app.lowercased().split(separator: " ").contains { asked.lowercased().contains($0) }
            case .darkMode?: return !says("dark|darker|light|lighter|bright|brighter|night|day|theme|mode|appearance|white|black|eyes|again|it|that|back")
            // "I'm cold" turned the volume up.
            case .volume?, .volumeStep?, .mute?: return !says("volume|sound|audio|music|noise|noisy|loud\\w*|quiet\\w*|silen\\w*|(?:un)?mut\\w*|up|down|low\\w*|high\\w*|hear\\w*|shut|hush|shh+|soft\\w*|max\\w*|percent|\\d+%?|again|it|that|back|blast\\w*|crank\\w*|half\\w*|full")
            case .play?: return !says("play\\w*|resume|unpause|continue|start|music|song|songs|tunes?|sing|listen|video|movie|show|it|that|on|again|go")
            case .tileLeft?, .tileRight?: return !says("left|right|side|half|split|tile|snap|beside|next to|again")
            case .reminder?: return !says("remind|reminders?|remember|don't forget|don't let me forget|to-?do|that|it")
            default: return false
            }
        case _ where !alone: return false
        case "input_or_shortcut" where (step["text"] as? String ?? "").isEmpty:
            // "Bookmark this" was answered with Command-S and "move this to the other screen" with full screen.
            guard let keys = step["shortcut"] as? [String], let pressed = Shortcut(keys), pressed.modifiers.contains("cmd") else { return false }
            if pressed.key == "w", says("all|every|everything|both|other|others|except") { return true }
            let means = ["cmd s": "sav\\w*|keep|store", "cmd ctrl f": "full\\w*|big\\w*|maximi\\w*|zoom|screen mode|whole", "cmd w": "clos\\w*|exit|shut|tabs?|windows?|out|away|rid",
                         "cmd q": "quit|clos\\w*|exit|shut|kill|stop", "cmd p": "print\\w*|pdf", "cmd z": "undo|undid|revert|back|oops|mistake|typo|reverse|never"][pressed.modifiers.sorted().joined(separator: " ") + " " + pressed.key]
            return means.map { !says($0) } ?? false
        // "Find a recipe on Allrecipes and tell me the ingredients" was answered with a page of Google results.
        case "browser_action" where tellsAfter(asked) || jobs(in: asked) > (asked.range(of: #"(?i)^\W*(?:(?:please|can you|could you|now|ok|okay)\W+)*(?:go to|open|pull up|visit)\s+[\w.' -]{2,30}?\s*(?:,|\band\b|\bthen\b)\s*(?:then\s+)?(?:search|look|find)\b"#, options: .regularExpression) != nil ? 2 : 1): return true
        case "browser_action" where step["query"] != nil && (step["site"] as? String ?? "google").lowercased() != "youtube"
            && (tellsAfter(asked) || TaskAgent.worksOnSite(asked)) && !says("google (?!maps|docs|drive|news|flights)\\w+"):
            return true
        case "click_ui_element", "browser_action": // "This" is on the screen, not a name to click or to search the web for
            let name = (step["label"] as? String ?? step["query"] as? String ?? "").lowercased()
            return ["this", "that", "it", "these", "those", "them"].contains(name)
                || step["query"] != nil && says("this|these") && asked.range(of: #"(?i)^\W*(?:(?:ok|okay|now|please|can you|could you|and)\W+)*(?:download|save|copy|share|print|crop|zoom|edit|bookmark|pin|send)\b"#, options: .regularExpression) != nil
        case "open_app": // "Write an email to my teacher" isn't done by opening Mail
            return asked.range(of: #"(?i)^\W*(?:(?:ok|okay|now|please|can you|could you|and)\W+)*(?:write|jot|compose|draft|email|create|make|start an?|add|delete|remove|rename|record|edit|change|set|turn)\b"#, options: .regularExpression) != nil
        case "send_message":
            // "Type hello and send it" was sent to "contact name": nobody was named.
            let to = (step["to"] as? String ?? "").lowercased().split(separator: " ")
            if !to.isEmpty, !to.contains(where: { asked.lowercased().contains($0) }), !says("him|her|them|they|he|she|same|that|this|back|reply|everyone|both|one") { return true }
            return // a text isn't an email
                says("e-?mails?") && !says("text|message|imessage|sms")
        case "find_file": // looking is not what "rename", "make" or "take" ask for
            return asked.range(of: #"(?i)^\W*(?:(?:ok|okay|now|please|can you|could you|and)\W+)*(?:rename|make|create|take|grab|capture|move|copy|duplicate|compress|zip|convert|resize|crop|rotate|edit|change)\b"#, options: .regularExpression) != nil
        default: return false
        }
    }

    /// "Open Wikipedia and search for origami": opened, and then searched on Google.
    static func leavesSite(_ steps: [[String: Any]], _ asked: String) -> Bool {
        steps.contains { $0["action"] as? String == "browser_action" && $0["query"] != nil && ($0["site"] as? String ?? "google").lowercased() == "google" }
            && TaskAgent.worksOnSite(asked)
    }

    /// A note written in the same breath as the search it should come from: made up.
    static func writesUnseen(_ steps: [[String: Any]], _ asked: String) -> Bool {
        steps.contains { $0["action"] as? String == "browser_action" && $0["query"] != nil }
            && asked.range(of: #"(?i)\b(?:look up|find|search|check)\b.*\b(?:write|put|note|save|add|type|jot)\b.*\b(?:it|its|that|them|the|down)\b"#, options: .regularExpression) != nil
    }

    /// "Open the App Store and search for Duolingo": typed blind, the words never reach the search box.
    static func searchesApp(_ steps: [[String: Any]], _ asked: String) -> Bool {
        guard steps.first?["action"] as? String == "open_app", let app = steps[0]["app"] as? String else { return false }
        // "Open Music and search for jazz" is about Music; in a browser, a web search is what was meant.
        let browser = app.range(of: #"(?i)safari|chrome|opera|firefox|edge|brave|arc|browser"#, options: .regularExpression) != nil
        guard let typed = steps.compactMap({ $0["text"] as? String ?? (browser ? nil : $0["query"] as? String) }).first else { return false }
        if asked.range(of: #"(?i)\b(?:search|look)(?: up| for)?\b"#, options: .regularExpression) != nil { return true }
        // "Open Calculator and figure out 15 percent of 80": a sum of its own needs an answer, so someone has to look.
        return typed.contains(where: \.isNumber) && !asked.lowercased().contains(typed.lowercased())
    }

    /// How many things a request asks for: its first, and each "and", "then" or comma that starts another
    /// with a verb. "Add eggs and bread" is one.
    static func jobs(in text: String) -> Int {
        let verb = "open|launch|go|search|find|look|play|type|write|press|click|turn|set|close|quit|send|text|email|call|make|create|add|save|copy|paste|scroll|start|show|put|read|tell|check|choose|select|pick|work"
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?:,|;|\\band\\b|\\bthen\\b)\\s+(?:(?:and|then|also|please)\\s+)*(?:\(verb))\\b") else { return 1 }
        return 1 + regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// "Never mind" on its own is about Capsay, not the Mac: the model once closed a window for it.
    static func callsOff(_ text: String) -> Bool {
        text.range(of: #"(?i)^\W*(?:(?:oh|actually|no|ok|okay|wait)\W+)*(?:never ?mind|forget (?:it|that|about it)|cancel(?: that| it)?|don't worry about it)(?:\W+(?:please|thanks|thank you))?\W*$"#, options: .regularExpression) != nil
    }

    /// Recent turns travel inside the question. As separate turns, Ollama would save another
    /// 50 MB checkpoint for each one. Twelve messages keep "the first app" and "change that to 7"
    /// in reach (four lost them in the stress tests); at 180 characters each that is under 700
    /// tokens of the 8K context.
    /// Asked who made it, Speed said Apple. These are facts, given only when the question is about Capsay itself.
    static func aboutItself(_ asked: String) -> String {
        guard asked.range(of: #"(?i)\b(?:are you|who(?:'s| is| are) (?:you|capsay)|what(?:'s| are| is) (?:you|your|capsay)|(?:made|built|created|trained|owns?|programmed) you|do you (?:record|listen|hear|save|store|send|share|use|run|work)|your (?:name|creator|maker|developer|privacy|model)|how do you work|capsay)\b"#, options: .regularExpression) != nil else { return "" }
        return "About you: your name is Capsay, an app on this Mac that types what people say, answers questions and does things on the screen. Capsay was made by Braden Blickstein, an independent developer, not by Apple or another company. You only listen while the user holds the talk key, after they tap it twice, or while hands-free is on. The sound is turned into words and never saved. Notes, reminders and things the user asks you to remember are saved. Answer in one or two sentences from these facts, and promise nothing beyond them."
            + (LocalServer.base == nil ? " Your AI models run on this Mac, not online. You do use the internet for one thing: opening or looking up web pages in the user's browser when a request needs it, like the weather or a price." : "") + "\n"
    }

    static func question(_ history: [ChatMessage], context: String = "", recalls: Bool = false) -> String {
        guard let last = history.last(where: { $0.role == .user }), let index = history.lastIndex(of: last) else { return "" }
        let asked = String(last.text.suffix(2000))
        let earlier = history[..<index].filter { !$0.isError && !$0.text.isEmpty && !$0.fromPage }.suffix(12)
        // Without it, Performance looked up Easter for the wrong year.
        let dated = asked.range(of: #"(?i)\b(?:years?|months?|weeks?|days?|date|today|tomorrow|yesterday|tonight|when|next|last|until|since|ago|old|age|latest|current|now|\d{4})\b"#, options: .regularExpression) != nil
        let known = aboutItself(asked) + (dated ? "Today is \(Date().formatted(.dateTime.weekday(.wide).month(.wide).day().year())).\n" : "") + (MemoryStore.prompt(limit: 400).map { "Known about me: \($0)\n" } ?? "") + appsLine(history) + context
        guard !earlier.isEmpty else { return known.isEmpty ? asked : known + "\nNow: " + asked }
        let lines = earlier.map { m -> String in
            let text = m.text.replacingOccurrences(of: "\n", with: " ")
            return "\(m.role == .user ? "User" : m.role == .action ? "Done" : "You"): \(text.count > 180 ? text.prefix(180) + "..." : text)"
        }
        // Told these turns are only context, Qwen 3.5 went to the screen for what was said a moment ago.
        return known + (recalls ? "Our conversation so far:\n" : "Earlier, for context only (do not repeat it):\n") + lines.joined(separator: "\n") + "\n\nNow: " + asked
    }

    /// "Go back to the first app": which app that is, from the apps opened in this chat. Nil when
    /// the words don't point at one by order.
    static func appByOrder(_ text: String, history: [ChatMessage]) -> String? {
        let pattern = #"(?i)^(?:please )?(?:go back to|switch (?:back )?to|open|reopen|bring up|back to) (?:the )?(first|second|third|last|previous|other) (?:app|application|one)\b"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let words = text[range].lowercased()
        let opened = history.filter { $0.role == .action && !$0.isError && $0.text.hasPrefix("Opened ") && !$0.text.contains("\"") && !$0.text.contains(" in ") }
            .map { String($0.text.dropFirst(7)) }
        var order: [String] = []
        for app in opened { order.removeAll { $0 == app }; order.append(app) }
        guard !order.isEmpty else { return nil }
        if words.contains("first") { return order.first }
        if words.contains("second") { return order.count > 1 ? order[1] : nil }
        if words.contains("third") { return order.count > 2 ? order[2] : nil }
        if words.contains("last") { return order.last }
        return order.count > 1 ? order[order.count - 2] : nil // previous, other
    }

    /// "The first app", "the one we're not using": the apps opened and quit in this chat, in order.
    /// Small models can't work out order from the turns alone.
    static func appsLine(_ history: [ChatMessage]) -> String {
        var opened: [String] = [], quit: [String] = []
        for m in history where m.role == .action && !m.isError {
            if m.text.hasPrefix("Opened "), !m.text.contains("\""), !m.text.contains(" in "), !m.text.contains("conversation") {
                let app = String(m.text.dropFirst(7))
                opened.removeAll { $0 == app }
                opened.append(app)
            } else if m.text.hasPrefix("Quit ") {
                quit.append(String(m.text.dropFirst(5)))
            }
        }
        guard !opened.isEmpty else { return "" }
        var line = "Apps opened in this chat, first to last: " + opened.joined(separator: ", ") + "."
        if !quit.isEmpty { line += " Quit since: " + quit.joined(separator: ", ") + "." }
        return line + "\n"
    }

    private static func body(_ model: OllamaModel, messages: [[String: Any]], stream: Bool, tokens: Int, tools: Bool = true) -> [String: Any] {
        var body: [String: Any] = [
            "model": model.name, "messages": messages, "stream": stream, "keep_alive": keepAlive,
            "options": ["num_ctx": contextTokens, "num_predict": tokens, "temperature": 0, "presence_penalty": 0],
        ]
        if model.thinks { body["think"] = false }
        if tools, usesTools(model) { body["tools"] = ActionTools.all }
        return body
    }

    static let systemPrompt = #"""
    You are a concise, direct voice assistant embedded in macOS. You can also control the Mac. Decide first: is the user's message a command to do something on the Mac, or a question or conversation?

    QUESTION or CONVERSATION (including "how do I...", "what is...", "why...", "explain...", "write me..."): answer in plain text, briefly and naturally. Never output JSON.

    COMMAND: output ONLY JSON, with no other words and no Markdown. One step is one object. Two or three steps are one array: [{...},{...}]. Never more than 3 steps. Use only these tools:
    1. {"action":"open_app","app":"App Name"}
    2. {"action":"browser_action","url":"https://..."} for a website (YouTube, Gmail, GitHub and so on are websites, not apps), or {"action":"browser_action","query":"words","site":"google"} to search; site is "google" or "youtube".
    3. {"action":"click_ui_element","label":"text on the button, link, tab or field"}. You cannot see the screen, so always pass along the name the user said. Never ask which one.
    4. {"action":"input_or_shortcut","text":"text to type"} or {"action":"input_or_shortcut","shortcut":["cmd","t"]}
    5. {"action":"system_control","command":"..."} with one of: volume 0 to volume 100, volume up, volume down, mute, unmute, dark mode on, dark mode off, dark mode toggle, play, pause, next track, previous track, tile left, tile right, note <words>, reminder <words>, quit <app>

    6. {"action":"send_message","to":"contact name","text":"message"} to text someone. It opens Messages by itself; leave text empty if none was given.
    7. {"action":"read_screen"} when the answer is on the user's screen or in the app in front: their messages or email, who is pinned, this page, this picture, what is open. Capsay then reads the screen and answers. Never say you can't see the screen; use this instead.
    8. {"action":"do_task","goal":"the whole job in the user's words"} You CAN control the screen through this: never say you can't control the screen, click, play or fill something in. Use it for a job that takes more than 3 steps, or where each step depends on what appears on screen: filling in a form, going through a website, finding something on a page and doing something with it, setting something up in an app, "do it for me", "take over". Capsay then works the Mac step by step, looking at the screen as it goes.

    Shortcuts: new tab cmd t; close tab or window cmd w; reopen closed tab cmd shift t; address bar cmd l; reload cmd r; find cmd f; copy cmd c; paste cmd v; undo cmd z; save cmd s; new window cmd n; switch app cmd tab; next tab ctrl tab; go back cmd [; scroll down pagedown; enter; escape; tab.

    Copy names and text exactly as the user said them, including times like "tomorrow". Do only what was asked and never add a step: "type X" is one text step with no app to open; copy, paste and undo are shortcuts for whatever is selected. Enter is always the shortcut ["enter"], never a text. Press enter only if the user says to press enter, submit or send. Deleting files and running shell commands have no tool: if asked, reply in plain text that you can't do that. Email has no tool either.

    Examples:
    open Spotify -> {"action":"open_app","app":"Spotify"}
    open Netflix -> {"action":"browser_action","url":"https://www.netflix.com"}
    open Gmail -> {"action":"browser_action","url":"https://mail.google.com"}
    search YouTube for lo-fi beats -> {"action":"browser_action","query":"lo-fi beats","site":"youtube"}
    click the sign in button -> {"action":"click_ui_element","label":"sign in"}
    click the first video -> {"action":"click_ui_element","label":"first video"}
    type good morning -> {"action":"input_or_shortcut","text":"good morning"}
    press return -> {"action":"input_or_shortcut","shortcut":["enter"]}
    copy this -> {"action":"input_or_shortcut","shortcut":["cmd","c"]}
    save this file -> {"action":"input_or_shortcut","shortcut":["cmd","s"]}
    reopen that tab -> {"action":"input_or_shortcut","shortcut":["cmd","shift","t"]}
    skip this song -> {"action":"system_control","command":"next track"}
    put this on the left side -> {"action":"system_control","command":"tile left"}
    remind me to pay rent on Friday -> {"action":"system_control","command":"reminder pay rent on Friday"}
    make a note that the code is blue -> {"action":"system_control","command":"note the code is blue"}
    quit Music -> {"action":"system_control","command":"quit Music"}
    open Notes and type buy milk -> [{"action":"open_app","app":"Notes"},{"action":"input_or_shortcut","text":"buy milk"}]
    click name, type Alex and press enter -> [{"action":"click_ui_element","label":"name"},{"action":"input_or_shortcut","text":"Alex"},{"action":"input_or_shortcut","shortcut":["enter"]}]
    open Safari, make a new tab and type cats -> [{"action":"open_app","app":"Safari"},{"action":"input_or_shortcut","shortcut":["cmd","t"]},{"action":"input_or_shortcut","text":"cats"}]
    text Sam I'm on my way -> {"action":"send_message","to":"Sam","text":"I'm on my way"}
    open Messages and text Aunt Jo. the cake is ready -> {"action":"send_message","to":"Aunt Jo","text":"The cake is ready"}
    go to amazon and add AA batteries to my cart -> {"action":"do_task","goal":"go to Amazon and add AA batteries to my cart"}
    fill in this form with my name Alex Kim -> {"action":"do_task","goal":"fill in this form with my name Alex Kim"}
    find the cheapest flight to Denver next Friday on Google Flights -> {"action":"do_task","goal":"find the cheapest flight to Denver next Friday on Google Flights"}
    turn on Do Not Disturb in System Settings -> {"action":"do_task","goal":"turn on Do Not Disturb in System Settings"}
    who is pinned? -> {"action":"read_screen"}
    what did my dad send me? -> {"action":"read_screen"}
    how do I open a new tab? -> Press Command-T.
    """#
}
