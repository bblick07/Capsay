using System.Windows.Automation;
using System.Windows.Automation.Text;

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
            // A straight quote opens when it follows a space or starts the text; otherwise it closes.
            if (t.Length < 2) return false;
            var p = t[^2];
            return !(char.IsWhiteSpace(p) || "([{".Contains(p));
        }
        return true;
    }

    /// Reads up to two characters before the cursor in the focused control, through UI Automation.
    public static Before Read(bool isBrowser)
    {
        try
        {
            var field = AutomationElement.FocusedElement;
            if (field == null || field.Current.IsPassword) return new Before.Unknown();
            if (!field.TryGetCurrentPattern(TextPattern.Pattern, out var raw)) return new Before.Unknown();
            var pattern = (TextPattern)raw;
            var selection = pattern.GetSelection();
            if (selection.Length == 0) return new Before.Unknown();
            var range = selection[0].Clone();
            range.MoveEndpointByRange(TextPatternRangeEndpoint.End, range, TextPatternRangeEndpoint.Start);
            var moved = range.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -2);
            // Web editors such as Google Docs report an empty box whatever it holds.
            if (moved == 0) return isBrowser ? new Before.Unknown() : new Before.Start();
            var text = range.GetText(2);
            return string.IsNullOrEmpty(text) ? new Before.Unknown() : new Before.Text(text);
        }
        catch { return new Before.Unknown(); }
    }

    /// Never waits long: some apps answer UI Automation slowly or not at all.
    public static async Task<Before> ReadQuickly(bool isBrowser)
    {
        var work = Task.Run(() => Read(isBrowser));
        return await Task.WhenAny(work, Task.Delay(200)) == work ? work.Result : new Before.Unknown();
    }
}
