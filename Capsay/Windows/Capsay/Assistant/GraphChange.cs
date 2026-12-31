using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Capsay;

/// "Actually make it radius 4", "move it up 3", "add another one with slope 2": what is said about the graph
/// Capsay made last. The model says what the graph is after the change; Capsay writes it over the old one.
static class GraphChange
{
    public enum Kind { Change, Add, Other }

    static bool Has(string text, string pattern) => Regex.IsMatch(text, "(?i)" + pattern);

    const string Lead = @"^\W*(?:(?:ok|okay|yo|hey|now|so|and|then|please|alright|also|actually|no|wait|but|can you|could you|would you|i want you to|let's)[,.]?\s+)*";
    const string Things = @"radius|diameter|cent(?:er|re)|vertex|slope|intercept|circle|ellipse|oval|parabola|line|curve|heart|graph|function|equation|formula|height|width|size";

    /// Words that could be about the last graph. The model still has the last word.
    public static bool MayBe(string said, bool isShape)
    {
        var text = Split(said).Change;
        // "Make it bigger" zooms the page, unless there is a circle to make bigger.
        if (PhraseBook.Match(text) != null && !(isShape && Has(text, @"\b(?:it|that)\s+(?:a (?:bit|little)\s+)?(?:bigger|larger|smaller)\b"))) return false;
        if (Has(text, @"\bderivative|\bintegral|\bscreen|\bwindow\b|\btabs?\b|\bvolume\b|\bpage\b|\bmode\b|\bturn (?:it|that|this) (?:up|down|off|on)\b|^\W*(?:what|how|why|when|who|where|is|are|do|does|did)\b")) return false;
        var verb = Lead + @"(?:make|change|move|shift|slide|set|turn|flip|reflect|rotate|stretch|shrink|widen|narrow|double|halve|center|put|give|use|graph|plot|draw|do|add|try)\b";
        return Has(text, verb + @".*\b(?:it|its|it's|that|this|one|ones|instead|" + Things + @"|the\s+-?\d+)\b")
            || Has(text, Lead + @"(?:(?:the|its|a|with)\s+)?(?:" + Things + @"|bigger|smaller|wider|narrower|steeper|higher|lower)\b");
    }

    /// "Graph a circle with radius 3" is a new one; "graph it with radius 3 instead" is not.
    public static bool RefersBack(string text) => Has(text, @"\b(?:it|its|it's|that|this|instead|another|one)\b");

    /// A line that isn't the last one, which Capsay can't get back to.
    public static bool AnotherLine(string text) => Has(text, @"\b(?:first|second|third|other|both|all|previous|top)\s+(?:one|ones|two|graphs?|" + Things + @")s?\b|\bboth\b");

    /// Desmos names every line of its list by number, then reads out what it holds: "Expression 2: y equals 5 x".
    public static (int Number, string Held)? Line(string name) =>
        Regex.Match(name, @"^\D{2,30}(\d+)\s?[::]\s*") is { Success: true } m && int.TryParse(m.Groups[1].Value, out var n) ? (n, name[m.Length..]) : null;

    /// Whether what a line reads out can be the formula. It says "squared" for a 2, so only the digits it says are compared.
    public static bool Reads(string held, string formula)
    {
        static HashSet<string> Digits(string s) => Regex.Matches(s, @"\d+(?:\.\d+)?").Select(m => m.Value).ToHashSet();
        var said = Digits(held);
        var written = Digits(formula);
        return held.Length > 0 && said.IsSubsetOf(written) && written.Except(["2", "3"]).All(said.Contains);
    }

    static bool Adds(string text) => Has(text, @"\b(?:another|also|too|as well|add|second)\b");

    /// What is left for a task once the graph is changed: "... then take a screenshot".
    public static (string Change, string? Then) Split(string text)
    {
        var m = Regex.Match(text, @"(?i)[\s,.;]*(?:\b(?:and|then)\s+)*\b(?:take|grab|get|capture|send|text|share|screenshot)\b.*\bscreen ?(?:shot|cap)|[\s,.;]*(?:\b(?:and|then)\s+)*\bscreenshot\b");
        return !m.Success || m.Index == 0 ? (text, null) : (text[..m.Index], Regex.Replace(text[m.Index..], @"(?i)^[\s,.;]*(?:(?:and|then)\s+)*", ""));
    }

    static string Prompt(bool adding) => $$"""
        The user has a graph in Desmos and says something about it. Reply with ONE JSON object: {{(adding ? "the one graph to add beside it" : "the whole graph after the change")}}, written as one of these:
        {{GraphShape.Lines}}
        {"a":"other"}  the words are not about the graph
        {{(adding ? "Anything the user doesn't say about the new graph is as in the last one." : "Keep everything the user doesn't change exactly as it is. To move a shape, change only its at [X,Y]: right adds to X, left subtracts from X, up adds to Y, down subtracts from Y. Bigger with no number means twice the size, smaller means half. To move a formula f(x) up 3, add 3 at its end; to move it right 3, put (x-3) for every x.")}}
        """;

    public static async Task<(Kind Kind, string Formula, string? Shape)> Ask(string text, string last, string? shape, OllamaModel model)
    {
        var adding = Adds(text);
        var none = (Kind.Other, "", (string?)null);
        var format = GraphShape.Format();
        ((JsonArray)format["anyOf"]!).Add(JsonNode.Parse("""{"type":"object","properties":{"a":{"type":"string","enum":["other"]}},"required":["a"]}"""));
        var now = shape ?? new JsonObject { ["formula"] = SpokenMath.Plain(last) }.ToJsonString();
        var body = new JsonObject
        {
            ["model"] = model.Name, ["stream"] = false, ["keep_alive"] = ActionEngine.KeepAlive(model), ["format"] = format,
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "system", ["content"] = Prompt(adding) },
                new JsonObject { ["role"] = "user", ["content"] = $"The graph: {now}\nThe user says: \"{text}\"" }),
            ["options"] = new JsonObject { ["num_ctx"] = ActionEngine.ContextTokens, ["num_predict"] = 120, ["temperature"] = 0 },
        };
        if (model.Thinks) body["think"] = false;
        JsonObject? item = null;
        try
        {
            var reply = JsonNode.Parse(await OllamaClient.Post("api/chat", body, TimeSpan.FromSeconds(60)));
            item = JsonNode.Parse(reply?["message"]?["content"]?.GetValue<string>() ?? "") as JsonObject;
        }
        catch (System.Text.Json.JsonException) { }
        if (item == null || TaskAgent.Str(item, "a") == "other" || GraphShape.Equation(item) is not { } equation || SpokenMath.Written(equation) is not { } formula) return none;
        // The same again is no change.
        if (formula == last) return none;
        return (adding ? Kind.Add : Kind.Change, formula, item["a"] == null ? null : item.ToJsonString());
    }
}
