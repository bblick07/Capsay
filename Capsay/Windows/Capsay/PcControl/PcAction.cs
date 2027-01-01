using System.Text.Json;
using System.Text.RegularExpressions;

namespace Capsay;

/// One validated step. Anything the model says that does not fit exactly is rejected, never guessed at.
abstract record PcAction
{
    public sealed record OpenApp(string Name) : PcAction;
    public sealed record Browse(Uri Url, string Label) : PcAction;
    public sealed record Click(string Label) : PcAction;
    public sealed record TypeText(string Text) : PcAction;
    public sealed record Press(Shortcut Shortcut) : PcAction;
    public sealed record System(SystemCommand Command) : PcAction;
    /// Always confirmed before it is sent.
    public sealed record Message(string To, string Text) : PcAction;

    public const int MaxSteps = 3;

    /// True as soon as a reply can only be JSON, so it is not shown as text while streaming.
    public static bool LooksLikeJson(string reply)
    {
        var first = reply.FirstOrDefault(c => !char.IsWhiteSpace(c));
        return first != default && "{[`".Contains(first);
    }

    public static List<PcAction> Parse(string reply)
    {
        var text = reply.Trim();
        if (text.StartsWith("```")) text = Regex.Replace(text, @"^```[a-zA-Z]*\s*|\s*```$", "");
        static JsonElement? Decode(string s) { try { return JsonDocument.Parse(s).RootElement; } catch { return null; } }
        // The model sometimes lists objects without the surrounding brackets.
        var joined = "[" + Regex.Replace(text, @"\}\s*,?\s*\{\s*""action""", @"},{""action""") + "]";
        var root = Decode(text) ?? Decode(joined) ?? throw new SayException("I couldn't turn that into an action.");
        List<JsonElement> objects = root.ValueKind switch
        {
            JsonValueKind.Object => [root],
            JsonValueKind.Array when root.EnumerateArray().All(e => e.ValueKind == JsonValueKind.Object) => [.. root.EnumerateArray()],
            _ => throw new SayException("I couldn't turn that into an action."),
        };
        var actions = objects.SelectMany(One).ToList();
        if (actions.Count == 0) throw new SayException("I couldn't turn that into an action.");
        if (objects.Count > MaxSteps) throw new SayException("That takes more than 3 steps. Try it in parts.");
        return actions;
    }

    static List<PcAction> One(JsonElement o)
    {
        string? Str(string key)
        {
            if (!o.TryGetProperty(key, out var v) || v.ValueKind != JsonValueKind.String) return null;
            var s = v.GetString()!.Trim();
            return s.Length == 0 ? null : s;
        }
        var action = Str("action");
        switch (action)
        {
            case "open_app":
                var app = Str("app");
                if (app == null || app.Length > 80 || app.Contains('/') || app.Contains('\\')) throw new SayException("Which app?");
                return [new OpenApp(app)];
            case "browser_action":
                return [Browsing(Str("url"), Str("query"), Str("site"))];
            case "click_ui_element":
                var label = Str("label");
                if (label == null || label.Length > 120) throw new SayException("Click what?");
                return [new Click(Unquote(label))];
            case "input_or_shortcut":
                var steps = new List<PcAction>();
                if (o.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String && t.GetString() is { Length: > 0 } raw)
                {
                    var enter = raw.EndsWith('\n');
                    raw = raw.TrimEnd('\n');
                    raw = new string(raw.Where(c => c == '\n' || (c >= 32 && c != 127)).ToArray());
                    if (raw.Length > 1000) throw new SayException("That's too much text to type.");
                    if (raw.Length > 0) steps.Add(new TypeText(Unquote(raw)));
                    if (enter) steps.Add(new Press(Shortcut.Parse(["enter"])!));
                }
                if (o.TryGetProperty("shortcut", out var s) && s.ValueKind == JsonValueKind.Array && s.GetArrayLength() > 0)
                {
                    var keys = s.EnumerateArray().Select(k => k.ValueKind == JsonValueKind.String ? k.GetString()! : "").ToArray();
                    steps.Add(new Press(Shortcut.Parse(keys) ?? throw new SayException($"I can't do \"{string.Join(" + ", keys)}\".")));
                }
                if (steps.Count == 0) throw new SayException("Type what?");
                return steps;
            case "send_message":
                var to = Str("to");
                if (to == null || to.Length > 60) throw new SayException("Text who?");
                var message = UnquoteMessage(Str("text") ?? "");
                if (message.Length > 500) throw new SayException("That message is too long.");
                return [new Message(to, message)];
            case "system_control":
                var command = Str("command") ?? throw new SayException("Which setting?");
                // The model asks for these as settings; they are key presses.
                var arrow = command.ToLowerInvariant() switch { "back" or "go back" => "left", "forward" or "go forward" => "right", _ => null };
                if (arrow != null && Shortcut.Parse(["alt", arrow]) is { } step) return [new Press(step)];
                // The model writes "open downloads" as a setting.
                if (command.StartsWith("open ", StringComparison.OrdinalIgnoreCase)) return [new OpenApp(command[5..])];
                return [new System(SystemCommand.Parse(command) ?? throw new SayException($"I can't do \"{command}\"."))];
            default:
                throw new SayException($"I can't do \"{action ?? "that"}\".");
        }
    }

    /// Web pages only: no file:, javascript:, or app links.
    public static PcAction Browsing(string? url, string? query, string? site)
    {
        if (query != null)
        {
            query = Unquote(query);
            var youtube = site?.ToLowerInvariant() == "youtube" || (url?.ToLowerInvariant().Contains("youtube.") ?? false);
            var address = youtube
                ? "https://www.youtube.com/results?search_query=" + Uri.EscapeDataString(query)
                : "https://www.google.com/search?q=" + Uri.EscapeDataString(query);
            return new Browse(new Uri(address), $"{(youtube ? "YouTube" : "Google")} search for \"{query}\"");
        }
        if (url == null) throw new SayException("Which page?");
        var text = url;
        if (text.Contains(' ') || !text.Contains('.')) return Browsing(null, text, null);
        if (!text.Contains("://"))
        {
            if (Regex.IsMatch(text, @"^[A-Za-z][A-Za-z0-9+.\-]*:(?!\d)")) throw new SayException("I only open web pages.");
            text = "https://" + text;
        }
        if (!Uri.TryCreate(text, UriKind.Absolute, out var parsed) || (parsed.Scheme != "http" && parsed.Scheme != "https")
            || parsed.Host.Length == 0 || parsed.UserInfo.Length > 0) throw new SayException("I only open web pages.");
        return new Browse(parsed, Regex.Replace(parsed.Host, @"^www\.", ""));
    }

    /// Cleanup puts quotation marks around dictated phrases: type, "Buy milk."
    public static string Unquote(string text)
    {
        foreach (var (open, close) in new[] { ('"', '"'), ('“', '”') })
        {
            if (text.Length > 2 && text[0] == open && text[^1] == close)
            {
                var inner = text[1..^1];
                if (!inner.Contains(open) && !inner.Contains(close))
                    return inner.EndsWith('.') && !inner.EndsWith("..") ? inner[..^1] : inner;
            }
        }
        return text;
    }

    static string UnquoteMessage(string text) =>
        Unquote(string.Join(' ', Regex.Split(text, @"[\x00-\x1F]+").Where(p => p.Length > 0)));

    /// Words that answer this step's confirmation, besides a plain yes or no.
    public SpokenAnswer.Topic TopicFor(string frontApp) => this switch
    {
        System { Command: SystemCommand.Quit q } => new(["quit", "close"], q.App),
        Press p when p.Shortcut.Key == "f4" && p.Shortcut.Modifiers.SetEquals(["alt"]) => new(["quit", "close", "press"], frontApp),
        Press => new(["press"], ""),
        Message m => new(["send", "text"], m.To),
        Click c => new(["click", "press", "tap"], c.Label),
        TypeText => new(["type"], ""),
        _ => new([], ""),
    };

    /// Plain "click X" and "type X" need no model: instant, and never reinterpreted.
    public static PcAction? Direct(string utterance)
    {
        var text = Regex.Replace(utterance.Trim(), @"[.!]+$", "");
        // Anything that sounds like a second step goes to the model.
        if (Regex.IsMatch(text, @"(,|;|\b(and|then)\b)\s*(then\s+)?(press|hit|click|tap|open|type|write|submit|send|go|search|close|select)\b", RegexOptions.IgnoreCase)) return null;
        if (Regex.IsMatch(text, @"^(?:click|tap|select|focus|go to)\s+(?:on\s+)?(?:the\s+)?(?:address|url) bar$", RegexOptions.IgnoreCase))
            return new Press(Shortcut.Parse(["ctrl", "l"])!);
        if (Text.Capture(text, @"^(?:please\s+)?(?:click|tap|play|open|watch|select|choose|go to)(?:\s+on)?\s+(?:the\s+)?((?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|top|last|1st|2nd|3rd|4th|5th)\s+(?:\w+\s+)?(?:video|result|link|article|post|short|story)|video number \w+|result number \w+)$") is string item)
            return new Click(item);
        if (Text.Capture(text, @"^(?:please\s+)?(?:click|tap|select|focus|go to|use)(?:\s+on)?\s+(?:the\s+)?((?:\w+\s+){0,2}search (?:bar|box|field))$") is string box)
            return new Click(box);
        if (Text.Capture(text, @"^(?:please\s+)?(?:click|tap)(?:\s+on)?\s+(?:the\s+)?(.{1,80}?)$") is string label
            && !new[] { "here", "there", "it", "that", "this" }.Contains(label.ToLowerInvariant())) return new Click(label);
        if (Text.Capture(text, @"^(?:please\s+)?type(?:\s+in|\s+out)?[:,]?\s+(.{1,500})$") is string words) return new TypeText(Unquote(words));
        return null;
    }
}

/// A key with modifiers. "cmd" from the model means Ctrl on Windows, and the Mac habits it
/// knows (Cmd-Tab, Cmd-Q, Cmd-[) become their Windows equivalents.
sealed record Shortcut
{
    public HashSet<string> Modifiers { get; }
    public string Key { get; }

    public Shortcut(IEnumerable<string> modifiers, string key) { Modifiers = [.. modifiers]; Key = key; }

    public static readonly HashSet<string> NamedKeys = ["enter", "escape", "tab", "space", "backspace", "delete", "up", "down", "left", "right", "pageup", "pagedown", "home", "end", "f4", "f5", "f11"];

    public static Shortcut? Parse(IEnumerable<string> keys)
    {
        var modifiers = new HashSet<string>();
        bool command = false;
        string? key = null;
        foreach (var raw in keys)
        {
            var k = raw.ToLowerInvariant().Trim();
            switch (k)
            {
                case "cmd" or "command" or "meta": command = true; break;
                case "ctrl" or "control": modifiers.Add("ctrl"); break;
                case "shift": modifiers.Add("shift"); break;
                case "opt" or "option" or "alt": modifiers.Add("alt"); break;
                case "win" or "windows" or "super": modifiers.Add("win"); break;
                default:
                    if (key != null) return null;
                    key = k switch
                    {
                        "return" => "enter", "esc" => "escape", "del" => "delete", "arrowup" => "up", "arrowdown" => "down",
                        "arrowleft" => "left", "arrowright" => "right", "page up" => "pageup", "page down" => "pagedown",
                        "pgup" => "pageup", "pgdn" => "pagedown", _ => k,
                    };
                    break;
            }
        }
        if (key == null || !(NamedKeys.Contains(key) || (key.Length == 1 && key[0] < 128))) return null;
        if (command)
        {
            // Mac habits, translated.
            switch (key)
            {
                case "tab": modifiers.Add("alt"); return new Shortcut(modifiers, "tab");
                case "q": modifiers.Add("alt"); return new Shortcut(modifiers, "f4");
                case "[": modifiers.Add("alt"); return new Shortcut(modifiers, "left");
                case "]": modifiers.Add("alt"); return new Shortcut(modifiers, "right");
                case "up": modifiers.Add("ctrl"); return new Shortcut(modifiers, "home");
                case "down": modifiers.Add("ctrl"); return new Shortcut(modifiers, "end");
                case "backspace" or "delete" when !modifiers.Contains("shift"): return new Shortcut(modifiers, "delete");
                default: modifiers.Add("ctrl"); break;
            }
        }
        return new Shortcut(modifiers, key);
    }

    public string Label
    {
        get
        {
            var order = new[] { ("ctrl", "Ctrl"), ("alt", "Alt"), ("shift", "Shift"), ("win", "Windows") };
            var parts = order.Where(o => Modifiers.Contains(o.Item1)).Select(o => o.Item2).ToList();
            parts.Add(Key.Length == 1 ? Key.ToUpperInvariant() : Key switch
            {
                "pageup" => "Page Up", "pagedown" => "Page Down", "f4" => "F4", "f5" => "F5", "f11" => "F11",
                _ => char.ToUpperInvariant(Key[0]) + Key[1..],
            });
            return string.Join("+", parts);
        }
    }

    public string Canonical => string.Join("+", new[] { "ctrl", "alt", "shift", "win" }.Where(Modifiers.Contains).Append(Key));

    public bool Equals(Shortcut? other) => other != null && Key == other.Key && Modifiers.SetEquals(other.Modifiers);
    public override int GetHashCode() => HashCode.Combine(Key, Modifiers.Count);
}

abstract record SystemCommand
{
    public sealed record Volume(int Value) : SystemCommand;
    public sealed record VolumeStep(int By) : SystemCommand;
    public sealed record Mute(bool On) : SystemCommand;
    public sealed record DarkMode(bool? On) : SystemCommand;
    public sealed record Play : SystemCommand;
    public sealed record Pause : SystemCommand;
    public sealed record Next : SystemCommand;
    public sealed record Previous : SystemCommand;
    public sealed record PlayVideo : SystemCommand;
    public sealed record PauseVideo : SystemCommand;
    public sealed record TileLeft : SystemCommand;
    public sealed record TileRight : SystemCommand;
    public sealed record Note(string Text) : SystemCommand;
    public sealed record Reminder(string Text) : SystemCommand;
    public sealed record Quit(string App) : SystemCommand;

    public static SystemCommand? Parse(string raw)
    {
        var text = raw.Trim();
        var lower = text.ToLowerInvariant();
        string? Rest(string word)
        {
            if (!lower.StartsWith(word + " ") && !lower.StartsWith(word + ":")) return null;
            var value = text[(word.Length + 1)..].Trim(' ', ':', '<', '>');
            return value.Length == 0 || value.Length > 500 ? null : value;
        }
        switch (lower)
        {
            case "volume up": return new VolumeStep(12);
            case "volume down": return new VolumeStep(-12);
            case "mute": return new Mute(true);
            case "unmute": return new Mute(false);
            case "dark mode on": return new DarkMode(true);
            case "dark mode off" or "light mode" or "light mode on": return new DarkMode(false);
            case "dark mode toggle" or "toggle dark mode": return new DarkMode(null);
            case "play" or "resume" or "unpause": return new Play();
            case "pause" or "stop": return new Pause();
            case "play video" or "resume video" or "unpause video": return new PlayVideo();
            case "pause video" or "stop video": return new PauseVideo();
            case "next track" or "next": return new Next();
            case "previous track" or "previous": return new Previous();
            case "tile left": return new TileLeft();
            case "tile right": return new TileRight();
        }
        if (Rest("volume") is string v && int.TryParse(v.Replace("%", ""), out var n) && n is >= 0 and <= 100) return new Volume(n);
        if (Rest("note") is string note) return new Note(note);
        if (Rest("reminder") is string reminder) return new Reminder(reminder);
        if (Rest("quit") is string quit) return new Quit(quit);
        return null;
    }
}
