using System.Diagnostics;
using System.Text.Json.Nodes;
using System.Windows;

namespace Capsay;

/// Finds controls through the accessibility tree (AT-SPI). Nothing it reads is sent to a model,
/// logged or kept; it is only compared with the label the user said. Call it off the UI thread.
static class UiaScanner
{
    public sealed record Match(AutomationElement Element, string Role, string Text, string Display, int Rank, Rect Box, bool IsVideo = false);

    public sealed record Focus(string? Role, bool IsSecure, bool IsSearch = false, string Name = "");

    sealed record Node(AutomationElement Element, string Role, List<string> Labels, Rect Box, string? Url, bool InWeb, int Order);

    /// The accessibility frame of a window.
    public static AutomationElement? Window(IntPtr hWnd)
    {
        if (hWnd == IntPtr.Zero) return null;
        var frame = AtSpi.Frame(Native.ProcessOf(hWnd), Native.TitleOf(hWnd));
        return frame == null ? null : new AutomationElement(frame.Id);
    }

    static Rect FrameBox(IntPtr hWnd, AutomationElement window)
    {
        var f = Native.FrameOf(hWnd);
        if (f.Width > 0) return new Rect(f.Left, f.Top, f.Width, f.Height);
        return AtSpi.Rect(AtSpi.Call("extents", new { id = window.Id }));
    }

    public static Focus FocusNow()
    {
        var r = AtSpi.Call("focused", timeoutMs: 1500);
        return new Focus((string?)r?["role"], r?["password"]?.GetValue<bool>() ?? false, Name: (string?)r?["name"] ?? "");
    }

    static List<string> Labels(JsonNode n) => n["labels"] is JsonArray a ? a.Select(x => (string)x!).ToList() : [];

    /// Best control for `label` in the window.
    public static (Match? match, bool sawWeb) Find(string label, IntPtr hWnd)
    {
        var target = new ClickTarget(label);
        var window = Window(hWnd);
        if (window == null) return (null, false);
        var (nodes, sawWeb) = Collect(window, target.Kind is ClickTarget.Kinds.Video or ClickTarget.Kinds.Result);
        return (Choose(target, nodes, FrameBox(hWnd, window), sawWeb), sawWeb);
    }

    static (List<Node>, bool) Collect(AutomationElement window, bool wantUrls)
    {
        var r = AtSpi.Call("collect", new { frame = window.Id, urls = wantUrls }, 9000);
        if (r == null) return ([], false);
        var nodes = new List<Node>();
        foreach (var n in r["nodes"]!.AsArray())
        {
            var labels = Labels(n!);
            if (labels.Count == 0) continue;
            nodes.Add(new Node(new AutomationElement((int)n!["id"]!), (string)n["role"]!, labels, AtSpi.Rect(n["box"]), (string?)n["url"], (bool)n["web"]!, (int)n["order"]!));
        }
        return (nodes, (r["web"]?.GetValue<bool>() ?? false) && nodes.Any(n => n.InWeb));
    }

    static Match? Choose(ClickTarget target, List<Node> all, Rect window, bool hasWeb)
    {
        var nodes = all.Where(n => !n.Box.IsEmpty && n.Box.Width >= 1 && n.Box.Height >= 1).ToList();
        bool Hidden(Node n) => !window.Contains(new Point(n.Box.X + n.Box.Width / 2, n.Box.Y + n.Box.Height / 2));
        Match Make(Node n, string shown, int rank) => new(n.Element, n.Role, string.Join(" | ", n.Labels), shown, rank, n.Box,
            n.Role == "link" && ClickTarget.VideoKey(n.Url ?? "") != null);

        if (target.Kind is ClickTarget.Kinds.Video or ClickTarget.Kinds.Result)
        {
            // Counted as a person would: what is on screen now, from the top.
            var seen = new HashSet<string>();
            // Whatever a "Watch" button plays is an ad.
            var ads = nodes.Where(n => n.InWeb && n.Url != null && n.Labels.Any(l => l.Trim().Equals("watch", StringComparison.OrdinalIgnoreCase)))
                .Select(n => ClickTarget.VideoKey(n.Url!)).OfType<string>().ToHashSet();
            var items = nodes.Where(n => n.InWeb && n.Role == "link" && !Hidden(n) && n.Box.Width > 20 && n.Url != null)
                .Where(n => target.Kind == ClickTarget.Kinds.Video
                    ? ClickTarget.VideoKey(n.Url!) is { } video && !ads.Contains(video)
                    : n.Labels[0].Length > 12 && !IsSearchEngineLink(n.Url!))
                .OrderBy(n => n.Box.Y).ThenBy(n => n.Box.X)
                .ToList();
            items.Sort((a, b) => Math.Abs(a.Box.Y - b.Box.Y) > 12 ? a.Box.Y.CompareTo(b.Box.Y) : a.Box.X.CompareTo(b.Box.X));
            items = items.Where(n => seen.Add(target.Kind == ClickTarget.Kinds.Video ? ClickTarget.VideoKey(n.Url!)! : n.Url!)).ToList();
            if (target.Topic.Length > 0)
            {
                // Videos whose title mentions it come first; if none say so, the first video will do.
                var matching = items.Where(n =>
                {
                    var key = ClickTarget.VideoKey(n.Url!);
                    var title = Text.Normalize(string.Join(" ", nodes.Where(m => m.Url != null && ClickTarget.VideoKey(m.Url) == key).SelectMany(m => m.Labels)));
                    return target.Topic.All(title.Contains);
                }).ToList();
                if (matching.Count > 0) items = matching;
            }
            var i = target.Index < 0 ? items.Count - 1 : target.Index;
            if (i < 0 || i >= items.Count) return null;
            var key = ClickTarget.VideoKey(items[i].Url!);
            var titled = key == null ? items[i]
                : nodes.Where(n => n.Url != null && ClickTarget.VideoKey(n.Url) == key && !Hidden(n)).MaxBy(n => n.Labels[0].Length) ?? items[i];
            return Make(titled, titled.Labels[0], 0);
        }

        (Match match, (int, int, int))? best = null;
        foreach (var node in nodes)
        {
            if (target.Kind == ClickTarget.Kinds.Input && !ActionPolicy.IsTextRole(node.Role)) continue;
            (int rank, int variant, string label)? found = null;
            for (int variant = 0; variant < target.Wanted.Count; variant++)
                foreach (var label in node.Labels)
                    if (ClickTarget.Rank(label, target.Wanted[variant]) is int r && (found == null || (r, variant).CompareTo((found.Value.rank, found.Value.variant)) < 0))
                        found = (r, variant, label);
            if (found == null) continue;
            var chrome = hasWeb && !node.InWeb;
            if (chrome && found.Value.rank > 0) continue;
            var key = (found.Value.rank * 10 + (chrome ? 25 : 0) + (Hidden(node) ? 3 : 0) + found.Value.variant, found.Value.label.Length, node.Order);
            if (best == null || key.CompareTo(best.Value.Item2) < 0) best = (Make(node, found.Value.label, found.Value.rank), key);
        }
        return best?.match;
    }

    static bool IsSearchEngineLink(string url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var u) && (u.Host.Contains("google.") || u.Host.Contains("bing.com") || u.Host.EndsWith("gstatic.com") || u.Host.Contains("googleadservices"));

    /// Whether the page in front has a button whose label passes the test.
    public static bool HasWebButton(IntPtr hWnd, Func<string, bool> test)
    {
        var window = Window(hWnd);
        if (window == null) return false;
        var (nodes, _) = Collect(window, false);
        return nodes.Any(n => n.InWeb && n.Role == "button" && n.Labels.Any(test));
    }

    /// Presses a control without moving the pointer, if it supports that.
    public static bool Invoke(AutomationElement element) => AtSpi.Call("invoke", new { id = element.Id })?.GetValue<bool>() ?? false;

    public static bool SetFocus(AutomationElement element) => AtSpi.Call("focus", new { id = element.Id })?.GetValue<bool>() ?? false;

    /// Sets a text field's contents directly; true when it then holds exactly that.
    public static bool SetText(AutomationElement element, string text) => AtSpi.Call("settext", new { id = element.Id, text })?.GetValue<bool>() ?? false;

    public static Rect Bounds(AutomationElement element) => AtSpi.Rect(AtSpi.Call("extents", new { id = element.Id }));

    public static bool ScrollIntoView(AutomationElement element) => AtSpi.Call("scrollto", new { id = element.Id })?.GetValue<bool>() ?? false;

    /// The address of the page shown, made into a full URL.
    public static string BrowserUrl(AutomationElement window) => (string?)AtSpi.Call("url", new { frame = window.Id }) ?? "";

    /// The address the page itself reports, which changes only once it has loaded; "" when it doesn't say.
    public static string PageUrl(IntPtr hWnd) => Window(hWnd) is { } window ? (string?)AtSpi.Call("docurl", new { frame = window.Id }) ?? "" : "";

    /// Whether the cursor is in a text field that belongs to the web page, not to the browser.
    public static bool IsInPageField() => AtSpi.Call("inpage", timeoutMs: 1500)?.GetValue<bool>() ?? false;

    /// The line of the calculator the cursor is in, as Desmos reads it out; null when it is in none.
    public static string? GraphLine() => (string?)AtSpi.Call("graphline", timeoutMs: 1500) is { Length: > 0 } name && GraphChange.Line(name) != null ? name : null;

    /// Every line of the calculator in front, from the top.
    public static List<(string Name, AutomationElement Field)> GraphLines()
    {
        if (Window(Native.GetForegroundWindow()) is not { } window || AtSpi.Call("graphlines", new { frame = window.Id }) is not JsonArray all) return [];
        return all.Select(n => ((string?)n?["name"] ?? "", new AutomationElement(n!["id"]!.GetValue<int>()))).Where(l => GraphChange.Line(l.Item1) != null).ToList();
    }

    public static Stopwatch Clock() => Stopwatch.StartNew();

    // Task snapshots

    /// A control a task step can point at. `Element` is null for words read off the screen by
    /// text recognition, which are clicked where they are.
    public sealed record TaskNode(AutomationElement? Element, string Role, List<string> Labels, Rect Box, string? Url, bool InWeb, int Order)
    {
        public string? Value { get; init; }
        public bool Focused { get; init; }
        public bool IsPassword { get; init; }
    }

    /// What a task step sees: the visible controls, the visible text, the page address.
    public sealed class Snapshot
    {
        public Rect Window;
        public List<TaskNode> Controls = [];
        public List<string> Pieces = [];
        public string Url = "", Title = "";
        public bool MoreBelow, MoreAbove;
    }

    /// One pass over a window for a task step: controls and text together, in reading order,
    /// only what is on screen. Call it off the UI thread.
    public static Snapshot Snap(IntPtr hWnd, bool browser)
    {
        var shot = new Snapshot();
        var window = Window(hWnd);
        if (window == null) return shot;
        var r = AtSpi.Call("snap", new { frame = window.Id }, 10000);
        if (r == null) return shot;
        var f = Native.FrameOf(hWnd);
        shot.Window = f.Width > 0 ? new Rect(f.Left, f.Top, f.Width, f.Height) : AtSpi.Rect(r["box"]);
        shot.Title = (string?)r["title"] ?? "";
        shot.Url = browser ? (string?)r["url"] ?? "" : "";
        shot.MoreBelow = r["below"]?.GetValue<bool>() ?? false;
        shot.MoreAbove = r["above"]?.GetValue<bool>() ?? false;
        foreach (var p in r["pieces"]!.AsArray()) shot.Pieces.Add((string)p!);
        foreach (var n in r["controls"]!.AsArray())
        {
            var labels = Labels(n!).Select(Text.Collapse).Where(l => l.Length > 0).ToList();
            if (labels.Count == 0) continue;
            var value = (string?)n!["value"];
            shot.Controls.Add(new TaskNode(new AutomationElement((int)n["id"]!), (string)n["role"]!, labels, AtSpi.Rect(n["box"]), (string?)n["url"], (bool)n["web"]!, (int)n["order"]!)
            {
                Value = value is { Length: > 60 } ? value[..60] : value,
                Focused = n["focused"]?.GetValue<bool>() ?? false,
                IsPassword = n["password"]?.GetValue<bool>() ?? false,
            });
        }
        // On a web page, the browser's own toolbar is noise: keep only its address field and the page.
        if ((r["webpage"]?.GetValue<bool>() ?? false) && shot.Controls.Any(c => c.InWeb))
            shot.Controls = shot.Controls.Where(c => c.InWeb || c.Role is "edit" or "combo box" && c.Labels[0].Contains("address", StringComparison.OrdinalIgnoreCase)).ToList();
        return shot;
    }

    /// The name of whatever is at a point, so the safety rules can judge a click there.
    public static string? LabelAt(Point point) => (string?)AtSpi.Call("at", new { x = (int)point.X, y = (int)point.Y }, 2000);
}
