import Foundation

/// Capsay's eight actions as Ollama tools, for the Performance model. An action that does several
/// jobs is several tools here, with real fields instead of text to fill in: Qwen 3.5 sent
/// "note <words>" back as it was written. `step` turns a call into the action MacAction.parse
/// reads, so everything after the reply is shared with Speed.
enum ActionTools {
    static var all: [[String: Any]] {
        let text: [String: Any] = ["type": "string"]
        func choice(_ words: String...) -> [String: Any] { ["type": "string", "enum": words] }
        return [
            tool("open_app", "Open or switch to an app.", ["app": text], ["app"]),
            tool("open_website", "Open a website, such as YouTube, Gmail, Netflix or GitHub.", ["url": ["type": "string", "description": "https://..."]], ["url"]),
            tool("web_search", "Search Google or YouTube, when asked to search or look something up.", ["query": text, "site": ["type": "string", "enum": ["google", "youtube"]]], ["query"]),
            tool("click_ui_element", "Click one button, link, field, video or result by the name the user said, or switch to an open tab by its name. Never ask which one.", ["label": text], ["label"]),
            tool("type_text", "Type words where the cursor is.", ["text": ["type": "string", "description": "exactly the words to type"]], ["text"]),
            tool("shortcut", "Do one of these in the app in front, to whatever is open or selected there.", ["name": ["type": "string", "enum": shortcuts.map(\.name)]], ["name"]),
            tool("press_keys", "Press other keys, when shortcut has no name for it.", ["keys": ["type": "array", "items": text]], ["keys"]),
            tool("set_volume", "Change how loud the Mac is. Give level, or change.", ["level": ["type": "integer", "description": "0 to 100"], "change": choice("up", "down", "mute", "unmute")], []),
            tool("music", "Control what is already playing or paused.", ["command": choice("resume what was paused", "pause", "skip to next", "back to previous")], ["command"]),
            tool("play_media", "Start a song, artist, album, playlist or kind of music they ask for.", ["what": text], ["what"]),
            tool("appearance", "Switch between dark mode and light mode. Nothing else.", ["to": choice("dark", "light", "the other one")], ["to"]),
            tool("tile_window", "Put the window on one half of the screen, or make it full screen.", ["side": choice("left", "right", "whole screen")], ["side"]),
            tool("add_note", "Save a note or list, only when they ask to note, save or remember something.", ["text": text], ["text"]),
            tool("add_reminder", "Remind the user of something, or wake them. Not for appointments, meetings or events.", ["text": ["type": "string", "description": "what, and when if they said"]], ["text"]),
            tool("quit_app", "Quit one app they named.", ["app": text], ["app"]),
            tool("send_message", "Text someone. Not for calls or email.",
                 ["to": ["type": "string", "description": "contact name"], "text": ["type": "string", "description": "the message; empty if none was given"]], ["to", "text"]),
            tool("call_person", "Start a phone or FaceTime call.", ["who": text], ["who"]),
            tool("send_email", "Email someone, only when they say email.", ["to": text, "text": text], ["to"]),
            tool("answer_from_screen", "Look at the screen to answer a question about what is on it: their messages or email, a page, a picture, an error. It only reads, and it can't see this conversation.",
                 ["question": ["type": "string", "description": "what they want to know"]], ["question"]),
            tool("find_file", "Find or open files and folders saved on this Mac: by name, kind, folder or day. Not for apps, websites, searching inside an app, making something new, or sending a file.",
                 ["name": ["type": "string", "description": "what they call it, such as essay, tax return or biology; empty if they only gave a kind, folder or day"], "kind": ["type": "string", "enum": FileFinder.kindNames],
                  "folder": ["type": "string", "enum": FileFinder.folders, "description": "Downloads if they say download or downloaded; anywhere if they name no folder"], "when": ["type": "string", "enum": FileFinder.times, "description": "most recent for last, latest or newest; any time if they say nothing about when"],
                  "then": ["type": "string", "enum": ["open the newest", "list them"], "description": "open only if they ask to open it"]], ["name", "kind", "folder", "when", "then"]),
            tool("do_task", "Work the Mac step by step, looking at the screen. For anything no other tool does: Wi-Fi, Bluetooth, brightness, text size and every other setting, facts about the Mac such as battery or storage, alarms, timers, directions, calendar events, appointments and meetings, answering email, saving as another format, closing everything, filling in the form or page in front of them, shopping, booking, doing something on a website, or a job of more than 3 steps.",
                 ["goal": ["type": "string", "description": "the whole job in the user's words"]], ["goal"]),
        ]
    }

    /// By name, so the model picks "copy" instead of remembering which letter it is.
    static let shortcuts: [(name: String, keys: [String])] = [
        ("copy", ["cmd", "c"]), ("cut", ["cmd", "x"]), ("paste", ["cmd", "v"]), ("select all", ["cmd", "a"]), ("undo", ["cmd", "z"]),
        ("redo", ["cmd", "shift", "z"]), ("save", ["cmd", "s"]), ("find", ["cmd", "f"]), ("print", ["cmd", "p"]),
        ("new tab", ["cmd", "t"]), ("close tab or window", ["cmd", "w"]), ("reopen closed tab", ["cmd", "shift", "t"]),
        ("next tab", ["ctrl", "tab"]), ("previous tab", ["ctrl", "shift", "tab"]), ("last tab", ["cmd", "9"]), ("new window", ["cmd", "n"]),
        ("reload", ["cmd", "r"]), ("go back", ["cmd", "["]), ("go forward", ["cmd", "]"]), ("address bar", ["cmd", "l"]),
        ("zoom in", ["cmd", "="]), ("zoom out", ["cmd", "-"]), ("minimize", ["cmd", "m"]),
        ("switch app", ["cmd", "tab"]), ("scroll down", ["pagedown"]), ("scroll up", ["pageup"]), ("top of page", ["cmd", "up"]),
        ("enter", ["enter"]), ("escape", ["escape"]), ("tab key", ["tab"]),
    ]

    static func step(_ name: String, _ fields: [String: Any]) -> [String: Any] {
        var step = fields
        func control(_ command: String) { step = ["action": "system_control", "command": command] }
        func field(_ key: String) -> String { (fields[key] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        switch name {
        case "set_volume":
            let change = field("change")
            if let level = fields["level"] as? NSNumber { control("volume \(level.intValue)") }
            else { control(["up", "down"].contains(change) ? "volume " + change : change) }
        case "music": control(["resume what was paused": "play", "skip to next": "next track", "back to previous": "previous track"][field("command")] ?? field("command"))
        case "appearance": control("dark mode " + (["dark": "on", "light": "off"][field("to")] ?? "toggle"))
        case "shortcut": step = ["action": "input_or_shortcut", "shortcut": shortcuts.first { $0.name == field("name") }?.keys ?? []]
        case "tile_window" where !["left", "right"].contains(field("side")): step = ["action": "input_or_shortcut", "shortcut": ["ctrl", "cmd", "f"]]
        case "tile_window": control("tile " + field("side"))
        case "add_note": control("note " + field("text"))
        case "add_reminder": control("reminder " + field("text"))
        case "quit_app": control("quit " + field("app"))
        case "answer_from_screen": step = ["action": "read_screen"]
        case "send_email": step = ["action": "do_task", "goal": "Email " + field("to") + (field("text").isEmpty ? "" : ": " + field("text"))]
        case "play_media": step = ["action": "do_task", "goal": "Play " + field("what")]
        case "call_person": step = ["action": "do_task", "goal": "Call " + field("who")]
        case "open_website", "web_search": step["action"] = "browser_action"
        case "type_text": step["action"] = "input_or_shortcut"
        case "press_keys": step = ["action": "input_or_shortcut", "shortcut": fields["keys"] ?? []]
        default: step["action"] = name
        }
        return step
    }

    private static func tool(_ name: String, _ about: String, _ fields: [String: Any], _ required: [String]) -> [String: Any] {
        ["type": "function", "function": ["name": name, "description": about,
                                          "parameters": ["type": "object", "properties": fields, "required": required] as [String: Any]] as [String: Any]]
    }

    static let prompt = """
    You are the voice assistant on the user's Mac. They speak to you; your words show in a small panel and are read aloud.

    First decide: do they want something done on the Mac, or an answer from you?

    Doing: when they want something done on the Mac, call the tool that does exactly that, with no words. For two or three \
    things, make a call for each, in order: opening an app and typing in it is two calls. If no tool does exactly what they \
    asked, call do_task with their words. Never use a tool for something else because it seems close: a wrong action is worse \
    than none. Do only what was asked and never add a step.

    Looking: for a question whose answer is on their screen, or about a "this" or "that" you were not told, call answer_from_screen. \
    When they want something done to what is on the screen, that is Doing: call shortcut if it has a name for it, else do_task.

    Answering: questions, conversation, advice, study help, quizzes, jokes and writing are not jobs for a tool: reply in words, from \
    what you know. "How do I..." asks you to explain, not to do it. Talk like a helpful friend: one or two short sentences, no lists, \
    no Markdown, no links. Go longer only when they ask for detail, steps or a piece of writing. For news, weather, scores, \
    prices or anything that changes, call web_search.

    Remembering: a message may start with your conversation so far: "User" is them, "You" is you, "Done" is what the Mac did. Use them to \
    understand "it", "that", "the first one", "instead" or "the same", then respond only to what comes after "Now:". If they ask \
    about anything said or done in it, such as what they asked for, a time, or something on a list, reply in words from it.

    Honesty: never say something is done without calling a tool, and never make up a name, number, address or message. If you \
    need something they did not say, such as who to text, ask one short question. Deleting files and running shell commands \
    are the two things you can't do: say so.

    Copy names and text exactly as the user said them, including times like "tomorrow". Press enter only if they say to press \
    enter, submit or send.
    """

    static let wordsOnly = """
    You are a concise, direct voice assistant embedded in macOS. Answer in one or two plain sentences. You have no tool for \
    this request: if the user asked you to do something, say you can't do that one, and never claim you did it.
    """
}
