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

    public static Page? Read(IntPtr hWnd)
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
                var text = ((TextPattern)p).DocumentRange.GetText(Limit * 3);
                var clean = Assemble(text.Split('\n').Select(l => Text.Collapse(l)).Where(l => l.Length > 0));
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
            foreach (AutomationElement e in found)
            {
                if ((bool)e.GetCachedPropertyValue(AutomationElement.IsPasswordProperty)) continue;
                var name = Text.Collapse(e.GetCachedPropertyValue(AutomationElement.NameProperty) as string ?? "");
                if (name.Length == 0) continue;
                var box = (Rect)e.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty);
                (frame.IntersectsWith(box) ? onScreen : offScreen).Add(name);
            }
            var all = Assemble(onScreen.Concat(offScreen));
            return all.Length == 0 ? null : new Page(all, url);
        }
        catch { return null; }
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
