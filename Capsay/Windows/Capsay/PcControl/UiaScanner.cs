using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;

namespace Capsay;

/// Finds controls through UI Automation. Nothing it reads is sent to a model, logged or
/// kept; it is only compared with the label the user said. Call it off the UI thread.
static class UiaScanner
{
    public sealed record Match(AutomationElement Element, string Role, string Text, string Display, int Rank, Rect Box, bool IsVideo = false);

    public sealed record Focus(string? Role, bool IsSecure, bool IsSearch = false, string Name = "");

    sealed record Node(AutomationElement Element, string Role, List<string> Labels, Rect Box, string? Url, bool InWeb, int Order);

    static readonly ControlType[] Clickable =
    [
        ControlType.Button, ControlType.Hyperlink, ControlType.Edit, ControlType.MenuItem, ControlType.CheckBox, ControlType.RadioButton,
        ControlType.ComboBox, ControlType.TabItem, ControlType.ListItem, ControlType.TreeItem, ControlType.SplitButton, ControlType.DataItem,
    ];

    public static string RoleOf(ControlType type) => type.ProgrammaticName.Replace("ControlType.", "").ToLowerInvariant() switch
    {
        "edit" => "edit", "document" => "document", "combobox" => "combo box", "hyperlink" => "link", var other => other,
    };

    public static AutomationElement? Window(IntPtr hWnd)
    {
        try { return AutomationElement.FromHandle(hWnd); } catch { return null; }
    }

    public static Focus FocusNow()
    {
        try
        {
            var element = AutomationElement.FocusedElement;
            if (element == null) return new Focus(null, false);
            return new Focus(RoleOf(element.Current.ControlType), element.Current.IsPassword, element.Current.Name?.StartsWith("search", StringComparison.OrdinalIgnoreCase) == true, element.Current.Name ?? "");
        }
        catch { return new Focus(null, false); }
    }

    /// Best control for `label` in the window.
    public static (Match? match, bool sawWeb) Find(string label, IntPtr hWnd)
    {
        var target = new ClickTarget(label);
        var window = Window(hWnd);
        if (window == null) return (null, false);
        var (nodes, sawWeb) = Collect(window, target.Kind is ClickTarget.Kinds.Video or ClickTarget.Kinds.Result);
        Rect frame;
        try { frame = window.Current.BoundingRectangle; } catch { return (null, sawWeb); }
        return (Choose(target, nodes, frame, sawWeb), sawWeb);
    }

    /// Every usable control in the window, with whether it belongs to a web page.
    static (List<Node>, bool) Collect(AutomationElement window, bool wantUrls)
    {
        var request = new CacheRequest();
        request.Add(AutomationElement.NameProperty);
        request.Add(AutomationElement.ControlTypeProperty);
        request.Add(AutomationElement.BoundingRectangleProperty);
        request.Add(AutomationElement.IsEnabledProperty);
        request.Add(AutomationElement.IsOffscreenProperty);
        request.Add(AutomationElement.HelpTextProperty);
        request.Add(AutomationElement.IsPasswordProperty);
        if (wantUrls) request.Add(ValuePattern.ValueProperty);
        request.TreeScope = TreeScope.Element;

        // Pages and controls in one pass: each search walks the whole window.
        var webAreas = new List<Rect>();
        var condition = new OrCondition(Clickable.Append(ControlType.Document).Select(t => (Condition)new PropertyCondition(AutomationElement.ControlTypeProperty, t)).ToArray());
        AutomationElementCollection found;
        using (request.Activate())
        {
            try { found = window.FindAll(TreeScope.Descendants, condition); }
            catch { return ([], false); }
        }
        foreach (AutomationElement d in found)
            try
            {
                if ((ControlType)d.GetCachedPropertyValue(AutomationElement.ControlTypeProperty) != ControlType.Document) continue;
                var r = (Rect)d.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty);
                if (!r.IsEmpty && r.Width > 50 && r.Height > 50) webAreas.Add(r);
            }
            catch (Exception e) when (e is ElementNotAvailableException or InvalidOperationException) { }
        var nodes = new List<Node>();
        int order = 0;
        foreach (AutomationElement e in found)
        {
            if (++order > 8000) break;
            try
            {
                if (!(bool)e.GetCachedPropertyValue(AutomationElement.IsEnabledProperty)) continue;
                var type = (ControlType)e.GetCachedPropertyValue(AutomationElement.ControlTypeProperty);
                if (type == ControlType.Document) continue;
                var box = (Rect)e.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty);
                var labels = new List<string>();
                foreach (var p in new[] { AutomationElement.NameProperty, AutomationElement.HelpTextProperty })
                    if (e.GetCachedPropertyValue(p) is string s && s.Trim().Length > 0) labels.Add(s.Trim());
                string? url = null;
                if (wantUrls && type == ControlType.Hyperlink && e.GetCachedPropertyValue(ValuePattern.ValueProperty, true) is string v && v.StartsWith("http")) url = v;
                if (type == ControlType.Edit && labels.Count == 0) labels.Add("text field");
                if (labels.Count == 0) continue;
                var center = new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
                var inWeb = webAreas.Any(a => a.Contains(center));
                nodes.Add(new Node(e, RoleOf(type), labels, box, url, inWeb, order));
            }
            catch (ElementNotAvailableException) { }
            catch (InvalidOperationException) { }
        }
        return (nodes, webAreas.Count > 0 && nodes.Any(n => n.InWeb));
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
            // Rows are compared within a few pixels, so side-by-side tiles count left to right.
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
            // A thumbnail's own label can be just its length; its title link says more.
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
            // On a web page, the browser's own buttons count only when named exactly.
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
    public static bool Invoke(AutomationElement element)
    {
        try
        {
            if (element.TryGetCurrentPattern(InvokePattern.Pattern, out var invoke)) { ((InvokePattern)invoke).Invoke(); return true; }
            if (element.TryGetCurrentPattern(TogglePattern.Pattern, out var toggle)) { ((TogglePattern)toggle).Toggle(); return true; }
            if (element.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var select)) { ((SelectionItemPattern)select).Select(); return true; }
            if (element.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out var expand)) { ((ExpandCollapsePattern)expand).Expand(); return true; }
        }
        catch { }
        return false;
    }

    /// The address shown in a browser's address bar, made into a full URL.
    public static string BrowserUrl(AutomationElement window)
    {
        try
        {
            // Names and values come back with the search, not one question per field.
            var request = new CacheRequest();
            request.Add(AutomationElement.NameProperty);
            request.Add(ValuePattern.ValueProperty);
            AutomationElementCollection edits;
            using (request.Activate())
                edits = window.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit));
            foreach (AutomationElement e in edits)
                if (Address(e.GetCachedPropertyValue(AutomationElement.NameProperty) as string, e.GetCachedPropertyValue(ValuePattern.ValueProperty, true) as string) is { } url) return url;
        }
        catch { }
        return "";
    }

    /// The full URL in a field, when its name says it is the address bar.
    static string? Address(string? label, string? held)
    {
        var name = (label ?? "").ToLowerInvariant();
        if (!name.Contains("address") && !name.Contains("search or enter") && !name.Contains("enter address") && !name.Contains("url")) return null;
        var value = (held ?? "").Trim();
        if (value.Length == 0 || value.Contains(' ')) return null;
        return value.Contains("://") ? value : "https://" + value;
    }

    /// The address the page itself reports, which changes only once it has loaded; "" when it doesn't say.
    public static string PageUrl(IntPtr hWnd)
    {
        try
        {
            var request = new CacheRequest();
            request.Add(ValuePattern.ValueProperty);
            using (request.Activate())
                return Window(hWnd)?.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document))
                    ?.GetCachedPropertyValue(ValuePattern.ValueProperty, true) as string ?? "";
        }
        catch { return ""; }
    }

    /// Whether the cursor is in a text field that belongs to the web page, not to the browser.
    public static bool IsInPageField()
    {
        try
        {
            var at = AutomationElement.FocusedElement;
            if (at == null || at.Current.ControlType != ControlType.Edit) return false;
            for (int i = 0; i < 60 && at != null; i++)
            {
                at = TreeWalker.ControlViewWalker.GetParent(at);
                if (at?.Current.ControlType == ControlType.Document) return true;
            }
        }
        catch { }
        return false;
    }

    /// The line of the calculator the cursor is in, as Desmos reads it out; null when it is in none.
    public static string? GraphLine()
    {
        try { return IsInPageField() && AutomationElement.FocusedElement?.Current.Name is { } name && GraphChange.Line(name) != null ? name : null; } catch { return null; }
    }

    /// Every line of the calculator in front, from the top.
    public static List<(string Name, AutomationElement Field)> GraphLines()
    {
        var found = new List<(string, AutomationElement)>();
        try
        {
            var page = Window(Native.GetForegroundWindow())?.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document));
            if (page == null) return found;
            foreach (AutomationElement field in page.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit)))
                if (field.Current.Name is { } name && GraphChange.Line(name) != null) found.Add((name, field));
        }
        catch { }
        return found;
    }

    public static bool SetFocus(AutomationElement element) { try { element.SetFocus(); return true; } catch { return false; } }

    /// Moves a window to a frame, in physical pixels.
    public static void Place(IntPtr hWnd, Native.RECT target)
    {
        if (Native.IsZoomed(hWnd) || Native.IsIconic(hWnd)) Native.ShowWindow(hWnd, Native.SW_RESTORE);
        Native.GetWindowRect(hWnd, out var outer);
        var frame = Native.FrameOf(hWnd);
        // Windows 10 and 11 draw invisible resize borders outside the visible frame.
        int left = frame.Left - outer.Left, top = frame.Top - outer.Top, right = outer.Right - frame.Right, bottom = outer.Bottom - frame.Bottom;
        Native.SetWindowPos(hWnd, IntPtr.Zero, target.Left - left, target.Top - top, target.Width + left + right, target.Height + top + bottom,
            Native.SWP_NOZORDER | Native.SWP_NOACTIVATE);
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

    static readonly ControlType[] TaskControls =
    [
        ControlType.Button, ControlType.Hyperlink, ControlType.Edit, ControlType.MenuItem, ControlType.CheckBox, ControlType.RadioButton,
        ControlType.ComboBox, ControlType.TabItem, ControlType.ListItem, ControlType.TreeItem, ControlType.SplitButton, ControlType.DataItem,
        ControlType.Text, ControlType.Document,
    ];

    /// One pass over a window for a task step: controls and text together, in reading order,
    /// only what is on screen (most of a long page is not). Call it off the UI thread.
    public static Snapshot Snap(IntPtr hWnd, bool browser)
    {
        var shot = new Snapshot();
        var window = Window(hWnd);
        if (window == null) return shot;
        try
        {
            shot.Window = window.Current.BoundingRectangle;
            shot.Title = window.Current.Name ?? "";
        }
        catch { return shot; }

        var request = new CacheRequest();
        foreach (var p in new AutomationProperty[] { AutomationElement.NameProperty, AutomationElement.ControlTypeProperty, AutomationElement.BoundingRectangleProperty,
                     AutomationElement.IsEnabledProperty, AutomationElement.HelpTextProperty, AutomationElement.IsPasswordProperty,
                     AutomationElement.HasKeyboardFocusProperty, ValuePattern.ValueProperty, ScrollPattern.VerticallyScrollableProperty,
                     ScrollPattern.VerticalScrollPercentProperty })
            request.Add(p);
        request.TreeScope = TreeScope.Element;
        var condition = new AndCondition(
            new PropertyCondition(AutomationElement.IsOffscreenProperty, false),
            new OrCondition(TaskControls.Select(t => (Condition)new PropertyCondition(AutomationElement.ControlTypeProperty, t)).ToArray()));
        AutomationElementCollection found;
        using (request.Activate())
        {
            try { found = window.FindAll(TreeScope.Descendants, condition); }
            catch { return shot; }
        }
        // A little beyond the window, so a control half in view still counts.
        var visible = shot.Window;
        visible.Inflate(40, 40);
        var webAreas = new List<Rect>();
        var lastPiece = "";
        int order = 0;
        foreach (AutomationElement e in found)
        {
            if (++order > 4000) break;
            try
            {
                var type = (ControlType)e.GetCachedPropertyValue(AutomationElement.ControlTypeProperty);
                var box = (Rect)e.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty);
                if (box.IsEmpty || box.Width < 1 || box.Height < 1 || !visible.IntersectsWith(box)) continue;
                var name = Text.Collapse(e.GetCachedPropertyValue(AutomationElement.NameProperty) as string ?? "");
                if (type == ControlType.Document)
                {
                    if (box.Width > 50 && box.Height > 50) webAreas.Add(box);
                    if (e.GetCachedPropertyValue(ScrollPattern.VerticallyScrollableProperty, true) is true
                        && e.GetCachedPropertyValue(ScrollPattern.VerticalScrollPercentProperty, true) is double percent && percent >= 0)
                    {
                        shot.MoreBelow |= percent < 99;
                        shot.MoreAbove |= percent > 1;
                    }
                    continue;
                }
                var center = new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
                var inWeb = webAreas.Any(a => a.Contains(center));
                if (type == ControlType.Text)
                {
                    // Words on the page, in reading order; repeats (a label read twice) dropped.
                    if (name.Length > 0 && name != lastPiece && !(bool)e.GetCachedPropertyValue(AutomationElement.IsPasswordProperty)) { shot.Pieces.Add(name); lastPiece = name; }
                    continue;
                }
                if (!(bool)e.GetCachedPropertyValue(AutomationElement.IsEnabledProperty)) continue;
                var labels = new List<string>();
                if (name.Length > 0) labels.Add(name);
                if (e.GetCachedPropertyValue(AutomationElement.HelpTextProperty) is string help && Text.Collapse(help) is { Length: > 0 } h && h != name) labels.Add(h);
                if (browser && shot.Url.Length == 0 && type == ControlType.Edit && !inWeb)
                    shot.Url = Address(name, e.GetCachedPropertyValue(ValuePattern.ValueProperty, true) as string) ?? "";
                var isPassword = (bool)e.GetCachedPropertyValue(AutomationElement.IsPasswordProperty);
                string? value = null;
                if (!isPassword && e.GetCachedPropertyValue(ValuePattern.ValueProperty, true) is string v && v.Length > 0) value = Text.Collapse(v);
                string? url = type == ControlType.Hyperlink && value != null && value.StartsWith("http") ? value : null;
                if (url != null) value = null;
                if (labels.Count == 0 && (type == ControlType.Edit || type == ControlType.ComboBox)) labels.Add(isPassword ? "password field" : "text field");
                if (labels.Count == 0) continue;
                shot.Controls.Add(new TaskNode(e, RoleOf(type), labels, box, url, inWeb, order)
                {
                    Value = value is { Length: > 60 } ? value[..60] : value,
                    Focused = (bool)e.GetCachedPropertyValue(AutomationElement.HasKeyboardFocusProperty),
                    IsPassword = isPassword,
                });
            }
            catch (ElementNotAvailableException) { }
            catch (InvalidOperationException) { }
        }
        // Full screen hides the address bar from the pass above.
        if (browser && shot.Url.Length == 0) shot.Url = BrowserUrl(window);
        // On a web page, the browser's own toolbar is noise: keep only its address field and the page.
        if (webAreas.Count > 0 && shot.Controls.Any(c => c.InWeb))
            shot.Controls = shot.Controls.Where(c => c.InWeb || c.Role is "edit" or "combo box" && c.Labels[0].Contains("address", StringComparison.OrdinalIgnoreCase)).ToList();
        return shot;
    }

    /// The name of whatever is at a point, so the safety rules can judge a click there.
    public static string? LabelAt(Point point)
    {
        try
        {
            var element = AutomationElement.FromPoint(point);
            foreach (var text in new[] { element.Current.Name, element.Current.HelpText })
                if (!string.IsNullOrWhiteSpace(text)) return text.Length > 80 ? text[..80] : text;
        }
        catch { }
        return null;
    }
}
