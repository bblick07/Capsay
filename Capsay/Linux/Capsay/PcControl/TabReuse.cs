using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Capsay;

/// Uses a tab that is already on the site instead of opening another: "go to YouTube" switches to the
/// YouTube tab, and a search on the site in front stays in that tab. Reads the browser through AT-SPI:
/// the address bar for the tab in front, titles for the others. Call it off the UI thread.
static class TabReuse
{
    /// False when nothing fits or the browser can't be read, so the page opens normally.
    public static bool Try(IntPtr hWnd, Uri url, string label, bool exact = false)
    {
        var window = UiaScanner.Window(hWnd);
        if (window == null) return false;
        var address = AtSpi.Call("address", new { frame = window.Id }, 3000);
        var value = (string?)address?["value"] ?? "";
        var onSite = address != null && Host(value) == Host(url.AbsoluteUri);
        if (url.AbsolutePath.Length <= 1 && url.Query.Length == 0)
        {
            if (onSite && IsHome(value)) return true;
            var tabs = Tabs(window);
            var titles = tabs.Select(t => Regex.Replace(t.Name, @"^\(\d+\+?\)\s*", "").Split(" - Memory usage")[0].Trim()).ToList();
            int i = titles.FindIndex(t => t.Equals(label, StringComparison.OrdinalIgnoreCase));
            if (i < 0 && !onSite && !exact) i = titles.FindIndex(t => t.EndsWith(" - " + label, StringComparison.OrdinalIgnoreCase) || t.EndsWith(" — " + label, StringComparison.OrdinalIgnoreCase));
            if (i >= 0) return UiaScanner.Invoke(tabs[i].Element);
        }
        return onSite && Navigate(new AutomationElement((int)address!["id"]!), url.AbsoluteUri);
    }

    /// Puts a tab on that site in front, judged by the address bar and then the titles. False when there is none.
    public static bool Show(IntPtr hWnd, Uri url, string label)
    {
        var window = UiaScanner.Window(hWnd);
        if (window == null) return false;
        if (AtSpi.Call("address", new { frame = window.Id }, 3000) is { } address && Host((string?)address["value"] ?? "") == Host(url.AbsoluteUri)) return true;
        var tab = Tabs(window).LastOrDefault(t => t.Name.Contains(label, StringComparison.OrdinalIgnoreCase));
        return tab != null && UiaScanner.Invoke(tab.Element);
    }

    sealed record Tab(AutomationElement Element, string Name);

    static List<Tab> Tabs(AutomationElement window) =>
        AtSpi.Call("tabs", new { frame = window.Id }, 3000) is JsonArray list
            ? list.Select(t => new Tab(new AutomationElement((int)t!["id"]!), (string?)t["name"] ?? "")).ToList()
            : [];

    /// Sets the whole address at once, so autocomplete can't add to it, then presses Enter there.
    static bool Navigate(AutomationElement address, string url)
    {
        if (!UiaScanner.SetFocus(address) || !UiaScanner.SetText(address, url)) return false;
        Thread.Sleep(80);
        InputInjector.Tap(Native.VK_RETURN);
        return true;
    }

    static string? Host(string address)
    {
        var text = address.Contains("://") ? address : "https://" + address;
        if (address.Contains(' ') || !Uri.TryCreate(text, UriKind.Absolute, out var u) || !u.Host.Contains('.')) return null;
        return u.Host.StartsWith("www.") ? u.Host[4..] : u.Host;
    }

    static bool IsHome(string address) =>
        Uri.TryCreate(address.Contains("://") ? address : "https://" + address, UriKind.Absolute, out var u) && u.AbsolutePath.Length <= 1 && u.Query.Length == 0;
}
