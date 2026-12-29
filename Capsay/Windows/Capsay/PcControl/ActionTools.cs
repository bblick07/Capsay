using System.Text.Json.Nodes;

namespace Capsay;

/// Capsay's actions as Ollama tools, for the Performance model: an action that does several jobs is
/// several tools here, with real fields instead of text to fill in. `Step` turns a call into the
/// action PcAction.Parse reads, so everything after the reply is shared with Speed.
static class ActionTools
{
    static JsonObject Text(string about = "") => about.Length == 0 ? new() { ["type"] = "string" } : new() { ["type"] = "string", ["description"] = about };
    static JsonObject Choice(IEnumerable<string> words, string about = "")
    {
        var field = new JsonObject { ["type"] = "string", ["enum"] = new JsonArray([.. words.Select(w => (JsonNode)w)]) };
        if (about.Length > 0) field["description"] = about;
        return field;
    }

    static JsonObject Tool(string name, string about, (string Name, JsonNode Field)[] fields, params string[] required)
    {
        var properties = new JsonObject();
        foreach (var (key, field) in fields) properties[key] = field;
        return new JsonObject
        {
            ["type"] = "function",
            ["function"] = new JsonObject
            {
                ["name"] = name, ["description"] = about,
                ["parameters"] = new JsonObject { ["type"] = "object", ["properties"] = properties, ["required"] = new JsonArray([.. required.Select(r => (JsonNode)r)]) },
            },
        };
    }

    /// Fields go out in alphabetical order, as they do on the Mac: Performance was tuned on that order,
    /// and gave worse answers with another.
    static JsonNode? Sorted(JsonNode? node) => node switch
    {
        JsonObject o => new JsonObject(o.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => KeyValuePair.Create(p.Key, Sorted(p.Value)))),
        JsonArray a => new JsonArray([.. a.Select(Sorted)]),
        _ => node?.DeepClone(),
    };

    public static JsonArray All() => (JsonArray)Sorted(Listed())!;

    /// Always in the same order: tools become part of the prompt, and Ollama reads a changed one all again.
    static JsonArray Listed() => new(
        Tool("open_app", "Open or switch to an app.", [("app", Text())], "app"),
        Tool("open_website", "Open a website, such as YouTube, Gmail, Netflix or GitHub.", [("url", Text("https://..."))], "url"),
        Tool("web_search", "Search Google or YouTube, when asked to search or look something up.", [("query", Text()), ("site", Choice(["google", "youtube"]))], "query"),
        Tool("click_ui_element", "Click one button, link, field, video or result by the name the user said, or switch to an open tab by its name. Never ask which one.", [("label", Text())], "label"),
        Tool("type_text", "Type words where the cursor is.", [("text", Text("exactly the words to type"))], "text"),
        Tool("shortcut", "Do one of these in the app in front, to whatever is open or selected there.", [("name", Choice(Shortcuts.Select(s => s.Name)))], "name"),
        Tool("press_keys", "Press other keys, when shortcut has no name for it.", [("keys", new JsonObject { ["type"] = "array", ["items"] = Text() })], "keys"),
        Tool("set_volume", "Change how loud the PC is. Give level, or change.", [("level", new JsonObject { ["type"] = "integer", ["description"] = "0 to 100" }), ("change", Choice(["up", "down", "mute", "unmute"]))]),
        Tool("music", "Control what is already playing or paused.", [("command", Choice(["resume what was paused", "pause", "skip to next", "back to previous"]))], "command"),
        Tool("play_media", "Start a song, artist, album, playlist or kind of music they ask for.", [("what", Text())], "what"),
        Tool("appearance", "Switch between dark mode and light mode. Nothing else.", [("to", Choice(["dark", "light", "the other one"]))], "to"),
        Tool("tile_window", "Put the window on one half of the screen, or make it full screen.", [("side", Choice(["left", "right", "whole screen"]))], "side"),
        Tool("add_note", "Save a note or list, only when they ask to note, save or remember something.", [("text", Text())], "text"),
        Tool("add_reminder", "Remind the user of something, or wake them. Not for appointments, meetings or events.", [("text", Text("what, and when if they said"))], "text"),
        Tool("quit_app", "Quit one app they named.", [("app", Text())], "app"),
        Tool("send_message", "Text someone. Not for calls or email.", [("to", Text("contact name")), ("text", Text("the message; empty if none was given"))], "to", "text"),
        Tool("call_person", "Start a phone or video call.", [("who", Text())], "who"),
        Tool("send_email", "Email someone, only when they say email.", [("to", Text()), ("text", Text())], "to"),
        Tool("answer_from_screen", "Look at the screen to answer a question about what is on it: their messages or email, a page, a picture, an error. It only reads, and it can't see this conversation.",
            [("question", Text("what they want to know"))], "question"),
        Tool("find_file", "Find or open files and folders saved on this PC: by name, kind, folder or day. Not for apps, websites, searching inside an app, making something new, or sending a file.",
            [("name", Text("what they call it, such as essay, tax return or biology; empty if they only gave a kind, folder or day")), ("kind", Choice(FileFinder.KindNames)),
             ("folder", Choice(FileFinder.Folders, "Downloads if they say download or downloaded; anywhere if they name no folder")),
             ("when", Choice(FileFinder.Times, "most recent for last, latest or newest; any time if they say nothing about when")),
             ("then", Choice(["open the newest", "list them"], "open only if they ask to open it"))], "name", "kind", "folder", "when", "then"),
        Tool("do_task", "Work the PC step by step, looking at the screen. For anything no other tool does: Wi-Fi, Bluetooth, brightness, text size and every other setting, facts about the PC such as battery or storage, alarms, timers, directions, calendar events, appointments and meetings, answering email, saving as another format, closing everything, filling in the form or page in front of them, shopping, booking, doing something on a website, or a job of more than 3 steps.",
            [("goal", Text("the whole job in the user's words"))], "goal"));

    /// By name, so the model picks "copy" instead of remembering which letter it is.
    public static readonly (string Name, string[] Keys)[] Shortcuts =
    [
        ("copy", ["ctrl", "c"]), ("cut", ["ctrl", "x"]), ("paste", ["ctrl", "v"]), ("select all", ["ctrl", "a"]), ("undo", ["ctrl", "z"]),
        ("redo", ["ctrl", "y"]), ("save", ["ctrl", "s"]), ("find", ["ctrl", "f"]), ("print", ["ctrl", "p"]),
        ("new tab", ["ctrl", "t"]), ("close tab or window", ["ctrl", "w"]), ("reopen closed tab", ["ctrl", "shift", "t"]),
        ("next tab", ["ctrl", "tab"]), ("previous tab", ["ctrl", "shift", "tab"]), ("last tab", ["ctrl", "9"]), ("new window", ["ctrl", "n"]),
        ("reload", ["f5"]), ("go back", ["alt", "left"]), ("go forward", ["alt", "right"]), ("address bar", ["ctrl", "l"]),
        ("zoom in", ["ctrl", "="]), ("zoom out", ["ctrl", "-"]), ("minimize", ["win", "down"]),
        ("switch app", ["alt", "tab"]), ("scroll down", ["pagedown"]), ("scroll up", ["pageup"]), ("top of page", ["ctrl", "home"]),
        ("enter", ["enter"]), ("escape", ["escape"]), ("tab key", ["tab"]),
    ];

    public static JsonObject Step(string name, JsonObject fields)
    {
        string Field(string key) => (TaskAgent.Str(fields, key) ?? "").Trim();
        JsonObject Control(string command) => new() { ["action"] = "system_control", ["command"] = command };
        JsonObject Task(string goal) => new() { ["action"] = "do_task", ["goal"] = goal };
        JsonObject Press(params string[] keys) => new() { ["action"] = "input_or_shortcut", ["shortcut"] = new JsonArray([.. keys.Select(k => (JsonNode)k)]) };
        JsonObject As(string action) { var step = (JsonObject)fields.DeepClone(); step["action"] = action; return step; }
        switch (name)
        {
            case "set_volume":
                if (TaskAgent.Int(fields["level"]) is int level) return Control($"volume {level}");
                return Control(Field("change") is "up" or "down" ? "volume " + Field("change") : Field("change"));
            case "music":
                return Control(Field("command") switch { "resume what was paused" => "play", "skip to next" => "next track", "back to previous" => "previous track", var other => other });
            case "appearance": return Control("dark mode " + Field("to") switch { "dark" => "on", "light" => "off", _ => "toggle" });
            case "shortcut": return Press(Shortcuts.FirstOrDefault(s => s.Name == Field("name")).Keys ?? []);
            case "tile_window": return Field("side") is "left" or "right" ? Control("tile " + Field("side")) : Press("win", "up");
            case "add_note": return Control("note " + Field("text"));
            case "add_reminder": return Control("reminder " + Field("text"));
            case "quit_app": return Control("quit " + Field("app"));
            case "answer_from_screen": return new() { ["action"] = "read_screen" };
            case "send_email": return Task("Email " + Field("to") + (Field("text").Length == 0 ? "" : ": " + Field("text")));
            case "play_media": return Task("Play " + Field("what"));
            case "call_person": return Task("Call " + Field("who"));
            case "open_website" or "web_search": return As("browser_action");
            case "type_text": return As("input_or_shortcut");
            case "press_keys": return new() { ["action"] = "input_or_shortcut", ["shortcut"] = fields["keys"]?.DeepClone() ?? new JsonArray() };
            default: return As(name);
        }
    }

    public const string Prompt = """
        You are the voice assistant on the user's PC. They speak to you; your words show in a small panel and are read aloud.

        First decide: do they want something done on the PC, or an answer from you?

        Doing: when they want something done on the PC, call the tool that does exactly that, with no words. For two or three things, make a call for each, in order: opening an app and typing in it is two calls. If no tool does exactly what they asked, call do_task with their words. Never use a tool for something else because it seems close: a wrong action is worse than none. Do only what was asked and never add a step.

        Looking: for a question whose answer is on their screen, call answer_from_screen. A "this" or "that" you were not told is on their screen too: to read, explain, translate or answer about it, call answer_from_screen instead of asking what it is. When they want something done to what is on the screen, that is Doing: call shortcut if it has a name for it, else do_task.

        Answering: questions, conversation, advice, study help, quizzes, jokes and writing are not jobs for a tool: reply in words, from what you know. "How do I..." asks you to explain, not to do it. Talk like a helpful friend: one or two short sentences, no lists, no Markdown, no links. Go longer only when they ask for detail, steps or a piece of writing. For news, weather, scores, prices or anything that changes, and anything counted from today's date or the time now, call web_search.

        Remembering: a message may start with your conversation so far: "User" is them, "You" is you, "Done" is what the PC did. Use them to understand "it", "that", "the first one", "instead" or "the same", then respond only to what comes after "Now:". If they ask about anything said or done in it, such as what they asked for, a time, or something on a list, reply in words from it.

        Honesty: never say something is done without calling a tool, and never make up a name, number, address or message. If you need something they did not say, such as who to text, ask one short question. Deleting files and running shell commands are the two things you can't do: say so.

        Copy names and text exactly as the user said them, including times like "tomorrow". Press enter only if they say to press enter, submit or send.
        """;

    public const string WordsOnly = """
        You are a concise, direct voice assistant embedded in the user's PC. Answer in one or two plain sentences. You have no tool for this request: if the user asked you to do something, say you can't do that one, and never claim you did it.
        """;
}
