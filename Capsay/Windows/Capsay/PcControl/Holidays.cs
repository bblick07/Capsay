using System.Globalization;
using System.Text.RegularExpressions;

namespace Capsay;

/// Holidays worked out from the calendar. Asked for Easter's date, both models made one up.
static class Holidays
{
    static readonly Dictionary<string, (int, int)> Fixed = new()
    {
        ["christmas eve"] = (12, 24), ["christmas"] = (12, 25), ["christmas day"] = (12, 25), ["new year's eve"] = (12, 31), ["new years eve"] = (12, 31),
        ["new year's day"] = (1, 1), ["new years day"] = (1, 1), ["new years"] = (1, 1), ["new year's"] = (1, 1), ["new year"] = (1, 1),
        ["halloween"] = (10, 31), ["valentine's day"] = (2, 14), ["valentines day"] = (2, 14),
    };
    static readonly Dictionary<string, (int, int)> American = new()
    {
        ["independence day"] = (7, 4), ["the fourth of july"] = (7, 4), ["fourth of july"] = (7, 4), ["4th of july"] = (7, 4), ["veterans day"] = (11, 11), ["juneteenth"] = (6, 19),
    };
    /// Month, weekday (0 is Sunday) and which one; -1 is the last.
    static readonly Dictionary<string, (int, int, int)> Moving = new()
    {
        ["thanksgiving"] = (11, 4, 4), ["mother's day"] = (5, 0, 2), ["mothers day"] = (5, 0, 2), ["father's day"] = (6, 0, 3), ["fathers day"] = (6, 0, 3),
        ["labor day"] = (9, 1, 1), ["memorial day"] = (5, 1, -1), ["martin luther king day"] = (1, 1, 3), ["mlk day"] = (1, 1, 3), ["presidents day"] = (2, 1, 3), ["presidents' day"] = (2, 1, 3),
    };
    static readonly string[] Months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];
    static bool Us { get { try { return RegionInfo.CurrentRegion.TwoLetterISORegionName == "US"; } catch { return false; } } }

    public static DateTime? Date(string name, int year, bool us)
    {
        if (year is < 1583 or > 9998) return null;
        DateTime? Day(int month, int day) => day >= 1 && day <= DateTime.DaysInMonth(year, month) ? new DateTime(year, month, day) : null;
        // "January 20th", "the 4th of July"
        var plain = Regex.Replace(name, @"^the |(?<=\d)(?:st|nd|rd|th)\b|,| of(?= )", "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (plain.Length == 2)
        {
            int first = Array.IndexOf(Months, plain[0]), second = Array.IndexOf(Months, plain[1]);
            if ((first >= 0 || second >= 0) && int.TryParse(first >= 0 ? plain[1] : plain[0], out var d)) return Day((first >= 0 ? first : second) + 1, d);
        }
        if (Fixed.TryGetValue(name, out var f) || us && American.TryGetValue(name, out f)) return Day(f.Item1, f.Item2);
        if (us && Moving.TryGetValue(name, out var m))
        {
            var start = new DateTime(year, m.Item1, 1);
            var on = start.AddDays((m.Item2 - (int)start.DayOfWeek + 7) % 7);
            if (m.Item3 > 0) return on.AddDays(7 * (m.Item3 - 1));
            while (on.AddDays(7).Month == m.Item1) on = on.AddDays(7);
            return on;
        }
        int? shift = name switch { "easter" or "easter sunday" => 0, "good friday" => -2, "easter monday" => 1, "ash wednesday" => -46, _ => null };
        if (shift is not int s) return null;
        // The Gregorian calendar's own rule for Easter Sunday.
        int a = year % 19, b = year / 100, c = year % 100, h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
        int l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7, k = (a + 11 * h + 22 * l) / 451, n = h + l - 7 * k + 114;
        return Day(n / 31, n % 31 + 1)?.AddDays(s);
    }

    /// The next one, today included.
    public static DateTime? Next(string name, DateTime now, bool? us = null) =>
        new[] { now.Year, now.Year + 1 }.Select(y => Date(name, y, us ?? Us)).FirstOrDefault(d => d >= now.Date);

    /// "When is Easter?", "what day is Thanksgiving next year", "what day does Christmas fall on in 2030".
    public static string? Answer(string text, DateTime now, bool? us = null)
    {
        var m = Regex.Match(text, @"^(?:when(?:'s| is| does| was)?|what (?:day|date)(?: of the week)?(?:'s| is| does| was| will)?(?: the)?|what(?:'s| is) the date (?:of|for)) (.+?)(?: (?:fall|land|come|be)(?: on)?)?,?(?: (this year|next year|(?:in )?\d{4}))?(?: on)?$");
        if (!m.Success) return null;
        var name = m.Groups[1].Value;
        var said = m.Groups[2].Value;
        var found = said switch
        {
            "" => Next(name, now, us),
            "this year" => Date(name, now.Year, us ?? Us),
            "next year" => Date(name, now.Year + 1, us ?? Us),
            _ => Date(name, int.Parse(said[^4..]), us ?? Us),
        };
        return found?.ToString("dddd, MMMM d, yyyy", CultureInfo.GetCultureInfo("en-US")) is { } day ? day + "." : null;
    }
}
