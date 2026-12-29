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
    private static let primed = primer + [["role": "assistant", "content": "Ready."]]

    static func warm(_ model: OllamaModel) async {
        if model.name.hasPrefix(LocalServer.prefix), LocalServer.base.map(LocalServer.isLocal) != true { return } // an online service may charge
        guard let request = try? OllamaClient.request("api/chat", body(model, messages: primer, stream: false, tokens: 1), timeout: 90) else { return }
        _ = try? await OllamaClient.data(for: request)
    }

    static func reply(to history: [ChatMessage], model: OllamaModel, context: String = "", onText: @escaping @MainActor (String) -> Void) async throws {
        let messages = primed + [["role": "user", "content": question(LocalServer.shareable(history, model.name), context: context)]]
        let request = try OllamaClient.request("api/chat", body(model, messages: messages, stream: true, tokens: 400), timeout: 120)
        var steps: [[String: Any]] = []
        try await OllamaClient.stream(request) { line in
            try Task.checkCancellation()
            guard let message = line["message"] as? [String: Any] else { return }
            if let text = message["content"] as? String, !text.isEmpty { await onText(text) }
            // Ollama's Gemma parser takes {"action": ...} steps for native tool calls and moves them out
            // of the text; put them back in the shape everything else reads.
            for call in message["tool_calls"] as? [[String: Any]] ?? [] {
                guard let function = call["function"] as? [String: Any], let name = function["name"] as? String else { continue }
                var step = function["arguments"] as? [String: Any] ?? [:]
                step["action"] = name
                steps.append(step)
            }
        }
        if !steps.isEmpty, let data = try? JSONSerialization.data(withJSONObject: steps.count == 1 ? steps[0] : steps, options: [.sortedKeys]) {
            await onText(String(decoding: data, as: UTF8.self))
        }
    }

    /// Recent turns travel inside the question. As separate turns, Ollama would save another
    /// 50 MB checkpoint for each one. Twelve messages keep "the first app" and "change that to 7"
    /// in reach (four lost them in the stress tests); at 180 characters each that is under 700
    /// tokens of the 8K context.
    static func question(_ history: [ChatMessage], context: String = "") -> String {
        guard let last = history.last(where: { $0.role == .user }), let index = history.lastIndex(of: last) else { return "" }
        let asked = String(last.text.suffix(2000))
        let earlier = history[..<index].filter { !$0.isError && !$0.text.isEmpty && !$0.fromPage }.suffix(12)
        let known = (MemoryStore.prompt(limit: 400).map { "Known about me: \($0)\n" } ?? "") + appsLine(history) + context
        guard !earlier.isEmpty else { return known.isEmpty ? asked : known + "\nNow: " + asked }
        let lines = earlier.map { m -> String in
            let text = m.text.replacingOccurrences(of: "\n", with: " ")
            return "\(m.role == .user ? "User" : m.role == .action ? "Done" : "You"): \(text.count > 180 ? text.prefix(180) + "..." : text)"
        }
        return known + "Earlier, for context only (do not repeat it):\n" + lines.joined(separator: "\n") + "\n\nNow: " + asked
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

    private static func body(_ model: OllamaModel, messages: [[String: String]], stream: Bool, tokens: Int) -> [String: Any] {
        var body: [String: Any] = [
            "model": model.name, "messages": messages, "stream": stream, "keep_alive": "5m",
            "options": ["num_ctx": contextTokens, "num_predict": tokens, "temperature": 0, "presence_penalty": 0],
        ]
        if model.thinks { body["think"] = false }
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
