using System.Text.RegularExpressions;

namespace Capsay;

/// Finds a spoken date or time ("tomorrow at 6", "in 20 minutes", "Friday at 3:30 p.m.") and
/// returns it with the words that are left.
sealed record When(DateTime Date, bool HasTime, string Rest)
{
    /// "Every Monday" is "week", "every day" is "day"; "other week" is every second one.
    public string? Every { get; init; }

    /// "Every Monday at 8": what repeats, and the words without it.
    public static (string every, string rest)? Repeating(string text)
    {
        var r = Regex.Match(text, @"(?i)\b(?:every (?:single |other )?(?:day|morning|afternoon|evening|night|weekday|week|month|year|(?=(?:sun|mon|tues|wednes|thurs|fri|satur)day\b))|(?:daily|weekly|monthly|yearly)\b)");
        if (!r.Success) return null;
        var said = r.Value.ToLowerInvariant();
        var part = new[] { "morning", "afternoon", "evening", "night" }.FirstOrDefault(said.Contains);
        var bare = new[] { "every", "single", "other" }.Any(said.TrimEnd().EndsWith);
        var every = said.Contains("month") ? "month" : said.Contains("year") ? "year" : said.Contains("weekday") ? "weekday" : said.Contains("week") || bare ? "week" : "day";
        return ((said.Contains("other") && every != "weekday" ? "other " : "") + every, text[..r.Index] + (part == null ? "" : part == "night" ? "at night" : $"in the {part}") + text[(r.Index + r.Length)..]);
    }

    /// The time after `date` that a repeating reminder is due.
    public static DateTime Following(DateTime date, string every, DateTime now)
    {
        var unit = every.Replace("other ", "");
        int step = unit == every ? 1 : 2;
        for (int n = step; ; n += step)
        {
            var next = unit switch { "month" => date.AddMonths(n), "year" => date.AddYears(n), "week" => date.AddDays(7 * n), _ => date.AddDays(n) };
            if (next > now && (unit != "weekday" || !(next.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday))) return next;
        }
    }

    static readonly Dictionary<string, double> Numbers = new(StringComparer.OrdinalIgnoreCase)
    {
        ["a"] = 1, ["an"] = 1, ["one"] = 1, ["two"] = 2, ["three"] = 3, ["four"] = 4, ["five"] = 5, ["six"] = 6, ["seven"] = 7, ["eight"] = 8, ["nine"] = 9,
        ["ten"] = 10, ["eleven"] = 11, ["twelve"] = 12, ["thirteen"] = 13, ["fourteen"] = 14, ["fifteen"] = 15, ["sixteen"] = 16, ["seventeen"] = 17,
        ["eighteen"] = 18, ["nineteen"] = 19, ["twenty"] = 20, ["thirty"] = 30, ["forty"] = 40, ["forty-five"] = 45, ["forty five"] = 45,
        ["twenty-five"] = 25, ["twenty five"] = 25, ["fifty"] = 50, ["sixty"] = 60, ["ninety"] = 90,
    };
    public const string NumberPattern = @"(?:\d+(?:\.\d+)?|forty[- ]five|twenty[- ]five|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|ninety)";
    static readonly Dictionary<string, DayOfWeek> Days = new()
    {
        ["sunday"] = DayOfWeek.Sunday, ["monday"] = DayOfWeek.Monday, ["tuesday"] = DayOfWeek.Tuesday, ["wednesday"] = DayOfWeek.Wednesday,
        ["thursday"] = DayOfWeek.Thursday, ["friday"] = DayOfWeek.Friday, ["saturday"] = DayOfWeek.Saturday,
    };
    static readonly string[] Months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];

    public static double? Number(string s) =>
        double.TryParse(s, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var d) ? d : Numbers.TryGetValue(s, out var n) ? n : null;

    /// "10 minutes", "an hour and a half", "1 hour 20 minutes", "half an hour". Start and length in `text`.
    public static (int seconds, int start, int length)? Duration(string text)
    {
        var half = Regex.Match(text, $@"(?i)\b(?:{NumberPattern} )?hours? and a half\b|\b(?:an|one) and a half hours\b|\bhalf (?:an )?hour\b");
        if (half.Success)
        {
            var s = half.Value.ToLowerInvariant();
            if (s.StartsWith("half")) return (1800, half.Index, half.Length);
            return ((int)((Number(s.Split(' ')[0]) ?? 1) * 3600) + 1800, half.Index, half.Length);
        }
        double total = 0;
        int? first = null;
        int lastEnd = -1;
        foreach (System.Text.RegularExpressions.Match m in Regex.Matches(text, $@"(?i)\b({NumberPattern})[ -]?(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?)\b"))
        {
            if (Number(m.Groups[1].Value) is not double n) continue;
            if (lastEnd >= 0 && !(text[lastEnd..m.Index].Trim(' ', ',').ToLowerInvariant() is "" or "and")) break;
            var u = m.Groups[2].Value.ToLowerInvariant();
            total += n * (u.StartsWith('s') ? 1 : u.StartsWith('m') ? 60 : u.StartsWith('h') ? 3600 : u.StartsWith('d') ? 86400 : 604800);
            first ??= m.Index;
            lastEnd = m.Index + m.Length;
        }
        if (total <= 0 || total > 3.2e9 || first == null) return null; // a century at most
        return ((int)total, first.Value, lastEnd - first.Value);
    }

    public static When? Find(string text, DateTime? at = null)
    {
        var now = at ?? DateTime.Now;
        var rest = text;
        string[]? Take(string pattern)
        {
            var m = Regex.Match(rest, "(?i)" + pattern);
            if (!m.Success) return null;
            var groups = m.Groups.Cast<Group>().Select(g => g.Success ? g.Value : "").ToArray();
            rest = rest[..m.Index] + " " + rest[(m.Index + m.Length)..];
            return groups;
        }
        static string Tidy(string s) =>
            Regex.Replace(Text.Collapse(s), @"\s+([,.?!])", "$1").Trim(' ', ',', '.');

        // "Half past six" and "quarter to seven".
        var part = Regex.Match(rest, @"(?i)\b(?:at )?(?:a )?(half past|quarter past|quarter after|quarter to|quarter of|quarter till) (\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b");
        if (part.Success && Number(part.Groups[2].Value) is double said)
        {
            var kind = part.Groups[1].Value.ToLowerInvariant();
            var before = !kind.StartsWith("half") && !kind.EndsWith("past") && !kind.EndsWith("after");
            rest = rest[..part.Index] + $"at {(before ? ((int)said + 10) % 12 + 1 : (int)said)}:{(kind.StartsWith("half") ? "30" : before ? "45" : "15")}" + rest[(part.Index + part.Length)..];
        }
        var inMatch = Regex.Match(rest, $@"(?i)\bin (?={NumberPattern}\b|half)");
        if (inMatch.Success)
        {
            var tail = rest[(inMatch.Index + inMatch.Length)..];
            if (Duration(tail) is { } d && d.start == 0)
            {
                // Days and weeks name a day; smaller units name a moment.
                return new When(now.AddSeconds(d.seconds), d.seconds % 86400 != 0, Tidy(rest[..inMatch.Index] + " " + tail[(d.start + d.length)..]));
            }
        }
        DateTime? day = null;
        int? defaultHour = null;
        var today = now.Date;
        if (Take(@"\b(?:on )?(?:the )?day after tomorrow\b") != null) day = today.AddDays(2);
        else if (Take(@"\btomorrow\b") != null) day = today.AddDays(1);
        else if (Take(@"\btonight\b") != null) { day = today; defaultHour = 20; }
        else if (Take(@"\btoday\b") != null) day = today;
        else if (Take(@"\bnext week\b") != null) day = today.AddDays(7);
        else if (Take(@"\b(?:on |this |next |by )?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b") is { } g)
        {
            var n = ((int)Days[g[1].ToLowerInvariant()] - (int)now.DayOfWeek + 7) % 7;
            day = today.AddDays(n == 0 ? 7 : n);
        }
        else if (Take(@"\b(?:on )?(january|february|march|april|may|june|july|august|september|october|november|december) (\d{1,2})(?:st|nd|rd|th)?\b") is { } md
            && int.TryParse(md[2], out var dayOfMonth) && dayOfMonth is >= 1 and <= 31)
        {
            var month = Array.IndexOf(Months, md[1].ToLowerInvariant()) + 1;
            try
            {
                var d = new DateTime(now.Year, month, Math.Min(dayOfMonth, DateTime.DaysInMonth(now.Year, month)));
                day = d < today ? d.AddYears(1) : d;
            }
            catch { }
        }
        else if (Take(@"\b(?:on|by|for) the (\d{1,2})(?:st|nd|rd|th)\b") is { } dg && int.TryParse(dg[1], out var nth) && nth is >= 1 and <= 31)
        {
            // The next month that has such a day.
            for (var d = today; day == null; d = d.AddDays(1)) if (d.Day == nth) day = d;
        }
        int? hour = null;
        int minute = 0;
        if (Take(@"\b(?:at |by |around )?(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?)(?![a-z])") is { } t1 && int.TryParse(t1[1], out var h1) && h1 is >= 1 and <= 12)
        {
            hour = h1 % 12 + (t1[3].ToLowerInvariant().StartsWith('p') ? 12 : 0);
            minute = int.TryParse(t1[2], out var mm) ? mm : 0;
        }
        else if (Take(@"\b(?:at |by )?noon\b") != null) hour = 12;
        else if (Take(@"\b(?:at |by )?midnight\b") != null) { hour = 0; day = (day ?? today).AddDays(1); }
        else if (Take(@"\b(?:at|by|around|for) (\d{1,2})(?:[:.](\d{2}))?(?: o'?clock)?\b(?! (?:seconds?|minutes?|hours?|days?|weeks?|percent|%))") is { } t2
            && int.TryParse(t2[1], out var h2) && h2 is >= 0 and <= 23)
        {
            minute = int.TryParse(t2[2], out var mm) ? mm : 0;
            hour = Guess(h2, minute, day, now, defaultHour == 20);
        }
        else if (Take(@"\b(?:at|by|around) (one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?: (thirty|fifteen|forty-five|forty five|o'?clock))?\b") is { } t3
            && Number(t3[1]) is double h3)
        {
            minute = (int)(Number(t3[2]) ?? 0);
            hour = Guess((int)h3, minute, day, now, defaultHour == 20);
        }
        if (Take(@"\bin the morning\b|\bthis morning\b|\bmorning\b") != null) { if (hour == null) defaultHour = 9; else if (hour >= 12) hour -= 12; }
        else if (Take(@"\bin the afternoon\b|\bthis afternoon\b|\bafternoon\b") != null) { if (hour == null) defaultHour = 15; else if (hour < 12) hour += 12; }
        else if (Take(@"\bin the evening\b|\bthis evening\b|\bat night\b|\bevening\b") != null) { if (hour == null) defaultHour = 18; else if (hour < 12) hour += 12; }
        if (day == null && hour == null && defaultHour == null) return null;
        var date = day ?? today;
        if ((hour ?? defaultHour) is int hh)
        {
            date = date.Date.AddHours(hh).AddMinutes(minute);
            if (day == null && date <= now) date = date.AddDays(1); // "at 6" already past means tomorrow
        }
        return new When(date, hour != null || defaultHour != null, Tidy(rest));
    }

    /// "at 6" without a.m. or p.m.: the next one, and never the small hours.
    static int Guess(int h, int m, DateTime? day, DateTime now, bool evening)
    {
        if (h > 12 || h == 0) return h;
        int am = h % 12, pm = am + 12;
        if (evening) return pm;
        if (day is DateTime d && d.Date != now.Date) return h < 7 || h == 12 ? pm : am;
        var current = now.Hour * 60 + now.Minute;
        return am >= 7 && am * 60 + m > current ? am : pm;
    }

    public static string Stamp(When w)
    {
        var day = w.Date.Date == DateTime.Today ? "today" : w.Date.Date == DateTime.Today.AddDays(1) ? "tomorrow" : Format.ShortDay(w.Date);
        return w.HasTime ? $"{day} at {Format.Time(w.Date)}" : day;
    }

    public static string Spoken(int seconds)
    {
        int h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60;
        static string? Part(int n, string unit) => n == 0 ? null : $"{n} {unit}{(n == 1 ? "" : "s")}";
        var parts = new[] { Part(h, "hour"), Part(m, "minute"), h == 0 ? Part(s, "second") : null }.Where(p => p != null).ToList();
        return parts.Count == 0 ? "0 seconds" : string.Join(" and ", parts);
    }
}
