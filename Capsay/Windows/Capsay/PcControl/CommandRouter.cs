using System.Text.RegularExpressions;

namespace Capsay;

/// Decides, from the words alone, whether something is a request to do something on the PC.
///
/// It leans towards yes. Calling a question a command only means the larger model answers it;
/// calling a command a question would send it to a model that cannot act but says it did.
static class CommandRouter
{
    const string Lead = @"^(?:(?:ok|okay|hey|now|so|and|then|please|alright|just|also|um|uh|actually|capsay)[,.]?\s+)*";
    const string Filler = @"(?:(?:please|maybe|just|possibly|kindly|quickly|also|now|perhaps|then)\s+)*";
    const string Ask = @"(?:(?:can|could|would|will)\s+you\s+|i\s+(?:want|need)\s+(?:you\s+)?to\s+|i(?:'d|\s+would)\s+like\s+(?:you\s+)?to\s+|go\s+ahead\s+and\s+|let's\s+|try\s+to\s+)?";
    static readonly string[] Verbs =
    [
        "open", "launch", "start", "run", "fire up", "bring up", "pull up", "load", "switch", "go", "take me", "navigate", "visit", "quit", "close", "exit", "kill",
        "click", "tap", "press", "hit", "select", "choose", "check", "uncheck", "tick", "type", "write", "enter", "fill", "insert", "paste", "copy", "cut", "undo", "redo", "save",
        "search", "google", "look up", "find", "play", "pause", "unpause", "resume", "stop", "shuffle", "skip", "next", "previous", "mute", "unmute", "silence",
        "volume", "turn", "set", "make", "raise", "lower", "increase", "decrease", "quieter", "louder", "dim", "dark mode", "light mode", "toggle", "enable", "disable",
        "put", "move", "snap", "tile", "resize", "minimize", "maximize", "hide", "scroll", "refresh", "reload", "reopen", "new tab", "new window", "back", "forward",
        "text", "message", "send", "reply", "call", "email", "tell", "ask", "let", "remind", "reminder", "note", "take", "add", "create", "schedule",
        "delete", "remove", "empty", "clear", "trash", "download", "upload", "share", "submit", "log", "sign", "focus", "screenshot", "use", "do it", "do that", "try again", "again",
    ];
    /// Starts like a command but is talk: "tell me a joke", "write a poem", "find the area of a circle".
    static readonly string[] Talk =
    [
        @"^(?:tell|give|teach|show|ask)\s+me\b", @"^(?:let\s+me|let's\s+(?:talk|discuss|say|chat))\b",
        @"^(?:write|make|create|give)\s+(?:me\s+)?(?:up\s+)?(?:a|an|some|the|another|two|three)\s+(?:\w+\s+){0,3}(?:poem|joke|story|haiku|song|limerick|essay|list|summary|sentence|paragraph|function|script|code|program|email|letter|riddle|rhyme|recipe|plan)\b",
        @"^(?:find|set)\s+(?:the\s+)?(?:area|sum|value|derivative|square root|average|difference)\b",
    ];
    const string Speaking = @"^(?:explain|describe|summari[sz]e|translate|help|define|list|name|compare|recommend|suggest|give|tell|teach|answer|repeat|say|spell|clarify|elaborate|think|believe|imagine|guess|know|understand|hear|see|remember|talk|speak|recite|count|calculate|convert|solve|compute|be|explain|rephrase|paraphrase|simplify|proofread|brainstorm|come up with|walk me)\b";
    /// About something Capsay did, which only the action model's history knows.
    const string About = @"^(?:did|have|were|are)\s+(?:you|it|that)\s+(?:do|done|doing|send|sent|open|opened|finish|finished|work|type|typed|click|clicked|quit|able)\b|^(?:did|has)\s+(?:it|that)\s+(?:work|go|send)";
    static readonly string VerbPattern = "^(?:" + string.Join("|", Verbs.Select(Regex.Escape)) + @")\b";

    static string Clean(string utterance) => utterance.ToLowerInvariant().Replace("’", "'").Trim();

    /// "Did you do it?" - answered from the record, never by a model.
    public static bool AsksWhatHappened(string utterance) => Regex.IsMatch(Clean(utterance), About);

    public static bool IsCommand(string utterance)
    {
        var text = Clean(utterance);
        if (text.Length == 0) return false;
        if (Regex.IsMatch(text, About)) return true;
        var body = Regex.Replace(text, Lead + Ask + Filler, "");
        if (Talk.Any(p => Regex.IsMatch(body, p))) return false;
        // "Could you ..." is a request to act unless what follows is plainly talking.
        if (Regex.IsMatch(text, Lead + @"(?:can|could|would|will)\s+you\b") && !Regex.IsMatch(body, Speaking)) return true;
        return Regex.IsMatch(body, VerbPattern);
    }

    /// Asks to send something other than words, which has no tool.
    public static bool SendsFile(string utterance)
    {
        var lower = utterance.ToLowerInvariant();
        return Regex.IsMatch(lower, @"\b(?:send|text|message|share|email|forward)\b.*\b(?:screenshots?|photos?|pictures?|pics?|images?|files?|videos?|documents?|pdfs?|attachments?)\b")
            && !Regex.IsMatch(lower, @"^\W*(?:what|how|why|when|who|where|is|are|do|does)\b|\b(?:saying|says|that says)\b");
    }
}

/// Everyday one-step commands that need no model: instant, and exactly what was said.
static class QuickCommand
{
    static readonly Dictionary<string, SystemCommand> Phrases = new()
    {
        ["mute"] = new SystemCommand.Mute(true), ["mute my pc"] = new SystemCommand.Mute(true), ["mute my computer"] = new SystemCommand.Mute(true),
        ["mute the sound"] = new SystemCommand.Mute(true), ["unmute"] = new SystemCommand.Mute(false), ["unmute my pc"] = new SystemCommand.Mute(false),
        ["unmute my computer"] = new SystemCommand.Mute(false),
        ["volume up"] = new SystemCommand.VolumeStep(12), ["turn it up"] = new SystemCommand.VolumeStep(12), ["volume down"] = new SystemCommand.VolumeStep(-12),
        ["turn it down"] = new SystemCommand.VolumeStep(-12), ["turn the volume up"] = new SystemCommand.VolumeStep(12), ["turn the volume down"] = new SystemCommand.VolumeStep(-12),
        ["pause"] = new SystemCommand.Pause(), ["unpause"] = new SystemCommand.Play(), ["unpause the music"] = new SystemCommand.Play(), ["unpause it"] = new SystemCommand.Play(),
        ["resume"] = new SystemCommand.Play(), ["pause it"] = new SystemCommand.Pause(),
        ["pause the video"] = new SystemCommand.PauseVideo(), ["pause video"] = new SystemCommand.PauseVideo(), ["stop the video"] = new SystemCommand.PauseVideo(),
        ["unpause the video"] = new SystemCommand.PlayVideo(), ["unpause video"] = new SystemCommand.PlayVideo(), ["resume the video"] = new SystemCommand.PlayVideo(),
        ["resume video"] = new SystemCommand.PlayVideo(), ["play the video"] = new SystemCommand.PlayVideo(), ["play video"] = new SystemCommand.PlayVideo(),
        ["continue the video"] = new SystemCommand.PlayVideo(),
        ["pause the music"] = new SystemCommand.Pause(), ["pause music"] = new SystemCommand.Pause(), ["play music"] = new SystemCommand.Play(), ["resume the music"] = new SystemCommand.Play(),
        ["skip"] = new SystemCommand.Next(), ["skip this song"] = new SystemCommand.Next(), ["skip the song"] = new SystemCommand.Next(), ["next song"] = new SystemCommand.Next(),
        ["next track"] = new SystemCommand.Next(), ["previous song"] = new SystemCommand.Previous(), ["previous track"] = new SystemCommand.Previous(),
        ["dark mode"] = new SystemCommand.DarkMode(true), ["turn on dark mode"] = new SystemCommand.DarkMode(true), ["dark mode on"] = new SystemCommand.DarkMode(true),
        ["turn off dark mode"] = new SystemCommand.DarkMode(false), ["light mode"] = new SystemCommand.DarkMode(false), ["switch to light mode"] = new SystemCommand.DarkMode(false),
        ["switch to dark mode"] = new SystemCommand.DarkMode(true), ["tile left"] = new SystemCommand.TileLeft(), ["tile right"] = new SystemCommand.TileRight(),
        ["put this on the left"] = new SystemCommand.TileLeft(), ["put this on the right"] = new SystemCommand.TileRight(),
        ["put this window on the left"] = new SystemCommand.TileLeft(), ["put this window on the right"] = new SystemCommand.TileRight(),
        ["snap left"] = new SystemCommand.TileLeft(), ["snap right"] = new SystemCommand.TileRight(),
    };

    static readonly Dictionary<string, string[]> Keys = new()
    {
        ["new tab"] = ["ctrl", "t"], ["open a new tab"] = ["ctrl", "t"], ["open new tab"] = ["ctrl", "t"], ["close this tab"] = ["ctrl", "w"], ["close this down"] = ["ctrl", "w"], ["close it down"] = ["ctrl", "w"], ["close down"] = ["ctrl", "w"],
        ["close the tab"] = ["ctrl", "w"], ["close tab"] = ["ctrl", "w"], ["reopen the last tab"] = ["ctrl", "shift", "t"], ["reopen that tab"] = ["ctrl", "shift", "t"],
        ["new window"] = ["ctrl", "n"], ["open a new window"] = ["ctrl", "n"], ["press escape"] = ["escape"], ["press enter"] = ["enter"], ["hit enter"] = ["enter"],
        ["press return"] = ["enter"], ["refresh"] = ["f5"], ["refresh the page"] = ["f5"], ["reload the page"] = ["f5"], ["undo"] = ["ctrl", "z"],
        ["undo that"] = ["ctrl", "z"], ["copy this"] = ["ctrl", "c"], ["copy that"] = ["ctrl", "c"], ["paste"] = ["ctrl", "v"], ["paste it"] = ["ctrl", "v"],
        ["save"] = ["ctrl", "s"], ["save this"] = ["ctrl", "s"], ["scroll down"] = ["pagedown"], ["scroll up"] = ["pageup"], ["next tab"] = ["ctrl", "tab"],
        ["go back"] = ["alt", "left"], ["show the desktop"] = ["win", "d"], ["show desktop"] = ["win", "d"],
    };

    public static PcAction? Parse(string utterance, Func<string, bool> appExists)
    {
        // "Go back", "hit the back arrow on the top left": the browser's (and Explorer's) own shortcut.
        if (Regex.IsMatch(utterance.Trim().ToLowerInvariant(), @"^(?:(?:yes|yeah|no|ok|okay|like|just|please|now|and|can you|could you)[, ]+)*(?:go back(?: (?:a|one) page)?|(?:hit|click|press|tap) (?:the )?back (?:arrow|button)|(?:hit|press) back)(?:[,.]? (?:the arrow )?(?:at|on|in) (?:the |my )?(?:top left(?: corner)?|screen|browser|top))?[.!]?$") && Shortcut.Parse(["alt", "left"]) is { } back) return new PcAction.Press(back);
        if (Regex.IsMatch(utterance.Trim().ToLowerInvariant(), @"^(?:(?:yes|yeah|no|ok|okay|like|just|please|now|and|can you|could you)[, ]+)*(?:go forward(?: (?:a|one) page)?|(?:hit|click|press|tap) (?:the )?forward (?:arrow|button)|(?:hit|press) forward)(?:[,.]? (?:the arrow )?(?:at|on|in) (?:the |my )?(?:top left(?: corner)?|screen|browser|top))?[.!]?$") && Shortcut.Parse(["alt", "right"]) is { } forward) return new PcAction.Press(forward);
        // "Closed tab", "close the tap": still the tab. Left to the model, it asks to quit the browser.
        if (Regex.IsMatch(utterance.Trim().ToLowerInvariant(), @"^(?:(?:ok|okay|now|please|and|can you|could you)[, ]+)*(?:close[ds]?|clothes|exit|x out(?: of)?) (?:(?:this|the|that|my) )?(?:current )?(?:tab|tap|tabs)(?: please)?[.!]?$") && Shortcut.Parse(["ctrl", "w"]) is { } close) return new PcAction.Press(close);
        if (PhraseBook.Match(utterance) is { } listed) return listed;
        if (PcAction.Direct(utterance) is { } direct) return direct;
        var text = Regex.Replace(utterance.Trim(), @"[.!]+$", "");
        text = Regex.Replace(text, @"^(?i)(?:(?:ok|okay|now|please|hey)[,]?\s+)+", "");
        text = Regex.Replace(text, @"(?i),?\s+please\??$", "");
        var asked = Regex.Match(text, @"^(?i)(?:can|could|would|will) you (?:please )?");
        if (asked.Success)
        {
            text = text[asked.Length..];
            if (text.EndsWith('?')) text = text[..^1];
        }
        var lower = text.ToLowerInvariant();
        if (Text.Capture(text, @"^(?:(?:set|turn|put)\s+)?(?:the\s+|my\s+)?volume\s+(?:up\s+|down\s+)?(?:to\s+|at\s+)?(\d{1,3})\s*(?:%|percent)?$") is string n
            && int.TryParse(n, out var value) && value <= 100) return new PcAction.System(new SystemCommand.Volume(value));
        if (Phrases.TryGetValue(lower, out var command)) return new PcAction.System(command);
        // "Pause the YouTube video", "stop YouTube", "resume this video on YouTube".
        const string Video = @"(?:(?:the|this|that|my) )?(?:youtube(?: video)?|video(?: (?:on|in) youtube)?)";
        if (Regex.IsMatch(lower, $"^(?:pause|stop) {Video}$")) return new PcAction.System(new SystemCommand.PauseVideo());
        if (Regex.IsMatch(lower, $"^(?:play|resume|unpause|continue) {Video}$")) return new PcAction.System(new SystemCommand.PlayVideo());
        if (Keys.TryGetValue(lower, out var k) && Shortcut.Parse(k) is { } shortcut) return new PcAction.Press(shortcut);
        if (Text.Capture(text, @"^(?:go to|open|visit|pull up)\s+((?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/\S*)?)$") is string host)
            try { return PcAction.Browsing(host.ToLowerInvariant(), null, null); } catch { return null; }
        if (Text.Capture(text, @"^search(?: up)?\s+(.{2,120}?)\s+on youtube$") is string onYt && !HasSecondStep(onYt))
            try { return PcAction.Browsing(null, PcAction.Unquote(onYt), "youtube"); } catch { return null; }
        if (Text.Capture(text, @"^search up\s+(.{2,120})$") is string up && !HasSecondStep(up))
            try { return PcAction.Browsing(null, PcAction.Unquote(up), "google"); } catch { return null; }
        foreach (var site in new[] { "youtube", "google" })
            if (Text.Capture(text, $@"^(?:open|go to)\s+{site}\s+and\s+(?:then\s+)?search(?:\s+up)?(?:\s+for)?\s+(.{{2,120}})$") is string found && !HasSecondStep(found))
                try { return PcAction.Browsing(null, PcAction.Unquote(found), site); } catch { return null; }
        if (Text.Capture(text, @"^search youtube for\s+(.{2,120})$") is string yt && !HasSecondStep(yt))
            try { return PcAction.Browsing(null, PcAction.Unquote(yt), "youtube"); } catch { return null; }
        // "Write down this address": what is meant is on the screen, not in the words.
        if (Text.Capture(text, @"^(?:(?:make|take|create|add|write)(?: me)? a (?:quick )?note(?:(?: saying| that says| that|:)|(?= ))|note to self[,:]?|(?:jot|write|note) down(?: that|:)?|jot(?: that|:)?)\s+(.{2,500})$") is string words
            && !Regex.IsMatch(words, @"(?i)^(?:in|on|to|for|about|called|named)\b|\b(?:this|these|those|on (?:the|my) screen)\b")) return new PcAction.System(new SystemCommand.Note(words));
        if (Text.Capture(text, @"^(?:google|search google for|search for)\s+(.{2,120})$") is string q && !HasSecondStep(q) && q.ToLowerInvariant() is not ("this" or "that" or "it" or "these" or "them"))
            try { return PcAction.Browsing(null, PcAction.Unquote(q), "google"); } catch { return null; }
        // "Open my messages with Sam": never a file or a web search. The answer says where to text.
        if (OpensChat(text) is { } chat) return chat;
        if (Text.Capture(text, @"^(?:open up|open|launch|start|switch to|go to|bring up|pull up)\s+(?:(?:the|my)\s+)?(.{2,40}?)(?:\s+app)?$") is string app && !HasSecondStep(app) && (appExists(app) || ActionExecutor.Folder(app) != null))
            return new PcAction.OpenApp(app);
        if (Text.Capture(text, @"^(?:quit|exit|close|shut down)\s+(?:out of\s+)?(.{2,40}?)(?:\s+app)?$") is string quit && !HasSecondStep(quit) && appExists(quit)
            && !Regex.IsMatch(quit, @"(?i)^(?:this|the|that)\s+(?:tab|window)$|^(?:tab|window)$"))
            return new PcAction.System(new SystemCommand.Quit(quit));
        return null;
    }

    static PcAction? OpensChat(string text)
    {
        foreach (var pattern in new[] { @"^(?i)(?:open(?: up)?|show(?: me)?|pull up|bring up|go (?:back )?to|take me to|let me see|see|view|find|switch to) (?:me )?(?:my |the |our )?(?:last |latest |recent )?(?:text |i)?(?:messages?|texts?|chats?|convo|conversation|thread|text thread|message thread) (?:with|from|to) ((?!(?:my |the )?(?:today|yesterday|last|this|that|work|class|school|group|everyone|people|him|her|them|siri|claude|capsay|chatgpt|gemini|copilot|ai)\b)[\p{L}][\p{L}'’.-]*(?: (?!(?:and|on|in|about|from|then|at|or|please|app)\b)[\p{L}][\p{L}'’.-]*){0,2})$", @"^(?i)(?:open(?: up)?|show(?: me)?|pull up|bring up|go (?:back )?to|take me to|let me see|see|view|find|switch to) (?:up )?(?!(?:my|the|our) (?:text |i)?(?:messages?|texts?|chats?|convo|conversation|thread|text thread|message thread)$)((?!(?:my |the )?(?:today|yesterday|last|this|that|work|class|school|group|everyone|people|him|her|them|siri|claude|capsay|chatgpt|gemini|copilot|ai)\b)[\p{L}][\p{L}'’.-]*(?: (?!(?:and|on|in|about|from|then|at|or|please|app)\b)[\p{L}][\p{L}'’.-]*){0,2})['’]s? (?:text |i)?(?:messages?|texts?|chats?|convo|conversation|thread|text thread|message thread)$" })
            if (Regex.Match(text, pattern) is { Success: true } m) return new PcAction.Message(m.Groups[1].Value, "");
        return null;
    }

    /// "Search X on YouTube and click the first video" (both steps) and "play a Minecraft video".
    public static List<PcAction>? Video(string utterance)
    {
        const string Ask = @"^(?i)(?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)*";
        var both = Regex.Match(utterance.Trim(), Ask + @"(?:search(?: up)?|look up)\s+(?:youtube\s+for\s+(.{2,120}?)|(?:for\s+)?(.{2,120}?)\s+on\s+youtube)[,]?\s+(?:and\s+(?:then\s+)?|then\s+)(?:click|play|open|watch|select|tap)(?:\s+on)?\s+(?:the\s+)?((?:first|second|third|fourth|fifth|top|last)\s+(?:video|one|result)|(?:a|any)\s+video)[.!?]?$");
        var play = Regex.Match(utterance.Trim(), Ask + @"(?:play|watch|put on|show)(?:\s+me)?\s+(?:a|an|some|any)\s+(?:(.{2,80}?)\s+videos?|videos?\s+(?:about|of|on)\s+(.{2,80}?))(?:\s+on\s+youtube)?(?:\s+please)?[.!?]?$");
        // "Watch Captain Sparklez Hunger Games on YouTube": that one, not just a page of results.
        var watch = Regex.Match(utterance.Trim(), Ask + @"(?:play|watch|put on)(?:\s+me)?\s+(?!(?:(?:a|the|this|that|my)\s+)?videos?\s+on\b|(?:it|this|that)\s+on\b)(.{2,100}?)\s+on\s+youtube(?:\s+please)?[.!?]?$");
        var match = both.Success ? both : play.Success ? play : watch;
        if (!match.Success) return null;
        var query = match.Groups[1].Success ? match.Groups[1].Value : match.Groups[2].Value;
        var item = both.Success ? Regex.Replace(both.Groups[3].Value.ToLowerInvariant(), @"\s(?:one|result)$", " video") : "first video";
        // "Play a YouTube video": any one, not a search for the word.
        if (!both.Success && query.Equals("youtube", StringComparison.OrdinalIgnoreCase))
            try { return [PcAction.Browsing("https://www.youtube.com", null, null), new PcAction.Click(item)]; } catch { return null; }
        try { return [PcAction.Browsing(null, query, "youtube"), new PcAction.Click(item)]; } catch { return null; }
    }

    /// "Put Edge on the left and Notepad on the right": each window is brought forward and then moved.
    public static List<PcAction>? SideBySide(string utterance, Func<string, bool> appExists)
    {
        var text = Regex.Replace(utterance, @"^(?i)(?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)+|(?i)[,]?\s*(?:please)?[.!?]*$", "");
        const string App = @"(?:the |my )?(.{2,30}?)(?: window)?", On = " (?:on|to|at) the ", Between = "(?:,| and|, and)(?: put| move)? ", Side = "(left|right)(?: side)?(?: of (?:the|my) screen)?";
        string[]? Groups(string pattern) => Text.Match(text, "(?:(?:put|move|place|have|snap|tile|open|show|split(?: the)? screen(?: with| between)?) )?" + pattern);
        string left, right;
        if (Groups(App + On + Side + Between + App + On + Side) is { } g && !g[2].Equals(g[4], StringComparison.OrdinalIgnoreCase))
            (left, right) = g[2].Equals("left", StringComparison.OrdinalIgnoreCase) ? (g[1], g[3]) : (g[3], g[1]);
        else if (Groups(App + " and " + App + " (?:side by side|next to each other)") is { } h) (left, right) = (h[1], h[2]);
        else return null;
        if (!appExists(left) || !appExists(right)) return null;
        return [new PcAction.OpenApp(left), new PcAction.System(new SystemCommand.TileLeft()), new PcAction.OpenApp(right), new PcAction.System(new SystemCommand.TileRight())];
    }

    static bool HasSecondStep(string text) =>
        Regex.IsMatch(text, @"(,|\band\b|\bthen\b)\s*(then\s+)?(press|hit|click|tap|open|type|write|submit|send|go|search|close|select|make|play|quit|text|turn|delete|remove|copy|cut|paste|move|drag|save|rename|replace|scroll|read|tell|take|print|share|email|call|find|show)\b", RegexOptions.IgnoreCase);
}

/// Questions the offline model must not answer from memory.
abstract record QuestionKind
{
    public sealed record Live : QuestionKind;      // weather, scores, prices, news: look it up
    public sealed record Page : QuestionKind;      // "what does it say?": read what is in front
    public sealed record Clock(string Answer) : QuestionKind;
    public sealed record Ordinary : QuestionKind;

    /// "How long until 5 pm" and "what time will it be in 3 hours": both models got these wrong.
    static string? ClockMath(string text, DateTime now)
    {
        if (Regex.Match(text, @"^(?:how (?:long|much time|many (?:hours|minutes))(?: (?:is|are) (?:it|there|left))?|how much longer) (?:until|till|til|to|before) ") is { Success: true } a
            && When.Find("at " + Regex.Replace(text[a.Length..], "^at ", ""), now) is { HasTime: true } w && w.Rest is ("" or "at"))
        {
            int minutes = (int)Math.Ceiling((w.Date - now).TotalMinutes), h = minutes / 60, m = minutes % 60;
            if (minutes <= 0 || h >= 48) return null;
            string[] parts = [h > 0 ? $"{h} hour{(h == 1 ? "" : "s")}" : "", m > 0 ? $"{m} minute{(m == 1 ? "" : "s")}" : ""];
            return string.Join(" and ", parts.Where(p => p.Length > 0)) + ".";
        }
        if (Regex.Match(text, "^what time (?:will|would) it be in ") is { Success: true } b)
        {
            var tail = text[b.Length..];
            if (When.Duration(tail) is not { } d || d.seconds >= 172_800 || d.start + d.length != tail.Length) return null;
            var then = now.AddSeconds(d.seconds);
            return Format.Time(then) + (then.Date == now.Date ? "" : $" on {then.ToString("dddd", System.Globalization.CultureInfo.GetCultureInfo("en-US"))}") + ".";
        }
        return null;
    }

    /// "How many days until Christmas" or "until March 3rd". Date sums are done here: the model gets them wrong.
    static string? DaysUntil(string text, DateTime now)
    {
        var m = Regex.Match(text, @"^how (?:many days|long) (?:(?:are (?:there )?|is it |left )+)?(?:until|till|til|to) (.+)$");
        if (!m.Success) return null;
        var name = m.Groups[1].Value;
        if (Holidays.Next(name, now) is { } feast)
        {
            var left = (feast - now.Date).Days;
            return left == 0 ? "That's today." : $"{left} day{(left == 1 ? "" : "s")}, on {feast.ToString("dddd, MMMM d", System.Globalization.CultureInfo.GetCultureInfo("en-US"))}.";
        }
        var parts = Regex.Replace(name, @"(?<=\d)(?:st|nd|rd|th)$", "").Split(' ');
        string[] months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];
        if (parts.Length != 2 || Array.IndexOf(months, parts[0]) is var month && month < 0 || !int.TryParse(parts[1], out var day) || day < 1) return null;
        var today = now.Date;
        var year = today.Year;
        if (month + 1 < today.Month || (month + 1 == today.Month && day < today.Day)) year++;
        if (day > DateTime.DaysInMonth(year, month + 1)) return null;
        var target = new DateTime(year, month + 1, day);
        var count = (target - today).Days;
        var when = target.ToString("dddd, MMMM d", System.Globalization.CultureInfo.GetCultureInfo("en-US"));
        return count == 0 ? "That's today." : $"{count} day{(count == 1 ? "" : "s")}, on {when}.";
    }

    public static QuestionKind Of(string utterance, DateTime? when = null)
    {
        var now = when ?? DateTime.Now;
        var text = utterance.ToLowerInvariant().Replace("’", "'").Trim(' ', '.', '?', '!', '\n');
        text = Regex.Replace(text, @"^(?:(?:ok|okay|hey|so|and|now|well|um|uh|please)[,.]?\s+)+", "");
        text = Regex.Replace(text, @"^(?:can|could|would) you (?:please )?(?:tell me |look up |find out )?", "");
        text = Regex.Replace(text, @"^(?:tell me|do you know|i want to know) ", "");
        bool Has(string pattern) => Regex.IsMatch(text, pattern);

        // A place needs a time zone lookup; the PC only knows its own clock.
        if (Has(@"^what(?:'s| is)? (?:the )?time(?: is it)?(?: right now| now)?$|^what time is it(?: right now| now)?$"))
            return new Clock($"It's {Format.Time(now)}.");
        if (Has(@"^what(?:'s| is)? (?:the )?(?:date|day)(?: is it)?(?: today)?$|^what(?:'s| is) today(?:'s date)?$|^what (?:day|date) is it(?: today)?$|^what(?:'s| is) today's date$"))
            return new Clock($"It's {Format.LongDate(now)}.");
        if (Has(@"^(?:so )?what does (?:it|this|that|the (?:page|screen|site|website|article|result|answer|first result|top result)|this (?:page|article|site)|my screen|google) say\b")
            || Has(@"^read (?:me )?(?:it|this|that|the (?:page|screen|article|answer|result)|this (?:page|article)|my screen)(?: to me| out loud| aloud)?$")
            || Has(@"^what(?:'s| is) (?:on|this on) (?:my|the|this) (?:screen|page)|^what am i looking at|^what(?:'s| is) (?:this|the) (?:page|article|site|website) about")
            || Has(@"^(?:summari[sz]e|explain|describe) (?:this|the|my) (?:page|article|screen|site|website)|^see my screen$|^do you see (?:it|this|that|my screen)$")
            || Has(@"^(?:according to|based on|on) (?:this|the) (?:page|article|screen|site)\b")
            || AboutScreen(text)
            || Has(@"^translate (?:this|the) (?:page|article|site|website)\b")
            || (WantsWholePage(text) && Has(@"^(?!how (?:do|can|to)\b).*\b(?:this|the|my) (?:whole |entire |full )?(?:page|article|site|website|document|pdf|blog post)\b"))
            || Has(@"^(?:you )?(?:see|look at|check out|check) (?:my|the|this) screen\b|^what (?:do|can) you see\b|^see (?:this|that|it)$|^(?:do|can) you see (?:my screen|this|that|it|what i'm|what i am)\b")
            || Has(@"^what(?:'s| is) (?:this|that|in this|in that) (?:picture|image|photo|chart|graph|diagram|video|map|meme)\b|^describe (?:this|that|the) (?:picture|image|photo|chart|graph|diagram|video)\b")
            // Messages and email on screen: "what did my dad send me?", "read my last text".
            || Has(@"^what (?:did|does|has) (?!(?:you|i|we|u|they|it)\b)(?:my |the )?[a-z]+(?: (?:and |& )?[a-z]+){0,2} (?:send|sent|text|texted|say|said|write|wrote|email|emailed|reply|replied|ask|asked)\b")
            || Has(@"^(?:read|what(?:'s| is| are| was| were)) (?:me )?(?:my |the |this |that )?(?:last |latest |new |newest |recent |unread )?(?:message|messages|text|texts|email|emails|reply|dm|dms)\b")
            || Has(@"^who (?:just )?(?:texted|messaged|emailed|wrote to|replied to) me\b|^did (?:my )?[a-z]+(?: [a-z]+)? (?:text|message|email|reply|write)(?: to)? me\b"))
            return new Page();
        if (DaysUntil(text, now) is { } days) return new Clock(days);
        if (Holidays.Answer(text, now) is { } feast) return new Clock(feast);
        if (ClockMath(text, now) is { } time) return new Clock(time);
        // "What does this mean?", "who is this?": whatever is in front.
        if (Has(@"^(?:what(?:'s| is| does| are) (?:this|these)(?: mean| about| say)?|who(?:'s| is| are) (?:this|these)|(?:explain|summari[sz]e|describe|define) (?:this|these)|(?:quiz|test) me on (?:this|these|it)|(?:what(?:'s| is) the )?answer (?:to |for )?(?:this|(?:question |number |problem )+(?:\d+|one|two|three|four|five))|how do (?:i|you) (?:spell|say|pronounce) this)$")) return new Page();
        // How things work, the past, and definitions do not change from day to day.
        if (Has(@"^(?:how (?:do|does|did|is .* made|to)|why (?:do|does|did|is|are) (?!it )|define|what (?:is|are) (?:a|an)\b|what (?:causes|does .* mean)|explain|who (?:was|wrote|invented|discovered)|when (?:was|did))")
            && !Has(@"\b(?:today|right now|currently|tonight|this (?:week|morning|afternoon|evening|weekend)|latest)\b")) return new Ordinary();
        string[] live =
        [
            @"\b(?:weather|forecast|do i need (?:an umbrella|a jacket|a coat))\b", @"\b(?:temperature|how (?:hot|cold|warm)) (?:is it|will it|in|outside|today|right now|tomorrow)\b|\bwhat(?:'s| is) the temperature(?:$| (?:in|outside|today|right))",
            @"\b(?:is it|will it|is it going to|gonna) (?:rain|snow|be (?:sunny|cold|hot|warm|windy))\b|\b(?:raining|snowing) (?:in|today|outside|right now)\b",
            @"\b(?:stocks?|shares?) (?:price|at|worth|doing|trading)\b|\b(?:how(?:'s| is| are)|what(?:'s| is)) (?:the )?[\w&.' ]{2,30} (?:stock|shares)\b|\b(?:stock|share) price\b|\bprice of\b|\bhow much (?:is|does) (?:a |an |the )?(?:bitcoin|ethereum|gold|gas|\w+ (?:stock|share|ticket)s?)\b|\bexchange rate\b|\btrading at\b",
            @"\b(?:the |what(?:'s| is) the )?score (?:of|in|for)\b|\bwho (?:won|is winning|'s winning|plays|is playing)\b|\b(?:game|match) (?:tonight|today|score)\b|\bstandings\b",
            @"\b(?:latest|breaking|today's|recent|current) (?:news|headlines?|events?|update|version|price|score)\b|\bin the news\b|\bthe news\b",
            @"\b(?:current|currently the|new) (?:president|prime minister|ceo|mayor|governor|champion|king|pope|world record)\b|\bwho(?:'s| is) the (?:president|prime minister|ceo|mayor|governor)\b",
            @"\b(?:open|closed) (?:right now|now|today)\b|\bwhat time (?:does|do|is) .+ (?:open|close|start|play|game|on)\b|\bhours (?:of|for)\b|\btraffic\b|\bflight status\b|\bshowtimes?\b",
            @"\bwhat time is it in\b|\btime in [a-z]+$", @"\b(?:right now|tonight|this weekend)\b", @"\b(?:when does|when is) .+ (?:come out|release|released|on sale|next)\b|\brelease date\b",
        ];
        return live.Any(Has) ? new Live() : new Ordinary();
    }

    /// "What are the definitions I need, based on my screen?": the screen is named after the question.
    public static bool AboutScreen(string utterance) => Regex.IsMatch(
        Regex.Replace(utterance, @"^(?:(?:ok|okay|hey|so|and|now|well|um|uh|please|(?:can|could|would) you|tell me)[,.]?\s+)+", "", RegexOptions.IgnoreCase),
        @"^(?!how (?:do|can|to)\b)(?:what|which|who|where|when|why|how|is|are|does|do|define|explain|summari[sz]e|list|give|help|read|describe|answer|solve)\b.*\b(?:(?:based on|according to|from|on|in|using|off(?: of)?) (?:my|this) (?:screen|page|pdf|document|article|site|website|guide|slide|slides|assignment)|(?:based on|according to|from|on) the (?:screen|page|pdf|document|article|guide))\b", RegexOptions.IgnoreCase);

    /// A summary of all of it, including what has not been scrolled to.
    public static bool WantsWholePage(string utterance) =>
        !Regex.IsMatch(utterance, @"\b(?:screen|messages|texts|emails|dms)\b", RegexOptions.IgnoreCase)
        && Regex.IsMatch(utterance, @"\b(?:summar\w*|tl;?dr|gist|main (?:points?|ideas?)|takeaways?|key points?|(?:whole|entire|full|rest of (?:the|this)) (?:page|article|thing|site|website|document|post|pdf)|all of (?:this|the) (?:page|article|document)|(?:page|article|site|website|document|pdf) about)\b", RegexOptions.IgnoreCase);

    /// Asks for things on screen to be defined or worked out: a longer answer, partly from what the model knows.
    public static bool WantsDetail(string utterance) => Regex.IsMatch(utterance, @"\b(?:define|definitions?|explain|meaning|mean|solve|answers?)\b", RegexOptions.IgnoreCase);

    /// A screen question a picture answers better than the window's text.
    public static bool WantsPicture(string utterance) =>
        Regex.IsMatch(utterance, @"(?i)\b(?:screen|see|look|looking|picture|image|photo|chart|graph|diagram|video|map|meme|colou?r)\b");

    /// What to type into a search engine.
    public static string SearchWords(string utterance)
    {
        var trimmed = utterance.Trim(' ', '.', '?', '!', '\n');
        var cut = Regex.Replace(trimmed, @"(?i)^(?:(?:ok|okay|hey|so|and|now|well|um|uh|please)[,.]?\s+)*(?:(?:can|could|would) you (?:please )?(?:tell me |look up |find out )?|tell me |do you know |i want to know )?", "");
        return cut.Length == 0 ? trimmed : cut;
    }
}

/// A spoken reply to a confirmation card. Only a whole, plain yes or no counts;
/// anything longer or mixed ("yes but not yet") is not an answer.
static class SpokenAnswer
{
    public enum Answer { Yes, No }

    /// What the card is about, so "send it" answers a text and "quit Chrome" does not answer "Quit Spotify?".
    public sealed record Topic(string[] Verbs, string Subject);

    static readonly HashSet<string> YesWords =
    [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "confirm", "confirmed", "correct", "do it", "go ahead", "go for it",
        "yes do it", "yes go ahead", "yes confirm", "i confirm", "yes i confirm", "confirm it", "yes i'm sure", "i'm sure", "absolutely",
        "definitely", "yes sure", "yeah sure", "yes yes", "yeah do it",
    ];
    /// Things people say in passing. They count while Caps Lock is held, but in hands-free
    /// mode the microphone hears the whole room, so they are ignored there.
    static readonly HashSet<string> CasualWords =
        ["yeah", "yep", "yup", "sure", "ok", "okay", "correct", "absolutely", "definitely", "yeah sure", "yes yes", "i'm sure", "quit", "close", "send", "type", "press", "text", "click", "tap"];
    static readonly HashSet<string> YesTokens = ["yes", "yeah", "yep", "yup", "sure", "okay", "ok", "confirm", "absolutely", "definitely"];
    static readonly HashSet<string> LinkWords = ["i", "do", "it", "that", "that's", "the", "to", "go", "ahead", "and", "right", "correct", "now", "please", "app", "text", "message", "fine", "good", "for", "me", "i'm"];
    static readonly HashSet<string> NoWords =
    [
        "no", "nope", "nah", "cancel", "cancel it", "cancel that", "stop", "don't", "do not", "don't do it", "no don't", "never mind",
        "nevermind", "no cancel", "no stop", "no no", "no way", "leave it", "forget it", "wait", "no wait",
    ];

    public static bool IsCasual(string text) => CasualWords.Contains(Words(text));

    public static Answer? Parse(string text, Topic topic)
    {
        if (Bare(text) is { } plain) return plain;
        var said = Words(text);
        var subject = Words(topic.Subject);
        // "Yes, send it please", "yep go ahead and send the text": every word agrees, none objects.
        var list = said.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var agree = new HashSet<string>(YesTokens.Concat(topic.Verbs));
        var allowed = new HashSet<string>(agree.Concat(LinkWords).Concat(subject.Split(' ', StringSplitOptions.RemoveEmptyEntries)));
        if (list.Length <= 8 && list.Any(YesTokens.Contains) && list.All(allowed.Contains)) return Answer.Yes;
        foreach (var verb in topic.Verbs)
        {
            var objects = new List<string> { "", " it", " that" };
            if (subject.Length > 0) objects.AddRange([$" {subject}", $" to {subject}", $" the {subject}"]);
            foreach (var obj in objects)
            {
                var phrase = verb + obj;
                if (said == phrase || said == $"yes {phrase}" || said == $"yeah {phrase}") return Answer.Yes;
                if (said == $"don't {phrase}" || said == $"do not {phrase}" || said == $"no don't {phrase}") return Answer.No;
            }
        }
        return null;
    }

    /// A yes or no that means the same whatever was asked.
    public static Answer? Bare(string text)
    {
        var said = Words(text);
        return YesWords.Contains(said) ? Answer.Yes : NoWords.Contains(said) ? Answer.No : null;
    }

    static string Words(string s)
    {
        var mapped = new string(s.ToLowerInvariant().Replace("’", "'").Select(c => char.IsLetterOrDigit(c) || c == '\'' ? c : ' ').ToArray());
        var said = string.Join(' ', mapped.Split(' ', StringSplitOptions.RemoveEmptyEntries));
        // Courtesy and filler do not change the answer.
        foreach (var filler in new[] { "um", "uh", "please", "thanks", "thank you" })
            said = (" " + said + " ").Replace($" {filler} ", " ").Trim();
        return said;
    }
}
