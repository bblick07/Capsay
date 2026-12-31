using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Capsay;

/// Steps a task gets only when the job calls for them: graphing in Desmos and taking a screenshot.
/// Capsay does each one itself, so the model only picks what and when. Texting it is for the Mac only.
sealed class TaskExtras
{
    public static readonly HashSet<string> Kinds = ["graph", "derivative", "screenshot"];

    public readonly bool Graph, Derivative, Screenshot;
    /// The formula itself is graphed already, or was never asked for.
    public bool OnlyDerivative { get; init; }
    /// The screenshot is meant for someone, which Capsay can't do here and has to say.
    public readonly bool WantsSending;
    readonly string goal;

    static bool Has(string pattern, string text) => Regex.IsMatch(text, "(?i)" + pattern);

    /// `goal` is the part being done, `whole` the job it belongs to.
    public TaskExtras(string goal, string? whole = null)
    {
        const string shot = @"\bscreen ?(?:shot|cap)|\b(?:picture|pic|photo|image|shot) of (?:the|my|this) screen\b", sending = @"\b(?:send|text|message|share|forward|e-?mail)\b";
        const string graphing = @"\b(?:graph|plot|desmos)", deriving = @"\bderivatives?\b|\bdifferentiate";
        var job = whole ?? goal;
        var part = whole != null && whole != goal;
        this.goal = goal;
        // "A screenshot of the graph" is about a graph that is there.
        goal = Regex.Replace(goal, @"(?i)\b(screen ?(?:shot|cap)\w*)\s+(?:of|showing)\s+(?:(?!\b(?:and|then)\b)[^,.;])*(?:\s+and\s+(?:the |its )?derivative\b)?", "$1 ");
        // "Take a screenshot of the graph and derivative" graphs nothing.
        var onlyShot = part && Has(@"^\W*(?:take|capture|grab|get)\s+(?:a|the)?\s*(?:screen|picture)", goal) && !Has(@"\b(?:and|then)\s+(?:also\s+)?(?:graph|plot)\s", goal);
        Graph = !onlyShot && (Has(graphing, goal) || Has(deriving, goal) && Has(graphing, job)
            || Has(@"\b(?:add|show|put|include)\s+(?:(?:the|its)\s+)?derivative", goal));
        Derivative = Graph && Has(deriving, goal);
        var only = Regex.Replace(goal, @"(?i)\b(?:graph|plot|draw|show|add|calculate|compute|find|take|work out|get)[,:]?\s+(?:(?:the|its|that|a)\s+)*(?:first\s+)?(?:derivative|function's derivative)\b|^\W*differentiate", "");
        OnlyDerivative = Derivative && only != goal && !Has(@"\b(?:graph|plot)\b|\band\s+(?:y|the (?:function|original))\b", only);
        WantsSending = Has(sending, goal) && Has(shot, job);
        // A part that only sends it doesn't take another, and "send that screenshot" means the one there is.
        var earlier = Has(@"\b(?:that|the|this|my)\s+(?:(?:last|latest|same|new)\s+)?screen ?(?:shot|cap)", goal);
        Screenshot = Has(shot, goal) && !(WantsSending && !Has(@"\b(?:take|capture|grab|get|make)\b", goal) && (earlier || part));
    }

    public bool Offered => Graph || Screenshot;

    /// Several of these steps in one request, or a graph with more to it than one formula: a job, wherever it is asked.
    public static bool IsJob(string text)
    {
        if (!Has(@"^\W*(?:(?:ok|okay|yo|hey|now|so|and|then|please|alright|also|can you|could you|would you|will you|i want you to|i need you to|go ahead and|let's)[,.]?\s+)*(?:open|launch|go to|pull up|use|graph|plot|put|show|add|draw|take|grab|capture|get|make|screenshot|send|text|message|share)\b", text)) return false;
        var e = new TaskExtras(text);
        if (e.Shaped && Has(@"\bdesmos\b|^\W*(?:\w+\s+){0,3}(?:graph|plot)\b", text)) return true;
        return new[] { e.Graph && !e.OnlyDerivative, e.Derivative, e.Screenshot, e.WantsSending && e.Offered }.Count(x => x) > 1;
    }

    const string OfOther = @"\bderivative\s+of\s+(?!(?:that|it|this|the (?:same )?(?:function|equation|graph|formula|line|curve|one))\b)";

    /// "Its derivative", "the derivative of that": of whatever was graphed last, which Capsay knows and the model would guess at.
    public bool OfLast => OnlyDerivative && !Has(OfOther, goal) && !Has(@"\d|\b(?:first|original|other|second|x|sine?|cosine?|tangent)\b", goal);

    /// The derivative asked for is of the one formula in the same request.
    public bool OfSame => Derivative && !OnlyDerivative && !SeveralGraphs && !Has(@"\bderivatives\b|" + OfOther, goal);

    /// These steps in the order they are to be done, when the request is plainly nothing but them. Left to plan it,
    /// the models rewrote "graph, its derivative" as a formula of their own and went looking for a calculator app.
    public string[]? Stages
    {
        get
        {
            if (!Alone) return null;
            var shot = Regex.Match(goal, @"(?i)\bscreen ?(?:shot|cap)|\b(?:picture|pic|photo|image|shot) of (?:the|my|this) screen\b");
            // "Graph this, take a screenshot, then graph that": more than one round, so it is planned.
            if (shot.Success && Graph && !Has(@"\b(?:after|once)\b[^,.;]*\b(?:graph|plot)", goal)
                && Regex.Matches(goal, @"(?i)(?<!the |that |this |my )\b(?:graph|plot)\b").Any(m => m.Index > shot.Index)) return null;
            if (Has(@"\banother screen", goal)) return null;
            return [.. (Graph && !OnlyDerivative ? new[] { "graph" } : []), .. (Derivative ? new[] { "derivative" } : []), .. (Screenshot ? new[] { "screenshot" } : [])];
        }
    }

    /// Where the words after a formula go on to the next thing.
    const string Next = @"(?i)\b(?:the |its |their )?derivative|\b(?:take|grab|get|capture)\b|\bscreen ?(?:shot|cap)|\b(?:send|text|share|message)\b";
    static string UpToNext(string s) => Regex.Match(s, Next) is { Success: true } m ? s[..m.Index] : s;

    /// Named by its shape rather than an equation.
    const string Shapes = @"(?:circles?|ellipses?|ovals?|parabolas?|(?:straight )?lines?|hearts?)\b";
    public bool Shaped => Graph && !OnlyDerivative && Has(@"\b" + Shapes, goal);

    /// "Graph x squared and x cubed": there may be another formula after the first.
    /// The numbers in "through 0, 1 and 2, 5" are places, not formulas.
    public bool SeveralGraphs => UpToNext(goal) is var clause && (Shaped
        ? Has(@"(?:\band\b|,|\.\s|;|\balso\b|\bthen\b)\s*(?:(?:also|then|and|graph|plot|a|an|another|the)\s+)*(?:(?:\w+\s+){0,2}" + Shapes + @"|y\s*(?:=|equals)|[fgh]\s*\()", clause)
            || Has(@"\b(?:circles|ellipses|ovals|parabolas|lines|hearts|both)\b", clause)
        : Has(@"(?:\band\b|,|\.\s|;|\balso\b|\bthen\b)\s*(?:(?:also|then|and)\s+)*(?:(?:graph|plot|the|a)\s+)*(?:[xy]\b|[fgh]\s*\(|-?\d|one|two|three|four|five|six|seven|eight|nine|ten|minus|negative|sine?|cosine?|tan|square root|log|natural|absolute|e to)", clause)
            || Has(@"\b(?:graphs|both|functions|equations|lines|parabolas)\b", clause));

    /// The formulas as said, when Capsay can read every one exactly. The models drop a number now and then.
    public List<string>? Formulas
    {
        get
        {
            var start = Regex.Match(goal, @"(?i)(?<!the |that |this |my )\b(?:graph|plot)\s+");
            if (!Graph || OnlyDerivative || !start.Success) return null;
            const string loose = @"(?i)(?:[\s,.;]|\b(?:and|also|then|with|graph|plot|show|add|put|find|its|the|a|for me|please|on it|(?:in|on|using|into)\s+desmos)\b)+$";
            var clause = Regex.Replace(UpToNext(goal[(start.Index + start.Length)..]), loose, "");
            static string? Read(string s) => SpokenMath.Request("graph " + Regex.Replace(s, loose, ""));
            if (Read(clause) is { } one) return [one];
            var pieces = Regex.Replace(clause, @"(?i)(?:\s*[,;]\s*|\.\s+|\s+(?=(?:and|also|then)\b))(?:(?:and|also|then|graph|plot)\s+)*", "\n").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            var read = pieces.Select(Read).OfType<string>().ToList();
            return pieces.Length > 1 && read.Count == pieces.Length ? read : null;
        }
    }

    /// Asked for here, and not even tried yet.
    public bool Untried(HashSet<string> tried, bool derived) =>
        Derivative && !derived && !tried.Contains("derivative") || Screenshot && !tried.Contains("screenshot")
        || Graph && !OnlyDerivative && !derived && !tried.Contains("graph") && !tried.Contains("derivative");

    /// There is something to do before the sending: "take a screenshot and send it to Sam".
    public bool MakesFirst => Graph || Screenshot && Has(@"\b(?:take|capture|grab|get|make)\b", goal);

    IEnumerable<string> Lines()
    {
        if (Shaped) yield return """{"do":"graph","items":[...]}  graphs in Desmos, with nothing to open or type first. List """ + (SeveralGraphs ? "everything the user asked for, and nothing else" : "the one thing the user asked for")
            + ", written as one of these, with the user's own numbers, and [0,0] for a place they didn't give:\n" + GraphShape.Lines;
        else if (Graph && !OnlyDerivative && SeveralGraphs) yield return """{"do":"graph","formula":["y=...","y=..."]}  graphs formulas in Desmos, with nothing to open or type first. List every formula the user gave, and no others""";
        else if (Graph && !OnlyDerivative) yield return """{"do":"graph","formula":"y=..."}  graphs one formula in Desmos, with nothing to open or type first. One reply for each formula""";
        // Left to work it out, the model graphed 2x for the derivative of x^2+3x+6. Desmos never gets it wrong.
        if (Derivative) yield return """{"do":"derivative","of":"y=..."}  graphs the derivative of a formula: give the original formula, and Desmos works out its derivative""";
        if (Screenshot) yield return """{"do":"screenshot"}  takes a picture of the screen as it is now""";
    }

    /// The instructions with these steps first in the list, for a part that needs others too.
    public string AddedTo(string prompt)
    {
        var list = Regex.Match(prompt, @"ONE JSON object only[^\n]*\n");
        return Offered && list.Success ? prompt.Insert(list.Index + list.Length, string.Join("\n", Lines()) + "\n") : prompt;
    }

    /// The part is nothing but these steps, so the model chooses among them alone. With the whole list and a
    /// browser full of buttons in front of it, it went clicking around Desmos.
    public bool Alone
    {
        get
        {
            if (!Offered) return false;
            var rest = Regex.Replace(AfterDesmos(goal), @"(?i)\b(?:find|add|show|put|include|create)\s+(?=(?:(?:the|its|a)\s+)?(?:derivative|graph\b))", "");
            if ((TaskAgent.PartApp(rest) ?? TaskAgent.FirstApp(rest)) is { } app && !Covers(app)) return false;
            return TaskAgent.Site(rest) == null
                && !Has(@"\b(?:open|go|search|find|look up|scroll|click|type|write|play|read|fill|add|create|turn|save|copy|download|zoom)\b", rest);
        }
    }

    /// "Open Desmos and plot y = x" without the opening, which graphing does by itself.
    static string AfterDesmos(string goal) => Regex.Replace(goal,
        @"(?i)^(?:open|go to|launch|pull up|navigate to|visit)\s+(?:up\s+)?(?:the\s+)?desmos(?:\.com(?:/calculator)?)?(?:\s+(?:graphing\s+)?(?:calculator|website|site|app))?(?:\s+(?:in|on|with)\s+(?:the|your|my|a)\s+(?:web\s+)?browser)?[\s,.]*(?:(?:and|then|to)\s+)*", "");

    /// One of these and nothing more: done once it has been done.
    public bool Single => Alone && (Derivative ? 1 : 0) + (Screenshot ? 1 : 0) == 1 && (!Graph || OnlyDerivative);

    /// "Open Desmos" as a part of its own: graphing opens it.
    public bool OnlyOpens(string part) => Graph && AfterDesmos(part).Length == 0;

    /// The part only sends the screenshot, or opens an app to do it.
    public bool OnlySends => WantsSending && !Offered;

    public bool Covers(string app) => Graph && app.Equals("desmos", StringComparison.OrdinalIgnoreCase);

    /// Nothing is done before something was done or tried.
    public string AlonePrompt(bool mayStop) =>
        "You do one part of a job on the user's computer, one reply at a time. Reply with ONE JSON object only, one of:\n"
        + string.Join("\n", Lines()) + "\n"
        + (mayStop ? """{"do":"done","say":"one short spoken sentence on what was done"}""" : "")
        + "\nDo each thing the part asks for once, in order, and nothing it doesn't ask for. "
        + (mayStop ? "Reply done as soon as the steps so far cover the part. If a step failed, say so in done, or try it once more with what was wrong put right." : "");

    /// What a reply may be, enforced as it is written.
    public JsonObject AloneFormat(bool mayStop)
    {
        JsonObject Reply(string kind, params string[] fields)
        {
            var properties = new JsonObject { ["do"] = new JsonObject { ["type"] = "string", ["enum"] = new JsonArray(kind) } };
            foreach (var field in fields) properties[field] = field == "formula" && SeveralGraphs
                ? new JsonObject { ["type"] = "array", ["items"] = new JsonObject { ["type"] = "string" }, ["minItems"] = 1, ["maxItems"] = 5 }
                : new JsonObject { ["type"] = "string" };
            return new() { ["type"] = "object", ["properties"] = properties, ["required"] = new JsonArray([.. fields.Prepend("do").Select(f => (JsonNode)f)]) };
        }
        var any = new JsonArray();
        if (Shaped)
        {
            var graph = Reply("graph", "items");
            graph["properties"]!["items"] = new JsonObject { ["type"] = "array", ["items"] = GraphShape.Format(), ["minItems"] = 1, ["maxItems"] = SeveralGraphs ? 5 : 1 };
            any.Add(graph);
        }
        else if (Graph && !OnlyDerivative) any.Add(Reply("graph", "formula"));
        if (Derivative) any.Add(Reply("derivative", "of"));
        if (Screenshot) any.Add(Reply("screenshot"));
        if (mayStop) any.Add(Reply("done", "say"));
        return new() { ["anyOf"] = any };
    }

    /// What was asked for and hasn't been done.
    public (string Kind, string Hint, string Spoken)? Missing(IEnumerable<string> done, bool took)
    {
        if (Derivative && !done.Any(d => d.Contains("{dx}"))) return ("derivative", "The derivative has not been graphed yet. Do it with derivative. Only if that step fails, reply done and say what went wrong.", "I didn't graph the derivative");
        if (Screenshot && !took) return ("screenshot", "No screenshot has been taken yet. Do it with screenshot. Only if that step fails, reply done and say what went wrong.", "I didn't take a screenshot");
        return null;
    }

    public static string? Formula(JsonObject step, string? last = null) =>
        TaskAgent.Str(step, "do") == "derivative" ? SpokenMath.Written("derivative of " + TaskAgent.Str(step, "of"), last) : SpokenMath.Written(TaskAgent.Str(step, "formula") ?? "", last);

    /// The same graph however it is written: 3*x^3 is 3x^3. Null for any other step.
    public static string? OwnStep(JsonObject step) => TaskAgent.Str(step, "do") switch
    {
        "screenshot" => "screenshot",
        "graph" or "derivative" => Formula(step)?.Replace("\\cdot ", "").Replace("y=", ""),
        _ => null,
    };
}
