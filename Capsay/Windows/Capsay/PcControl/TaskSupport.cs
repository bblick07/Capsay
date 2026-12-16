using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Windows;

namespace Capsay;

/// A short run of steps the model is sure of, done by Capsay without asking the model between
/// them, then checked against what should appear. Only a failed step or a failed check goes back
/// to the model. Most of a task's time is the model's turn, so this is where tasks get faster.
sealed class TaskBatch
{
    /// What should be true once the steps are done. Any part left out isn't checked.
    public sealed record Expect(string? Text = null, string? Control = null, string? Url = null, string? App = null)
    {
        public bool IsEmpty => Text == null && Control == null && Url == null && App == null;

        /// Whether a screen with these facts meets every part given. Case and spacing don't matter.
        public bool IsMet(string screenText, IEnumerable<string> controls, string screenUrl, string screenApp)
        {
            static bool Has(string haystack, string needle) => Fold(haystack).Contains(Fold(needle));
            var list = controls.ToList();
            if (Text != null && !Has(screenText, Text) && !list.Any(c => Has(c, Text))) return false;
            if (Control != null && !list.Any(c => Has(c, Control))) return false;
            if (Url != null && !Has(screenUrl, Url)) return false;
            if (App != null && !Has(screenApp, App)) return false;
            return true;
        }

        public string Description => string.Join(" and ", new[]
        {
            Text != null ? $"the text “{Text}”" : null, Control != null ? $"a “{Control}” control" : null,
            Url != null ? $"an address with “{Url}”" : null, App != null ? $"{App} in front" : null,
        }.Where(x => x != null));
    }

    public sealed class Failure(string message) : Exception(message);

    public const int MaxSteps = 6;
    static readonly HashSet<string> Allowed = ["click", "type", "key", "scroll", "open_app", "open_url", "search", "wait"];

    public List<JsonObject> Steps { get; } = [];
    public Expect Expected { get; private set; } = new();
    public double Timeout { get; private set; } = 3;

    /// Checks a {"do":"batch"} step. Rejects anything that isn't plainly a list of simple steps.
    public static TaskBatch Parse(JsonObject step)
    {
        if (step["steps"] is not JsonArray raw || raw.Count == 0) throw new Failure("A batch needs at least one step.");
        if (raw.Count > MaxSteps) throw new Failure($"A batch can hold at most {MaxSteps} steps.");
        var batch = new TaskBatch();
        foreach (var item in raw)
        {
            if (item is not JsonObject o) throw new Failure("“?” can't go in a batch.");
            var sub = (JsonObject)o.DeepClone();
            if (sub["do"] == null && sub["action"] is JsonNode action) sub["do"] = action.DeepClone();
            var kind = TaskAgent.Str(sub, "do") ?? "?";
            if (kind == "batch") throw new Failure("A batch can't hold another batch.");
            if (!Allowed.Contains(kind)) throw new Failure($"“{kind}” can't go in a batch.");
            batch.Steps.Add(sub);
        }
        if (step["expect"] is JsonObject e)
        {
            string? Value(string key) => TaskAgent.Str(e, key) is { Length: > 0 } v ? v.Trim() : null;
            batch.Expected = new Expect(Value("text"), Value("control"), Value("url"), Value("app"));
        }
        batch.Timeout = Math.Clamp(TaskAgent.Number(step["timeout"]) ?? 3, 0.5, 8);
        return batch;
    }

    /// Lowercase, without accents, single spaces, straight apostrophes.
    public static string Fold(string s)
    {
        var decomposed = s.ToLowerInvariant().Normalize(NormalizationForm.FormD);
        var plain = new StringBuilder();
        foreach (var c in decomposed) if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) plain.Append(c);
        return Regex.Replace(plain.ToString(), @"\s+", " ").Replace('’', '\'');
    }
}

/// Requests that are jobs of several steps on screen, recognized without asking a model: small
/// local models don't reliably choose a task for "add double A batteries to my cart".
static class TaskHint
{
    static readonly string[] Patterns =
    [
        // Carts, baskets, wishlists, playlists on a site. "card" is how speech models often hear "cart".
        @"\b(?:add|put|throw|get|place)\b.+\b(?:to|in|into) (?:(?:my|the|our|an?) )?(?:[\w.]+ )?(?:shopping )?(?:cart|card|basket|bag|wish ?list|registry)\b",
        // "go to Amazon and get/find/buy ...", "on YouTube find ..."
        @"^(?:(?:can you|could you|please|hey)\s+)*(?:go to|open|on|use|visit|head to)\s+[\w.' -]{2,30}?\s+(?:and|then|,)\s+(?:then\s+)?(?:get|find|buy|order|look for|look up|add|book|reserve|sign up|subscribe|pick|choose|check|compare|fill|apply|schedule|download|watch|play|like|follow|save|change|set|turn|make|create|write|post|send|reply|delete|remove|cancel)\b",
        // Shopping and booking
        @"\b(?:buy|order|purchase|book|reserve)\b.+\b(?:on|from|at)\s+(?:amazon|ebay|target|walmart|best buy|etsy|doordash|uber ?eats|instacart|opentable|expedia|airbnb|booking|kayak|google flights)\b",
        @"\bfind (?:me )?(?:the )?(?:cheapest|best|lowest|highest|top|nearest|closest)\b",
        // Forms and settings that take clicking around
        @"\b(?:fill (?:in|out)|sign (?:me )?up for|apply for|register for|unsubscribe from)\b",
        @"\b(?:in|on|using) (?:windows settings|the settings app|settings app|control panel)\b",
        // Handing over control
        @"\b(?:take over|take control|do (?:it|this|that) for me|handle (?:it|this|that) for me|you do it)\b",
        @"\b(?:control|use|drive) (?:my |the )?(?:screen|computer|pc|laptop|mouse)\b",
        // Games and puzzles on screen
        @"\b(?:finish|solve|complete|do|play|beat|fill in|fill out)\b.*\b(?:puzzle|sudoku|crossword|wordle|game|level|quiz|worksheet)\b",
    ];

    /// The person asked for something done on a site or in an app, not just for it to open.
    /// When the model only opens a page for such a request, the job is run as a task instead.
    public static bool AsksForMoreThanOpening(string text) => Regex.IsMatch(text.ToLowerInvariant(),
        @"\b(?:add|buy|order|purchase|book|reserve|sign up|subscribe|fill (?:in|out)|apply|register|post|reply|comment|like|follow|download|upload|compare|find (?:me )?(?:the )?(?:cheapest|best))\b");

    public static bool IsTask(string text)
    {
        var t = text.ToLowerInvariant().Trim().Trim('.', '?', '!', ',');
        // Questions about how to do something are answered, not done.
        if (Regex.IsMatch(t, @"^(?:how (?:do|can|would|should) (?:i|you)|what(?:'s| is) the (?:best|easiest) way|is it possible|can i)\b")) return false;
        return Patterns.Any(p => Regex.IsMatch(t, p));
    }
}

/// Waits for the screen to stop changing after a step, instead of a fixed pause: quick pages
/// move on at once, slow ones get the time they need. Watches a tiny grey grid of the window.
static class ScreenSettle
{
    /// The least a step is given, the most, and the pause when the screen can't be watched (ms).
    public static (int Least, int Most, int Fallback) Limits(string kind) => kind switch
    {
        "open_app" or "open_url" or "search" => (250, 3000, 1000),
        "click" or "click_at" or "key" => (100, 1200, 400),
        "scroll" => (100, 600, 250),
        "wait" => (250, 3000, 1000),
        _ => (50, 500, 120),
    };

    /// Two looks in a row this alike count as settled.
    const double StillEnough = 0.02;
    /// A page with a carousel, ad or video never holds still. Once the change stays small and
    /// steady (an animation, not a page loading) for three looks, that counts as settled too.
    const double AnimationOnly = 0.12;

    public static bool IsSettled(IReadOnlyList<double> changes, int elapsedMs)
    {
        if (changes.Count >= 2 && changes.TakeLast(2).All(c => c <= StillEnough)) return true;
        if (elapsedMs >= 400 && changes.Count >= 3 && changes.TakeLast(3).All(c => c <= AnimationOnly)) return true;
        return false;
    }

    public static async Task Wait(string kind, Rect? area, CancellationToken token)
    {
        var (least, most, fallback) = Limits(kind);
        await Task.Delay(least, token);
        if (area is not { Width: > 4 } a || await Task.Run(() => ScreenGrab.Grid(a), token) is not { } last)
        {
            await Task.Delay(Math.Max(0, fallback - least), token);
            return;
        }
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var changes = new List<double>();
        while (clock.ElapsedMilliseconds < most - least)
        {
            await Task.Delay(80, token);
            if (await Task.Run(() => ScreenGrab.Grid(a), token) is not { } now) return;
            changes.Add(ScreenGrab.Change(last, now));
            last = now;
            if (IsSettled(changes, (int)clock.ElapsedMilliseconds + least)) return;
        }
    }

    /// The window to watch for a step: the app's own frame, physical pixels.
    public static Rect? Area(IntPtr hWnd)
    {
        if (hWnd == IntPtr.Zero || !Native.IsWindow(hWnd)) return null;
        var f = Native.FrameOf(hWnd);
        return f.Width > 0 && f.Height > 0 ? new Rect(f.Left, f.Top, f.Width, f.Height) : null;
    }
}

/// How much of the person's own input it takes to pause a task: a deliberate hand on the mouse,
/// not a bumped desk. Only movement in the last second counts, so a resting hand's drift over a
/// long task never adds up to a false "you moved the mouse".
sealed class TakeoverMeter
{
    /// Pixels of pointer travel.
    public const double Threshold = 60;
    const double WindowSeconds = 1.0;
    readonly Queue<(DateTime At, double Amount)> moves = new();

    /// Adds one event; true once the last second's input is a real takeover.
    public bool Add(double amount, DateTime at)
    {
        moves.Enqueue((at, amount));
        while (moves.Count > 0 && (at - moves.Peek().At).TotalSeconds > WindowSeconds) moves.Dequeue();
        return moves.Sum(m => m.Amount) > Threshold;
    }

    public void Reset() => moves.Clear();
}
