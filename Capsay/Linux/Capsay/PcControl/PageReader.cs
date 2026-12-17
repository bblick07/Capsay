using System.Text;

namespace Capsay;

/// Reads the text in the front window, on request. It goes to the local model for one
/// answer and is not kept. Call it off the UI thread.
static class PageReader
{
    public sealed record Page(string Text, string Url);

    const int Limit = 5200; // characters; fits the model's context with room for the answer

    public static Page? Read(IntPtr hWnd)
    {
        var window = UiaScanner.Window(hWnd);
        if (window == null) return null;
        var url = UiaScanner.BrowserUrl(window);
        var r = AtSpi.Call("page", new { frame = window.Id }, 9000);
        if (r?["pieces"] is not System.Text.Json.Nodes.JsonArray pieces) return null;
        var text = Assemble(pieces.Select(p => Text.Collapse((string)p!)).Where(p => p.Length > 0));
        return text.Length == 0 ? null : new Page(text, url);
    }

    /// Joins fragments, dropping immediate repeats and stopping at the limit.
    public static string Assemble(IEnumerable<string> pieces)
    {
        var output = new StringBuilder();
        var last = "";
        foreach (var piece in pieces)
        {
            if (piece == last) continue;
            if (output.Length + piece.Length + 1 > Limit) break;
            if (output.Length > 0) output.Append(piece.Length > 28 || last.Length > 28 ? "\n" : " ");
            output.Append(piece);
            last = piece;
        }
        return output.ToString();
    }
}
