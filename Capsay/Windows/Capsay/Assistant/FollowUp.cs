using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Capsay;

/// "Make it 10", "no, Kendrick", "what about New York": words that only make sense after the last request.
/// The model writes out the whole request they stand for, and that goes the way of any other, so a
/// follow-up works wherever the full request would.
static class FollowUp
{
    public enum Kind { Again, Change, New }

    static bool Has(string text, string pattern) => Regex.IsMatch(text, "(?i)" + pattern);

    const string Lead = @"^\W*(?:(?:ok|okay|so|now|and|also|then|please|can you|could you)[,]?\s+)*";

    /// Words that could lean on the request before. Only saves asking the model about every plain command: it has the last word.
    public static bool MayBe(string text)
    {
        var count = text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Length;
        if (count is 0 or > 20 || SpokenAnswer.Bare(text) != null || SpokenAnswer.IsCasual(text) || Has(text, @"^\W*(?:thanks|thank you|cool|nice|great|perfect|awesome)\b")) return false;
        // About what is on the screen, not about what was asked.
        if (QuestionKind.Of(text) is QuestionKind.Page || Has(text, @"\b(?:this|these)\s+(?!one\b|instead\b|time\b|too\b|to\b|for\b|at\b|on\b|in\b)\w")
            || Has(text, Lead + @"(?:scroll|click|press|tap|select|zoom|drag|reply|go back|go to|read|summarize|close|quit)\b")) return false;
        return count <= 4 && !CommandRouter.IsCommand(text) || Correction.Strip(text) != null
            || Has(text, @"\b(?:it|its|it's|that|this|them|those|one|ones|same|another|instead|again|else|rather|also|too|as well|more|less)\b")
            || Has(text, @"^\W*(?:(?:ok|okay|so|now)[,]?\s+)*(?:and|or|but|what about|how about|with|without|for|to|at|on|in|from|change|make|do|try|use)\b");
    }

    /// "And open Spotify" asks for something of its own, once the "and" is gone.
    public static string Bare(string text) => Regex.Replace(text, "(?i)" + Lead, "");

    public static bool Adds(string text) => Has(text, @"\b(?:another|also|too|as well|both|add|second)\b");

    const string Prompt = """
        A person talks to a computer assistant. You get their last request, what the assistant did, and what they say next. Decide what the new words are, then write the whole request they mean. Reply with JSON: {"kind":K,"request":R}
        again: they want the same kind of thing once more for something else, and the first stays.
        change: they correct or adjust the last request, which the new one replaces.
        new: the words are complete without the last request, or ask for nothing.
        R is one full request that makes sense with nothing before it, as the person would say it. Start from the last request and swap in only what the new words change. Keep every other part: names, places, dates, times, the app. When they give a new time, day, number, size or name, it takes the place of the old one of its kind. Never add anything nobody said. For new, R is the new words as they are.
        Examples:
        Last: book a table for two at Rosa's at 7. New: "make it four people" -> {"kind":"change","request":"book a table for four at Rosa's at 7"}
        Last: book a table for two at Rosa's at 7. New: "on Sunday" -> {"kind":"change","request":"book a table for two at Rosa's on Sunday at 7"}
        Last: how tall is the Eiffel Tower. New: "and Big Ben" -> {"kind":"again","request":"how tall is Big Ben"}
        Last: email Lee that the box arrived. New: "tell Ana that too" -> {"kind":"again","request":"email Ana that the box arrived"}
        Last: book a table for two at Rosa's at 7. New: "turn off the lights" -> {"kind":"new","request":"turn off the lights"}
        Last: how tall is the Eiffel Tower. New: "wow okay" -> {"kind":"new","request":"wow okay"}
        """;

    public static async Task<(Kind Kind, string Request)> Read(string words, string last, string done, OllamaModel model)
    {
        static string First(string s, int n) => s.Length > n ? s[..n] : s;
        var body = new JsonObject
        {
            ["model"] = model.Name, ["stream"] = false, ["keep_alive"] = ActionEngine.KeepAlive(model),
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "system", ["content"] = Prompt },
                new JsonObject { ["role"] = "user", ["content"] = $"Last: {First(last, 400)}\nDone: {First(done, 200)}\nNew: \"{words}\"" }),
            ["format"] = JsonNode.Parse("""{"type":"object","properties":{"kind":{"type":"string","enum":["again","change","new"]},"request":{"type":"string"}},"required":["kind","request"]}"""),
            ["options"] = new JsonObject { ["num_ctx"] = ActionEngine.ContextTokens, ["num_predict"] = 160, ["temperature"] = 0 },
        };
        if (model.Thinks) body["think"] = false;
        try
        {
            var reply = JsonNode.Parse(await OllamaClient.Post("api/chat", body, TimeSpan.FromSeconds(20)));
            if (JsonNode.Parse(reply?["message"]?["content"]?.GetValue<string>() ?? "") is JsonObject item
                && Enum.TryParse<Kind>(TaskAgent.Str(item, "kind"), true, out var kind) && kind != Kind.New && TaskAgent.Str(item, "request")?.Trim() is { Length: > 0 } request
                && OnlySaid(request, $"{last} {done} {words}") && !Key(request).SequenceEqual(Key(words)) && !Key(request).SequenceEqual(Key(last)))
                return (kind, request);
        }
        catch { }
        return (Kind.New, words);
    }

    static List<string> Key(string s) => Regex.Matches(s.ToLowerInvariant().Replace("'s", ""), @"[\p{L}\p{N}]+").Select(m => m.Value).ToList();

    static readonly HashSet<string> Small = [.. "a an the to for at in on of and or is are was were be do does did that this it with from by my me i i'm im about as called set pm am o clock make get how what who when where s t m re ll".Split(' ')];

    /// A name, number or place nobody said is the model's own.
    public static bool OnlySaid(string request, string heard)
    {
        var known = Key(heard).ToHashSet();
        var numbers = SpokenMath.Numbers(heard);
        return Key(request).All(w => Small.Contains(w) || known.Contains(w) || numbers.Contains(w) || SpokenMath.Numbers(w).Any(numbers.Contains)
            || w.Length > 3 && !w.Any(char.IsDigit) && known.Any(k => k.Length > 3 && k[..4] == w[..4]));
    }
}

/// The timer, reminder or event made last, so that a change to it replaces it instead of leaving two.
static class Made
{
    public enum Kind { Timer, Alarm, Reminder, Event }
    public sealed record Item(Kind Kind, Action Remove);
    public static Item? Last;
}
