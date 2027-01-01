using System.Text.RegularExpressions;
using System.Windows.Automation;

namespace Capsay;

/// Uses a tab that is already on the site instead of opening another: "go to YouTube" switches to the
/// YouTube tab, and a search on the site in front stays in that tab. Reads the browser through UI
/// Automation: the address bar for the tab in front, titles for the others. Call it off the UI thread.
static class TabReuse
{
    /// False when nothing fits or the browser can't be read, so the page opens normally.
    /// `exact`: for a job, which needs that very page and not whatever an older tab on the site still shows.
    public static bool Try(IntPtr hWnd, Uri url, string label, bool exact = false)
    {
        try
        {
            var window = UiaScanner.Window(hWnd);
            if (window == null) return false;
            var address = AddressBar(window);
            var onSite = address != null && Host(Value(address)) == Host(url.AbsoluteUri);
            if (url.AbsolutePath.Length <= 1 && url.Query.Length == 0)
            {
                // A home page: a tab already showing it, by its title.
                if (onSite && IsHome(Value(address!))) return true;
                var tabs = window.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.TabItem))
                    .Cast<AutomationElement>().ToList();
                var titles = tabs.Select(t => Regex.Replace(t.Current.Name, @"^\(\d+\+?\)\s*", "").Split(" - Memory usage")[0].Trim()).ToList();
                int i = titles.FindIndex(t => t.Equals(label, StringComparison.OrdinalIgnoreCase));
                if (i < 0 && !onSite && !exact) i = titles.FindIndex(t => t.EndsWith(" - " + label, StringComparison.OrdinalIgnoreCase));
                if (i >= 0) return Select(tabs[i]);
            }
            return onSite && Navigate(address!, url.AbsoluteUri);
        }
        catch { return false; }
    }

    /// Puts a tab on that site in front, judged by the address bar and then the titles. False when there is none.
    public static bool Show(IntPtr hWnd, Uri url, string label)
    {
        try
        {
            var window = UiaScanner.Window(hWnd);
            if (window == null) return false;
            if (AddressBar(window) is { } address && Host(Value(address)) == Host(url.AbsoluteUri)) return true;
            var tab = window.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.TabItem))
                .Cast<AutomationElement>().LastOrDefault(t => t.Current.Name.Contains(label, StringComparison.OrdinalIgnoreCase));
            return tab != null && Select(tab);
        }
        catch { return false; }
    }

    static bool Select(AutomationElement tab)
    {
        if (tab.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var select)) ((SelectionItemPattern)select).Select();
        else if (tab.TryGetCurrentPattern(InvokePattern.Pattern, out var press)) ((InvokePattern)press).Invoke();
        else return false;
        return true;
    }

    /// Sets the whole address at once, so autocomplete can't add to it, then presses Enter there.
    static bool Navigate(AutomationElement address, string url)
    {
        if (!address.TryGetCurrentPattern(ValuePattern.Pattern, out var value)) return false;
        address.SetFocus();
        ((ValuePattern)value).SetValue(url);
        Thread.Sleep(80);
        if (!Automation.Compare(AutomationElement.FocusedElement, address)) return false;
        InputInjector.Tap(Native.VK_RETURN);
        return true;
    }

    /// The first text box outside the web page that holds a web address.
    static AutomationElement? AddressBar(AutomationElement window)
    {
        var walker = TreeWalker.ControlViewWalker;
        var queue = new Queue<AutomationElement>([window]);
        for (int seen = 0; queue.Count > 0 && seen < 600; seen++)
        {
            var e = queue.Dequeue();
            var type = e.Current.ControlType;
            if (type == ControlType.Document) continue; // the page itself
            if (type == ControlType.Edit && Host(Value(e)) != null) return e;
            for (var child = walker.GetFirstChild(e); child != null; child = walker.GetNextSibling(child)) queue.Enqueue(child);
        }
        return null;
    }

    static string Value(AutomationElement e) =>
        e.TryGetCurrentPattern(ValuePattern.Pattern, out var p) ? ((ValuePattern)p).Current.Value : "";

    /// "www.youtube.com/results?…" or a full address, as "youtube.com". Null for anything else.
    static string? Host(string address)
    {
        var text = address.Contains("://") ? address : "https://" + address;
        if (address.Contains(' ') || !Uri.TryCreate(text, UriKind.Absolute, out var u) || !u.Host.Contains('.')) return null;
        return u.Host.StartsWith("www.") ? u.Host[4..] : u.Host;
    }

    static bool IsHome(string address) =>
        Uri.TryCreate(address.Contains("://") ? address : "https://" + address, UriKind.Absolute, out var u) && u.AbsolutePath.Length <= 1 && u.Query.Length == 0;
}
