using System.Text.RegularExpressions;

namespace Capsay;

/// Requests that are neither a question nor a screen command: things only Siri does on a Mac
/// (which Windows has no equivalent for), and the things Capsay remembers for you.
abstract record AssistantRequest
{
    /// On a Mac this went to Siri. Windows has none, so Capsay says what it can't do.
    public sealed record NoSiri(string Words) : AssistantRequest;
    public sealed record RunRoutine(string Name) : AssistantRequest;
    public sealed record NewRoutine(string Name, List<string> Steps) : AssistantRequest;
    public sealed record Remember(string Fact) : AssistantRequest;
    public sealed record Forget(string Words) : AssistantRequest;
    public sealed record Recall : AssistantRequest;

    public bool IsSiri => this is NoSiri;

    const string N = @"(?:\d+(?:\.\d+)?|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty|forty[- ]five|fifty|sixty|ninety|half an?)";

    /// Things Siri does on a Mac. Timers, reminders, calendar, brightness, Bluetooth and Wi-Fi
    /// are handled before this, by DirectRequest.
    static readonly string[] Siri =
    [
        // Home
        @"^(?:turn|switch) (?:on|off) (?:the |my |all the |all )*(?:\w+ ){0,3}(?:lights?|lamps?|fan|heater|heat|ac|a\.c\.|air conditioning|plug|outlet|tv)\b", @"^(?:dim|brighten) (?:the |my )(?!screen)",
        @"^set (?:the |my )?(?:\w+ )?(?:thermostat|heat|lights?)\b",
        @"^(?:lock|unlock|open|close) (?:the |my )(?:\w+ )?(?:door|garage|gate|blinds|curtains|shades)\b", @"^is (?:the |my )(?:\w+ )?(?:door|garage|gate) (?:locked|open|closed|unlocked)\b",
        // Settings Windows keeps to itself
        @"^(?:turn|switch) (?:on|off) (?:the |my )?(?:do not disturb|focus|night shift|night light|airplane mode|low power mode|battery saver|airdrop|voiceover|narrator)\b",
        @"^(?:enable|disable) (?:do not disturb|focus|night shift|night light|low power mode|battery saver|airdrop)\b",
        // Devices, calls
        @"^(?:find|locate|ping|where(?:'s| is)) my (?:phone|iphone|ipad|watch|airpods|mac|keys|wallet|friends?)\b", @"^(?:hang up|end the call|answer the (?:call|phone))\b",
        // Asking for Siri by name
        @"^(?:ask|tell) siri\b", @"^(?:hey )?siri\b", @"^(?:run|start|use) (?:the |my )?(?:shortcut\b|.+ shortcut$)",
    ];

    public static AssistantRequest? Parse(string utterance, List<string> routines)
    {
        var text = utterance.Trim().Replace("’", "'");
        text = Regex.Replace(text, @"[.!?]+$", "");
        text = Regex.Replace(text, @"^(?i)(?:(?:ok|okay|hey|so|now|please|alright|and)[,.]?\s+)+", "");
        text = Regex.Replace(text, @"^(?i)(?:can|could|would|will) you (?:please )?", "");
        text = Regex.Replace(text, @"(?i),?\s+please$", "");
        var lower = text.ToLowerInvariant();

        var bare = Regex.Replace(lower, @"^(?:run|start|begin|activate|turn on|do|launch|go into|enter|switch to)\s+(?:the |my )?", "");
        bare = Regex.Replace(bare, @"\s+routine$", "");
        var routine = routines.FirstOrDefault(r => Text.Key(r).Length > 0 && (Text.Key(r) == Text.Key(bare) || Text.Key(r) == Text.Key(lower)));
        if (routine != null) return new RunRoutine(routine);
        if (Text.Match(text, @"(?:when i say|make a routine called|create a routine called|new routine called|make a routine named) (.{2,30}?)(?:,| that| which|:| you should| then)\s+(?:does |will |should )?(.+)") is { } g)
        {
            var steps = g[2].Split([',', ';']).SelectMany(s => s.Split(" then ")).SelectMany(SplitAnd)
                .Select(s => Regex.Replace(s.Trim(), @"^(?i)(?:and|then)\s+", "")).Where(s => s.Length > 0).Take(8).ToList();
            return new NewRoutine(g[1].Trim(' ', '"', '“', '”'), steps);
        }

        if (Text.Match(text, @"(?:remember|keep in mind|don't forget)(?: that|:|,)? (.{3,200})") is { } r && !lower.StartsWith("remember to ") && !lower.StartsWith("don't forget to ")
            && !Regex.IsMatch(lower, @"^remember (?:when|how|what|who|where|the time)\b")) return new Remember(r[1]);
        if (Text.Match(text, @"(?:what do you (?:remember|know) about me|what (?:do|have) you remember(?:ed)?|what's in your memory|show (?:me )?your memory|what did i (?:tell|ask) you to remember)") != null) return new Recall();
        if (Text.Match(text, @"forget (?:that |about |what i said about )?(.{2,200})") is { } f && f[1].ToLowerInvariant() is not ("it" or "that" or "about it" or "this")) return new Forget(f[1]);

        if (!Siri.Any(p => Regex.IsMatch(lower, p))) return null;
        var words = Regex.Replace(text, @"^(?i)(?:ask|tell) siri (?:to |for )?|^(?i)(?:hey )?siri[, ]*", "");
        return words.Length == 0 ? null : new NoSiri(Text.Capital(words));
    }

    static IEnumerable<string> SplitAnd(string s) =>
        Regex.Replace(s, @"(?i)\s+and\s+(?=(?:open|quit|play|pause|set|turn|put|go|search|mute|start|run|type|click|tile|close|text)\b)", "\u0001").Split('\u0001');
}

/// Requests answered by Windows itself: no model, so they are quick and nothing is invented.
abstract record DirectRequest
{
    public abstract record Span { public sealed record Day(DateTime Date) : Span; public sealed record Week : Span; public sealed record Next : Span; public sealed record Days(DateTime First, int Count) : Span; public sealed record Find(string What) : Span; }

    public sealed record StartTimer(int Seconds, string Label) : DirectRequest;
    public sealed record Alarm(When When) : DirectRequest;
    public sealed record CancelTimers : DirectRequest;
    public sealed record TimerStatus : DirectRequest;
    public sealed record Reminder(string Title, When? When) : DirectRequest;
    public sealed record Reminders : DirectRequest;
    public sealed record Agenda(Span Range) : DirectRequest;
    public sealed record AddEvent(string Title, When When, int Minutes) : DirectRequest;
    public sealed record FindFile(string Query) : DirectRequest;
    public sealed record OpenFound(int Index) : DirectRequest;
    public sealed record Mail(string? From) : DirectRequest;
    public sealed record Call(string Name) : DirectRequest;
    public sealed record Directions(string Place) : DirectRequest;
    public sealed record Battery : DirectRequest;
    public sealed record Storage : DirectRequest;
    public sealed record Wifi(bool On) : DirectRequest;
    public sealed record Bluetooth(bool On) : DirectRequest;
    public sealed record Brightness(int? Value, int Step) : DirectRequest;
    public sealed record Coin : DirectRequest;
    public sealed record Dice : DirectRequest;
    public sealed record PlayMusic(string Name, bool Shuffled, bool Smart = false, bool Mine = false) : DirectRequest;
    public sealed record Shuffle(bool On) : DirectRequest;
    public sealed record SavePlaylist(string Name) : DirectRequest;
    public sealed record NowPlaying : DirectRequest;

    /// "Take out the trash every Monday at 8": what, when and how often.
    public static Reminder? Reminding(string text, DateTime? at = null)
    {
        var now = at ?? DateTime.Now;
        var repeats = When.Repeating(text);
        var words = repeats?.rest ?? text;
        var when = When.Find(words, now);
        if (repeats is { } again) when = (when ?? new When(now.Date, false, words)) with { Every = again.every };
        // "Every weekday" said on a Friday night starts on Monday.
        while (when is { Every: "weekday", Date.DayOfWeek: DayOfWeek.Saturday or DayOfWeek.Sunday }) when = when with { Date = when.Date.AddDays(1) };
        var body = Regex.Replace(Text.Collapse(when?.Rest ?? words), @"^(?i)(?:to|that|about)\s+", "");
        return body.Length > 0 ? new Reminder(Text.Capital(body), when) : null;
    }

    public static DirectRequest? Parse(string utterance, DateTime? at = null)
    {
        var now = at ?? DateTime.Now;
        var text = utterance.Trim().Replace("’", "'");
        text = Regex.Replace(text, @"[.!?]+$", "");
        text = Regex.Replace(text, @"^(?i)(?:(?:ok|okay|hey|so|now|please|alright|and)[,.]?\s+)+", "");
        text = Regex.Replace(text, @"^(?i)(?:can|could|would|will) you (?:please )?", "");
        text = Regex.Replace(text, @"(?i),?\s+please$", "");
        var lower = text.ToLowerInvariant();
        string[]? M(string pattern) => Text.Match(text, pattern);
        bool Has(string pattern) => M(pattern) != null;
        bool Mentions(string pattern) => Regex.IsMatch(lower, pattern);

        /// The days a calendar question is about.
        Span SpanOf(string words)
        {
            var today = now.Date;
            int weekday = (int)now.DayOfWeek; // 0 is Sunday
            if (words.Contains("yesterday")) return new Span.Day(today.AddDays(-1));
            if (words.Contains("weekend"))
            {
                var next = words.Contains("next weekend");
                return weekday == 0 && !next ? new Span.Day(today) : new Span.Days(today.AddDays((6 - weekday) % 7 + (next && weekday != 0 ? 7 : 0)), 2);
            }
            if (words.Contains("next week")) return new Span.Days(today.AddDays((8 - weekday) % 7 == 0 ? 7 : (8 - weekday) % 7), 7);
            if (words.Contains("week")) return new Span.Week();
            return new Span.Day((When.Find(words, now)?.Date ?? now).Date);
        }

        // Timers and alarms
        if (Has(@"(?:cancel|stop|clear|end|delete|turn off) (?:the |my |all |all my )*(?:\w+ )?(?:timers?|alarms?)")) return new CancelTimers();
        if (Has(@"how (?:much time|long)(?: is)? (?:left|remaining)(?: on (?:the |my )?(?:timer|alarm))?|(?:check|what's on) (?:the |my )?(?:timer|alarm)s?|(?:do i have |are there )?any (?:timers|alarms)(?: set| on)?|(?:what|when) (?:timers|alarms) (?:do i have|are set)")) return new TimerStatus();
        if (lower.Contains("timer") && !Mentions(@"\b(?:two|three|four|2|3|4|both|several) timers\b") && Mentions($@"^(?:set|start|make|create|give|put|begin|an? |{When.NumberPattern}\b|timer|new)") && When.Duration(text) is { } d)
        {
            var label = text.Remove(d.start, d.length);
            label = Regex.Replace(label, @"(?i)\b(?:set|start|make|create|give me|put on|begin|an?|the|new|timer|for|of|called|named|on|to|me)\b", " ");
            return new StartTimer(d.seconds, Text.Collapse(label).Trim(' ', ',', '.', '-'));
        }
        var alarmText = text;
        // Waking up means the morning unless something else is said.
        if (Mentions(@"^wake me") && !Mentions(@"\b(?:[ap]\.?m\b|noon|night|tonight|evening|afternoon|morning)"))
            alarmText = Regex.Replace(text, @"(?i)\b(at|by) (\d{1,2}(?:[:.]\d{2})?)\b", "$1 $2 am");
        if (Mentions(@"^(?:set|create|make|put) (?:an |my |the )?alarm\b|^wake me(?: up)?\b|^alarm (?:for|at)\b")
            && When.Find(Regex.Replace(alarmText, @"(?i)\bfor (?=(?:six|seven|eight|nine|ten|five|four|eleven|twelve)\b)", "at "), now) is { HasTime: true } w)
            return new Alarm(w);

        // Reminders
        if (Has(@"(?:what are|what's|list|show|read)(?: me)? (?:on )?(?:my |the )(?:reminders|to-?do(?:s| list)?|tasks)(?: today| for today| due today)?|(?:do i have )?any reminders(?: today)?")) return new Reminders();
        if (M(@"(?:set |make |create |add )?(?:a )?remind(?:er)?(?: me)?(?: to| that| about| for)?[,:]? (.+)") is { } rg)
        {
            if (Reminding(rg[1], now) is { } reminder) return reminder;
        }

        // Calendar
        if (Has(@"(?:what(?:'s| is)|when(?:'s| is)) (?:my )?next (?:meeting|event|class|appointment|thing)(?: on my calendar)?")) return new Agenda(new Span.Next());
        if (Has(@"(?:what(?:'s| is| does) |how(?:'s| is| does) |show (?:me )?|read (?:me )?|check |do i have |what do i have |am i (?:free|busy)|any (?:meetings|events|classes|plans)).*")
            && Mentions(@"\b(?:my calendar|the calendar|my schedule|my agenda|my day|my week|my today|meetings|(?:any|my) (?:events|classes|plans)|am i (?:free|busy)|do i have (?:anything|a class|class|today|tomorrow|this|on|planned)|what do i have (?:today|tomorrow|this|on|next|planned))\b"))
        {
            return new Agenda(SpanOf(lower));
        }
        // Speed made up an answer to this.
        if (Has(@"did i have (?:anything|something|any (?:meetings|events|classes|plans)|a (?:meeting|class))(?: .+)?")) return new Agenda(SpanOf(lower));
        if (Has(@"what (?:was|am|are) (?:i|we) supposed to (?:do|be doing|be at)(?: .+)?")) return new Agenda(SpanOf(lower));
        if (Has(@"what (?:do i|have i|do i still) (?:have|need|got) to do(?: today| tomorrow| now| next)?")) return new Reminders();
        // "What am I doing this weekend?" is on the calendar, not on the web.
        if (M(@"what (?:am i|are we) (?:doing|up to)(?: on| for)? (.+)") is { } doing && (lower.Contains("week") || When.Find(doing[1], now)?.Rest.Length == 0)) return new Agenda(SpanOf(lower));
        if (M(@"(?:when|what time)(?:'s| is| do i have)? (?:my |the |our )(?:next )?(.{2,40}? ?(?:appointment|meeting|class|exam|test|game|practice|party|flight|interview|lesson|trip|birthday|recital|rehearsal|concert|dinner|lunch))") is { } whenIs)
            return new Agenda(new Span.Find(whenIs[1].ToLowerInvariant()));
        // "From 12 to 1" is a start and a length.
        var said = Regex.Replace(text, @"(?i)\s+(?:on|to|in|onto) (?:my |the )?calendar(?: for)?\b", "");
        int minutes = 60;
        if (Regex.Match(said, @"(?i)\bfrom (\d{1,2})(?::(\d{2}))? ?([ap])?\.?m?\.? (?:to|until|till|-) (\d{1,2})(?::(\d{2}))? ?([ap])?\.?(?:m\b)?\.?") is { Success: true } hours)
        {
            string G(int i) => hours.Groups[i].Value;
            int N(int i) => int.TryParse(G(i), out var n) ? n : 0;
            int from = N(1) % 12 * 60 + N(2), to = N(4) % 12 * 60 + N(5), length = (to - from + 720) % 720;
            minutes = length == 0 ? 60 : length;
            // "From 9 to 5 pm" starts in the morning; "from 3 to 4 pm" doesn't.
            var half = G(3).Length > 0 ? $" {G(3)}m" : G(6).Length == 0 ? "" : from < to == (G(6).ToLowerInvariant() == "p") ? " pm" : " am";
            said = said[..hours.Index] + $"at {G(1)}{(G(2).Length == 0 ? "" : ":" + G(2))}{half}" + said[(hours.Index + hours.Length)..];
        }
        if (Text.Match(said, @"(?:add|create|schedule|put|make|set up|book)(?: an?| the)? ?(?:new )?(?:calendar )?(event|meeting|appointment)?(?: called| named| for|:)? ?(.+?)") is { } eg
            // Adding something at a time of day can only mean the calendar.
            && (Mentions(@"\b(?:event|meeting|appointment|calendar|schedule|book)\b") || Mentions(@"^add\b(?!.*\b(?:to|into) (?:my|the|our|a)\b)(?!.*\b(?:timer|alarm|reminder|note)\b)"))
            && When.Find(eg[2], now) is { HasTime: true } ew)
        {
            var body = ew.Rest;
            // "A two hour study session"
            if (When.Duration(body) is { } long_ && long_.start < 3 && long_.seconds is >= 300 and <= 43200)
            {
                minutes = long_.seconds / 60;
                body = body[(long_.start + long_.length)..];
            }
            var forMatch = Regex.Match(body, $@"(?i)\bfor (?={When.NumberPattern}\b|half)");
            if (When.Duration(body) is { } dd && forMatch.Success && forMatch.Index + forMatch.Length <= dd.start)
            {
                minutes = Math.Max(5, dd.seconds / 60);
                body = body.Remove(forMatch.Index, dd.start + dd.length - forMatch.Index);
            }
            body = Regex.Replace(body, @"(?i)^(?:called|named|for|an?|the)\s+|\s+(?:to|on|in)(?: my)?(?: calendar)?$", "").Trim(' ', ',', '.');
            if (body.Length < 2) body = eg[1]; // "a meeting next Wednesday at 2"
            if (body.Length >= 2) return new AddEvent(Text.Capital(body), ew, minutes);
        }

        // Mail, calls, places
        if (M(@"(?:do i have |have i got |are there |any |check |check for |read |show (?:me )?)(?:any |my |the )?(?:new |unread |recent )?(?:e-?mails?|mail|inbox)(?: from (.+?))?(?: today)?") is { } mg)
            return new Mail(mg[1].Length == 0 ? null : mg[1]);
        if (M(@"did (.+?) (?:e-?mail) me(?: back| today)?") is { } dm) return new Mail(dm[1]);
        if (M(@"(?:call|dial|phone|ring) (?:up )?(.{2,40}?)(?: (?:on|using) (?:speaker(?: ?phone)?|my (?:i?phone|pc|computer)))*") is { } cg && cg[1].ToLowerInvariant() is not ("it" or "it a day" or "this" or "that" or "me" or "the function") && !cg[1].ToLowerInvariant().StartsWith("it "))
            return new Call(cg[1]);
        if (M(@"(?:get |give me |show me )?directions to (.{2,80})|(?:navigate|drive|take me) to (.{2,80})") is { } dg) return new Directions(dg[1].Length == 0 ? dg[2] : dg[1]);

        // "Open Spotify and play ..." is one request.
        var spotify = Regex.Match(text, @"(?i)^(?:open|launch|go to|start) (?:up )?spotify,? (?:and|then|and then) (?=(?:smart )?(?:shuffle|play|put on)\b)");
        if (spotify.Success) return Parse(text[spotify.Length..], now);
        var smart = Regex.Match(text, @"(?i)^smart[ -]shuffle\b");
        if (smart.Success && Parse("shuffle" + text[smart.Length..], now) is PlayMusic pm) return pm with { Shuffled = true, Smart = true };
        // Music by name. Bare "play" and "pause", and videos, are handled as commands.
        if (M(@"(?:turn |switch )?shuffle (on|off)|(?:turn|switch) (on|off) shuffle") is { } sg) return new Shuffle((sg[1] + sg[2]).ToLowerInvariant() == "on");
        if (lower is "shuffle" or "shuffle it" or "shuffle my music" || Has(@"shuffle (?:my |the |this )?(?:playlist|songs?|music|queue|album)")) return new Shuffle(true);
        if (Has(@"what(?:'s| is) (?:this song|playing|this track|the song)(?: called| right now| on spotify)?|what song is (?:this|playing)|who(?:'s| is) (?:this by|singing)")) return new NowPlaying();
        if (M(@"save (?:this|that|the) (?:playlist|album|song|artist|link|spotify link) as (?:my )?(.{2,40})|this is my (.{2,40}) playlist") is { } pg) return new SavePlaylist(pg[1].Length == 0 ? pg[2] : pg[1]);
        if (M(@"(play|shuffle|put on|start playing)(?: me)?(?: my| the| some)? (.{2,70}?)(?: on spotify| in spotify)?") is { } play
            && !Mentions(@"\b(?:videos?|youtube|clip|shorts?|netflix|twitch|movie|game|result|link|article|next|previous|first|second|third|again|last (?:one|song))\b"))
        {
            var name = Regex.Replace(play[2], @"(?i)\s+(?:playlist|album|mix|song|radio|station)$", "");
            name = Regex.Replace(name, @"(?i)^(?:song|playlist|album)s? (?:called |named |by )?", "");
            string[] generic = ["music", "song", "songs", "it", "that", "this", "something", "spotify", "again", "some music", "my music", "pause", "along", "dead", "with", "chess", "audio", "sound", "dumb", "playlist"];
            if (name.Length >= 2 && !generic.Contains(name.ToLowerInvariant()))
                return new PlayMusic(name, play[1].ToLowerInvariant() == "shuffle", Mine: Mentions(@"^(?:play|shuffle|put on|start playing)(?: me)? my\b|\bplaylist\b"));
        }

        // This PC
        if (Has(@"(?:how much|what's(?: my| the)?|what is(?: my| the)?|check(?: my| the)?|how's(?: my| the)?) ?(?:battery)(?: level| percentage| life)?(?: do i have)?(?: left| remaining)?|battery(?: level)?")) return new Battery();
        if (Has(@"how much (?:storage|disk space|space)(?: do i have)?(?: left| free)?(?: on my (?:pc|computer|laptop))?|(?:check|what's) my storage")) return new Storage();
        if (M(@"(?:turn|switch) (on|off) (?:the |my )?wi-?fi|(?:turn|switch) (?:the |my )?wi-?fi (on|off)") is { } wg) return new Wifi((wg[1] + wg[2]).ToLowerInvariant() == "on");
        if (Has(@"(?:enable|connect) (?:the |my )?wi-?fi")) return new Wifi(true);
        if (Has(@"(?:disable|disconnect) (?:the |my )?wi-?fi")) return new Wifi(false);
        if (M(@"(?:turn|switch) (on|off) (?:the |my )?bluetooth|(?:turn|switch) (?:the |my )?bluetooth (on|off)") is { } bg) return new Bluetooth((bg[1] + bg[2]).ToLowerInvariant() == "on");
        if (Has(@"(?:enable) (?:the |my )?bluetooth")) return new Bluetooth(true);
        if (Has(@"(?:disable) (?:the |my )?bluetooth")) return new Bluetooth(false);
        if (M(@"(?:set |turn |change )?(?:the |my )?(?:screen )?brightness (?:to |at )?(\d{1,3})\s*(?:%|percent)?") is { } br && int.TryParse(br[1], out var level) && level <= 100) return new Brightness(level, 0);
        if (Has(@"(?:turn |make )?(?:the |my )?(?:screen )?(?:brightness up|brighter)|(?:turn up|raise|increase) (?:the |my )?(?:screen )?brightness|brighten (?:the |my )?screen")) return new Brightness(null, 20);
        if (Has(@"(?:turn |make )?(?:the |my )?(?:screen )?(?:brightness down|dimmer)|(?:turn down|lower|decrease) (?:the |my )?(?:screen )?brightness|dim (?:the |my )?screen")) return new Brightness(null, -20);
        if (Has(@"flip a coin|toss a coin|heads or tails")) return new Coin();
        if (Has(@"roll (?:a |the )?(?:die|dice)")) return new Dice();

        // Files
        if (OpenIndex(lower) is int index) return new OpenFound(index);
        if (M(@"(?:find|search for|locate|look for|where(?:'s| is)|pull up) (?:me )?(?:my |the |a )?(.{2,60}?) (file|document|doc|pdf|spreadsheet|presentation|slides|folder|image|photo|screenshot)s?(?: (?:on|in) my (?:pc|computer|documents|desktop|downloads|laptop))?") is { } fg)
            return new FindFile(new[] { "word", "pdf", "excel", "new", "latest", "last" }.Contains(fg[1].ToLowerInvariant()) ? fg[1] + " " + fg[2] : fg[1]);
        if (M(@"(?:find|locate|where(?:'s| is)) my (.{2,60}?)(?: (?:on|in) my (?:pc|computer|documents|desktop|downloads|laptop))?") is { } fm
            && !Regex.IsMatch(fm[1], @"(?i)^(?:phone|iphone|ipad|keys|wallet|airpods|car|location|friends?|watch|mac|pc|dog|cat|mom|dad)\b|calendar|schedule"))
            return new FindFile(fm[1]);
        return null;
    }

    /// "open the first file" after a file search.
    static int? OpenIndex(string s)
    {
        var words = new Dictionary<string, int> { ["first"] = 0, ["second"] = 1, ["third"] = 2, ["fourth"] = 3, ["fifth"] = 4, ["1"] = 0, ["2"] = 1, ["3"] = 2, ["one"] = 0, ["two"] = 1, ["three"] = 2 };
        if (s is "open it" or "open that" or "open that one" or "open the file" or "open that file" or "show me that file") return 0;
        if (!Regex.IsMatch(s, @"^(?:open|show me) (?:the )?(?:first|second|third|fourth|fifth) (?:one|file|document)$|^(?:open|show me) (?:number|file) (?:\d|one|two|three)$")) return null;
        return s.Split(' ').Reverse().Select(w => words.TryGetValue(w, out var n) ? n : (int?)null).Where(n => n != null).LastOrDefault();
    }
}
