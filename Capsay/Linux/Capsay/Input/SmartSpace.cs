namespace Capsay;

/// Whether dictated text needs a space in front of it.
static class SmartSpace
{
    /// What is known about the text before the cursor.
    public abstract record Before
    {
        public sealed record Text(string Value) : Before; // the last character or two
        public sealed record Start : Before;            // nothing before it
        public sealed record Unknown : Before;
    }

    public static string Prefix(string dictated, Before before, LastInput last)
    {
        if (dictated.Length == 0 || char.IsWhiteSpace(dictated[0]) || ",.!?;:)]}%…’".Contains(dictated[0])) return "";
        return before switch
        {
            Before.Text t => NeedsSpace(t.Value) ? " " : "",
            Before.Start => "",
            _ => last == LastInput.Text ? " " : "",
        };
    }

    static bool NeedsSpace(string t)
    {
        if (t.Length == 0) return false;
        var c = t[^1];
        if (char.IsWhiteSpace(c) || "([{“‘/\\@#$-–—_~`<=|​￼".Contains(c)) return false;
        if (c == '"' || c == '\'')
        {
            if (t.Length < 2) return false;
            var p = t[^2];
            return !(char.IsWhiteSpace(p) || "([{".Contains(p));
        }
        return true;
    }

    /// Reads up to two characters before the cursor in the focused control, through AT-SPI.
    public static Before Read(bool isBrowser)
    {
        var r = AtSpi.Call("before", timeoutMs: 400);
        return (string?)r?["kind"] switch
        {
            "text" when (string?)r!["text"] is { Length: > 0 } t => new Before.Text(t),
            // Web editors such as Google Docs report an empty box whatever it holds.
            "start" => isBrowser ? new Before.Unknown() : new Before.Start(),
            _ => new Before.Unknown(),
        };
    }

    /// Never waits long: some apps answer slowly or not at all.
    public static async Task<Before> ReadQuickly(bool isBrowser)
    {
        var work = Task.Run(() => Read(isBrowser));
        return await Task.WhenAny(work, Task.Delay(250)) == work ? work.Result : new Before.Unknown();
    }
}
