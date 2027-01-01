using System.Text;

namespace Capsay;

/// Reads the text in the front window, on request. It goes to the local model for one
/// answer and is not kept. Call it off the UI thread.
static class PageReader
{
    public sealed record Page(string Text, string Url);

    const int Limit = 5200; // characters; fits the model's context with room for the answer
    // A summary samples the whole page in about 2,000 tokens.
    const int LongLimit = 8000;

    /// The accessibility bridge here does not report headings yet.
    public static List<string> Headlines(IntPtr hWnd) => [];

    public static Page? Read(IntPtr hWnd, bool whole = false, bool everything = false)
    {
        var window = UiaScanner.Window(hWnd);
        if (window == null) return null;
        var r = AtSpi.Call("page", new { frame = window.Id, whole }, whole ? 14000 : 9000);
        if (r?["pieces"] is not System.Text.Json.Nodes.JsonArray pieces) return null;
        var url = (string?)r["url"] ?? "";
        var lines = pieces.Select(p => Text.Collapse((string)p!)).Where(p => p.Length > 0);
        var text = whole ? Whole(lines, everything) : Assemble(lines);
        return text.Length == 0 ? null : new Page(text, url);
    }

    static string Whole(IEnumerable<string> pieces, bool everything)
    {
        var all = Assemble(Trim(pieces), 40 * LongLimit);
        return everything ? all : Spread(all, LongLimit);
    }

    /// Without the reference list and what follows it, and without long passages a second time.
    static IEnumerable<string> Trim(IEnumerable<string> pieces)
    {
        var seen = new HashSet<string>();
        int before = 0;
        foreach (var piece in pieces)
        {
            if (piece == "References" && before > 3000) yield break;
            if (piece.Length >= 40 && !seen.Add(piece)) continue;
            before += piece.Length;
            yield return piece;
        }
    }

    /// The opening, which says what it is, then the start of each of twelve equal stretches of the
    /// rest, from a sentence on, so the end is covered too.
    static string Spread(string text, int limit)
    {
        if (text.Length <= limit) return text;
        int head = limit / 4, stretch = (text.Length - head) / 12, take = (limit - head) / 12 - 3;
        return string.Join("\n…\n", new[] { text[..head] }.Concat(Enumerable.Range(0, 12).Select(i =>
        {
            int start = head + i * stretch, dot = text.IndexOf('.', start, Math.Max(0, stretch - take));
            if (dot >= 0) start = dot + 1;
            return text.Substring(start, take).Trim();
        })));
    }

    /// Joins fragments, dropping immediate repeats and stopping at the limit.
    public static string Assemble(IEnumerable<string> pieces, int limit = Limit)
    {
        var output = new StringBuilder();
        var last = "";
        foreach (var piece in pieces)
        {
            if (piece == last) continue;
            if (output.Length + piece.Length + 1 > limit) break;
            if (output.Length > 0) output.Append(piece.Length > 28 || last.Length > 28 ? "\n" : " ");
            output.Append(piece);
            last = piece;
        }
        return output.ToString();
    }
}
