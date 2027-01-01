using System.Text;
using System.Windows;
using System.Windows.Automation;

namespace Capsay;

/// Reads the text in the front window, on request. It goes to the local model for one
/// answer and is not kept. Call it off the UI thread.
static class PageReader
{
    public sealed record Page(string Text, string Url);

    const int Limit = 5200; // characters; fits the model's context with room for the answer
    // A summary samples the whole page in about 2,000 tokens.
    const int LongLimit = 8000;

    /// A page's headings in reading order, the short ones ("Politics", "Sign up") left out.
    public static List<string> Headlines(IntPtr hWnd)
    {
        var found = new List<string>();
        try
        {
            if (UiaScanner.Window(hWnd) is not { } window) return found;
            var heading = new NotCondition(new PropertyCondition(AutomationElementIdentifiers.HeadingLevelProperty, AutomationHeadingLevel.None));
            foreach (AutomationElement h in window.FindAll(TreeScope.Descendants, heading))
            {
                var text = string.Join(' ', (h.Current.Name ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
                if (text.Split(' ').Length >= 4 && text.Length < 220 && !found.Contains(text)) found.Add(text);
                if (found.Count == 12) break;
            }
        }
        catch { } // the page changed while it was read
        if (found.Count >= 5) return found;
        // Some news sites mark no headings: there, the long links are the stories.
        try
        {
            if (UiaScanner.Window(hWnd) is { } page)
                foreach (AutomationElement link in page.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Hyperlink)))
                {
                    var text = string.Join(' ', (link.Current.Name ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
                    if (text.Split(' ').Length >= 6 && text.Length < 220 && !found.Contains(text)) found.Add(text);
                    if (found.Count == 12) break;
                }
        }
        catch { }
        return found;
    }

    public static Page? Read(IntPtr hWnd, bool whole = false, bool everything = false)
    {
        var window = UiaScanner.Window(hWnd);
        if (window == null) return null;
        var url = UiaScanner.BrowserUrl(window);
        // A web page or document: one call returns all of its text, in reading order.
        try
        {
            var boxes = new CacheRequest();
            boxes.Add(AutomationElement.BoundingRectangleProperty);
            AutomationElementCollection documents;
            using (boxes.Activate())
                documents = window.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document));
            AutomationElement? biggest = null;
            double area = 0;
            foreach (AutomationElement d in documents)
            {
                var r = (Rect)d.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty);
                if (r.IsEmpty || r.Width * r.Height <= area) continue;
                area = r.Width * r.Height;
                biggest = d;
            }
            if (biggest != null && biggest.TryGetCurrentPattern(TextPattern.Pattern, out var p))
            {
                var text = ((TextPattern)p).DocumentRange.GetText(whole ? 40 * LongLimit : Limit * 3);
                var lines = text.Split('\n').Select(l => Text.Collapse(l)).Where(l => l.Length > 0);
                var clean = whole ? Whole(lines, everything) : Assemble(lines);
                if (clean.Length > 0) return new Page(clean, url);
            }
        }
        catch { }

        // Everything else: the names of text elements, what is on screen first.
        try
        {
            var frame = window.Current.BoundingRectangle;
            var request = new CacheRequest();
            request.Add(AutomationElement.NameProperty);
            request.Add(AutomationElement.BoundingRectangleProperty);
            request.Add(AutomationElement.IsPasswordProperty);
            AutomationElementCollection found;
            using (request.Activate())
                found = window.FindAll(TreeScope.Descendants, new OrCondition(
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text),
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem),
                    new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.DataItem)));
            var onScreen = new List<string>();
            var offScreen = new List<string>();
            var inOrder = new List<string>();
            foreach (AutomationElement e in found)
            {
                if ((bool)e.GetCachedPropertyValue(AutomationElement.IsPasswordProperty)) continue;
                var name = Text.Collapse(e.GetCachedPropertyValue(AutomationElement.NameProperty) as string ?? "");
                if (name.Length == 0) continue;
                var box = (Rect)e.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty);
                (frame.IntersectsWith(box) ? onScreen : offScreen).Add(name);
                inOrder.Add(name);
            }
            var all = whole ? Whole(inOrder, everything) : Assemble(onScreen.Concat(offScreen));
            return all.Length == 0 ? null : new Page(all, url);
        }
        catch { return null; }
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
