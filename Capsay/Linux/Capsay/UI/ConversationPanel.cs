using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Capsay;

/// The Ask AI chat: a thin, see-through column of bubbles down the right of the screen. It never
/// takes focus from the app you are working in, and clicks pass through its empty space.
sealed class ConversationPanel
{
    readonly ConversationModel model;
    readonly Window window;
    readonly StackPanel list = new(), buttons;
    readonly ScrollViewer scroll;
    readonly TextBlock statusText, emptyHint;
    readonly Ellipse statusDot;
    readonly Rectangle[] bars = new Rectangle[4];
    readonly Border confirmation, statusPill, hintBubble;
    readonly TextBlock confirmQuestion, confirmHeard;
    readonly Action<bool> pcLit, speakLit, handsFreeLit;
    readonly Dictionary<Guid, (TextBlock text, Border box)> bubbles = [];
    readonly DispatcherTimer meter = new() { Interval = TimeSpan.FromMilliseconds(50) };
    const double ColumnWidth = 320;
    readonly TextBlock ollamaStatus;
    readonly Control ollamaInstall, ollamaCancel;
    readonly Border ollamaCard;
    bool renderQueued, taskRunning, clickThrough;
    double phase;

    public Action<bool> ToggleHandsFree = _ => { };

    public ConversationPanel(ConversationModel model, Action onClose)
    {
        this.model = model;
        var settings = Settings.Shared;

        var (pc, pcOn) = Theme.Circle(Theme.Icons.Pointer, "PC Control", () => settings.PcControl = !settings.PcControl);
        var (speak, speakOn) = Theme.Circle(Theme.Icons.Speaker, "Speak replies", () => model.SpeakReplies = !model.SpeakReplies);
        var (hands, handsOn) = Theme.Circle(Theme.Icons.Mic, "Hands-free", () => ToggleHandsFree(!model.HandsFree));
        (pcLit, speakLit, handsFreeLit) = (pcOn, speakOn, handsOn);
        buttons = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 12, 12, 0),
            Children = { pc, speak, hands, Theme.Circle(Theme.Icons.Trash, "Clear conversation", () => model.Clear()).Button, Theme.Circle(Theme.Icons.Close, "Close", onClose).Button },
        };

        emptyHint = Theme.Label($"Hold {Hotkeys.Name} and ask anything, or tell me to do something.", 13, Theme.Muted);
        hintBubble = Floating(emptyHint, Theme.Raised, HorizontalAlignment.Right);
        list.Children.Add(hintBubble);

        confirmQuestion = Theme.Label("", 13, weight: FontWeight.SemiBold);
        confirmHeard = Theme.Label("", 12, Theme.Muted);
        var hint = Theme.Label($"Or hold {Hotkeys.Name} and say yes or no.", 11, Theme.Muted);
        hint.Margin = new Thickness(0, 4, 0, 0);
        var confirmButtons = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0), Spacing = 8,
            Children = { Theme.Button("Cancel", () => model.ResolveConfirmation(false)), Theme.Button("Confirm", () => model.ResolveConfirmation(true), primary: true) },
        };
        confirmation = new Border
        {
            Margin = new Thickness(0, 6, 0, 4), Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(16),
            Background = Theme.Brush(Theme.Glass, 0.97), BorderBrush = Theme.Brush(Theme.Blue, 0.8), BorderThickness = new Thickness(1.5), BoxShadow = Theme.Shadow,
            Child = new StackPanel { Children = { confirmQuestion, hint, confirmHeard, confirmButtons } }, IsVisible = false,
        };
        list.Children.Add(confirmation);

        // Ollama is missing: a button gets it.
        ollamaStatus = Theme.Label("", 12.5);
        ollamaInstall = Theme.Button("Install Ollama", OllamaInstaller.Start, primary: true);
        ollamaCancel = Theme.Button("Cancel", OllamaInstaller.Cancel);
        foreach (var b in new Control[] { ollamaInstall, ollamaCancel }) { b.HorizontalAlignment = HorizontalAlignment.Right; b.Margin = new Thickness(0, 10, 0, 0); }
        ollamaCard = new Border
        {
            Margin = new Thickness(0, 6, 0, 4), Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(16),
            Background = Theme.Brush(Theme.Glass, 0.97), BorderBrush = Theme.Brush(Theme.Blue, 0.8), BorderThickness = new Thickness(1.5), BoxShadow = Theme.Shadow,
            Child = new StackPanel { Children = { ollamaStatus, ollamaInstall, ollamaCancel } }, IsVisible = false,
        };
        list.Children.Add(ollamaCard);
        OllamaInstaller.Changed += QueueRender;
        OllamaInstaller.Installed += model.ModelChanged;
        scroll = new ScrollViewer
        {
            Content = list, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(8, 0, 12, 0), Focusable = false, VerticalAlignment = VerticalAlignment.Bottom,
        };

        statusDot = new Ellipse { Width = 7, Height = 7, Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
        statusText = Theme.Label("", 12, Theme.Muted);
        statusText.VerticalAlignment = VerticalAlignment.Center;
        var meterPanel = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        for (int i = 0; i < bars.Length; i++)
        {
            bars[i] = new Rectangle { Width = 3, Height = 3, RadiusX = 1.5, RadiusY = 1.5, Fill = Theme.Brush(Theme.Listening), Margin = new Thickness(1, 0, 1, 0), VerticalAlignment = VerticalAlignment.Center };
            meterPanel.Children.Add(bars[i]);
        }
        statusPill = Floating(new StackPanel { Orientation = Orientation.Horizontal, Children = { statusDot, statusText, meterPanel } }, Theme.Glass, HorizontalAlignment.Right);

        var foot = new StackPanel { Margin = new Thickness(8, 0, 12, 8), Children = { statusPill } };
        var column = new DockPanel { LastChildFill = true };
        DockPanel.SetDock(buttons, Dock.Top);
        DockPanel.SetDock(foot, Dock.Bottom);
        column.Children.Add(buttons);
        column.Children.Add(foot);
        column.Children.Add(scroll);

        window = OwnWindows.Overlay("Capsay Ask AI");
        window.Width = ColumnWidth;
        window.Content = column;
        ScreenGrab.Exclude(window);
        window.LayoutUpdated += (_, _) => UpdateClickable();
        scroll.ScrollChanged += (_, _) => UpdateClickable();
        meter.Tick += (_, _) => Animate();
        model.Changed += QueueRender;
        settings.Watch(nameof(Settings.PanelBacking), Paint);
        settings.Watch(nameof(Settings.PcControl), QueueRender);
        Paint();
    }

    /// Only the bubbles and buttons take clicks; the rest of the column lets them through.
    void UpdateClickable()
    {
        if (!window.IsVisible) return;
        if (clickThrough) { OwnWindows.SetClickable(window, []); return; }
        var controls = new List<Control> { buttons, statusPill };
        var view = OwnWindows.Areas(window, [scroll]);
        var areas = OwnWindows.Areas(window, controls);
        if (view.Count == 1)
        {
            var v = view[0];
            foreach (var a in OwnWindows.Areas(window, list.Children.OfType<Control>()))
            {
                int top = Math.Max(a.Y, v.Y), bottom = Math.Min(a.Y + a.Height, v.Y + v.Height);
                if (bottom > top) areas.Add((a.X, top, a.Width, bottom - top));
            }
        }
        OwnWindows.SetClickable(window, areas);
    }

    void Paint() => list.Opacity = 0.85 + 0.15 * Settings.Shared.PanelBacking;

    public bool IsVisible => window.IsVisible;

    /// While a task runs, the task's own buttons take this corner.
    public bool TaskRunning
    {
        set
        {
            taskRunning = value;
            buttons.IsVisible = !value;
        }
    }

    public void Show()
    {
        if (!window.IsVisible)
        {
            var area = FloatingHud.WorkArea();
            var scale = Monitors.At((int)area.X + 1, (int)area.Y + 1).Scale;
            window.Height = area.Height / scale;
            window.Position = new PixelPoint((int)(area.Right - ColumnWidth * scale), (int)area.Y);
            window.Show();
            scroll.ScrollToEnd();
        }
        meter.Start();
        Render();
    }

    public void Hide()
    {
        meter.Stop();
        window.Hide();
    }

    /// While Capsay drives the pointer, clicks go through the panel to the app beneath.
    public void SetClickThrough(bool on)
    {
        clickThrough = on;
        UpdateClickable();
    }

    readonly ChatMessage ghost = new() { Role = ChatMessage.Roles.User };

    void QueueRender()
    {
        if (renderQueued) return;
        renderQueued = true;
        Dispatcher.UIThread.Post(() => { renderQueued = false; Render(); }, DispatcherPriority.Background);
    }

    void Render()
    {
        var settings = Settings.Shared;
        pcLit(settings.PcControl);
        speakLit(model.SpeakReplies);
        handsFreeLit(model.HandsFree);

        hintBubble.IsVisible = model.Messages.Count == 0 && !taskRunning;
        // Only the last five stay on screen; the words being said now are the newest.
        var shown = model.Messages.AsEnumerable();
        if (model.LiveWords.Length > 0) { ghost.Text = model.LiveWords; shown = shown.Append(ghost); }
        shown = shown.TakeLast(5).ToList();
        var live = shown.Select(m => m.Id).ToHashSet();
        foreach (var gone in bubbles.Keys.Where(id => !live.Contains(id)).ToList())
        {
            list.Children.Remove(bubbles[gone].box);
            bubbles.Remove(gone);
        }
        var atBottom = scroll.Offset.Y >= scroll.Extent.Height - scroll.Viewport.Height - 4;
        foreach (var m in shown)
        {
            if (bubbles.TryGetValue(m.Id, out var existing)) { if (existing.text.Text != m.Text) existing.text.Text = m.Text; continue; }
            var (box, text) = Bubble(m);
            if (m == ghost) box.Opacity = 0.65;
            list.Children.Insert(list.Children.IndexOf(confirmation), box);
            bubbles[m.Id] = (text, box);
        }
        if (atBottom || model.Pending != null) Dispatcher.UIThread.Post(scroll.ScrollToEnd, DispatcherPriority.Background);

        if (model.Pending is { } pending)
        {
            confirmQuestion.Text = pending.Question;
            confirmHeard.Text = model.UnclearAnswer is string heard ? $"Heard \"{heard}\". Say yes or no, or click." : "";
            confirmHeard.IsVisible = model.UnclearAnswer != null;
            confirmation.IsVisible = true;
        }
        else confirmation.IsVisible = false;

        // The button for getting Ollama, only while it is missing.
        ollamaCard.IsVisible = OllamaInstaller.Offer;
        ollamaStatus.Text = OllamaInstaller.Status.Length > 0 ? OllamaInstaller.Status : "Ollama runs the AI on this computer. It's free. Its page has the install command; the AI model is another 3.3 GB.";
        ollamaInstall.IsVisible = !OllamaInstaller.Busy;
        ollamaCancel.IsVisible = OllamaInstaller.Busy;

        var status = model.Current;
        statusPill.IsVisible = !(status is ConversationModel.Status.Ready && !model.HandsFree);
        statusText.Text = model.HandsFree && status is ConversationModel.Status.Ready ? "Hands-free: just talk" : status.Label;
        statusDot.Fill = Theme.Brush(status switch
        {
            ConversationModel.Status.Listening => Theme.Listening,
            ConversationModel.Status.Ready => Theme.Good,
            _ => Theme.Accent,
        });
        foreach (var b in bars) b.IsVisible = status is ConversationModel.Status.Listening;
    }

    static Border Floating(Control child, Color color, HorizontalAlignment side) => new()
    {
        Background = Theme.Brush(color, 0.95), CornerRadius = new CornerRadius(14), Padding = new Thickness(12, 7, 12, 7),
        HorizontalAlignment = side, MaxWidth = 280, Child = child, Margin = new Thickness(0, 4, 0, 4), BoxShadow = Theme.Shadow,
    };

    static (Border, TextBlock) Bubble(ChatMessage m)
    {
        var text = Theme.Label(m.Text, 13.5, m.IsError ? Theme.Bad : Theme.Ink);
        text.LineHeight = 20;
        var copy = new MenuItem { Header = "Copy" };
        copy.Click += (_, _) => ClipboardTool.SetText(text.Text ?? "");
        Border border;
        switch (m.Role)
        {
            case ChatMessage.Roles.User:
                border = new Border
                {
                    Background = Theme.Brush(Color.FromRgb(0x14, 0x5C, 0x8C), 0.97), CornerRadius = new CornerRadius(16, 16, 4, 16), Padding = new Thickness(12, 8, 12, 8),
                    HorizontalAlignment = HorizontalAlignment.Right, MaxWidth = 260, Child = text, Margin = new Thickness(36, 4, 0, 4), BoxShadow = Theme.Shadow,
                };
                break;
            case ChatMessage.Roles.Action:
                text.FontSize = 12;
                text.MaxWidth = 225;
                text.Margin = new Thickness(7, 0, 0, 0);
                var row = new StackPanel { Orientation = Orientation.Horizontal, Children = { Theme.Icon(m.IsError ? Theme.Icons.Alert : Theme.Icons.Check, 11, m.IsError ? Theme.Bad : Theme.Good), text } };
                border = new Border
                {
                    Background = Theme.Brush(Theme.Glass, 0.95), CornerRadius = new CornerRadius(12), Padding = new Thickness(10, 5, 12, 5), BoxShadow = Theme.Shadow,
                    HorizontalAlignment = HorizontalAlignment.Right, Child = row, Margin = new Thickness(0, 3, 0, 3),
                    BorderBrush = Theme.Brush(m.IsError ? Theme.Bad : Theme.Line, m.IsError ? 0.5 : 1), BorderThickness = new Thickness(1),
                };
                break;
            default:
                border = new Border
                {
                    Background = Theme.Brush(Theme.Glass, 0.97), CornerRadius = new CornerRadius(16, 16, 16, 4), Padding = new Thickness(12, 8, 12, 8), BoxShadow = Theme.Shadow,
                    HorizontalAlignment = HorizontalAlignment.Left, MaxWidth = 280, Child = text, Margin = new Thickness(0, 4, 20, 4),
                };
                if (m.FromPage) ToolTip.SetTip(border, "From the page, not from Capsay");
                break;
        }
        border.ContextMenu = new ContextMenu { Items = { copy } };
        return (border, text);
    }

    void Animate()
    {
        if (model.Current is not ConversationModel.Status.Listening) return;
        phase += 0.4;
        var l = Math.Clamp(model.Level(), 0, 1);
        for (int i = 0; i < bars.Length; i++) bars[i].Height = 3 + 11 * Math.Clamp(l * (0.6 + 0.4 * Math.Sin(phase + i * 1.4)), 0, 1);
    }
}
