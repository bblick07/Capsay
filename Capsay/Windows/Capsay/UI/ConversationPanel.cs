using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace Capsay;

/// The floating Ask AI panel. It never takes focus away from the app you are working in,
/// so PC Control acts on that app, not on the panel.
sealed class ConversationPanel
{
    readonly ConversationModel model;
    readonly Action onClose;
    readonly Window window;
    readonly StackPanel list = new(), buttons;
    readonly ScrollViewer scroll;
    readonly TextBlock statusText, emptyHint;
    readonly Ellipse statusDot;
    readonly Rectangle[] bars = new Rectangle[4];
    readonly Border confirmation, statusPill, hintBubble;
    readonly TextBlock confirmQuestion, confirmHeard;
    readonly Action<bool> pcLit, speakLit, handsFreeLit;
    readonly Dictionary<Guid, (TextBlock text, ChatMessage message)> bubbles = [];
    readonly DispatcherTimer meter = new() { Interval = TimeSpan.FromMilliseconds(50) };
    const double ColumnWidth = 320;
    readonly TextBlock ollamaStatus;
    readonly FrameworkElement ollamaInstall, ollamaCancel;
    readonly Border ollamaCard;
    bool renderQueued;
    bool taskRunning;
    IntPtr handle;
    double phase;

    public Action<bool> ToggleHandsFree = _ => { };

    public ConversationPanel(ConversationModel model, Action onClose)
    {
        this.model = model;
        this.onClose = onClose;
        var settings = Settings.Shared;

        var (pc, pcOn) = Theme.Circle("\uE7F4", "PC Control", () => settings.PcControl = !settings.PcControl);
        var (speak, speakOn) = Theme.Circle("\uE767", "Speak replies", () => model.SpeakReplies = !model.SpeakReplies);
        var (hands, handsOn) = Theme.Circle("\uE720", "Hands-free", () => ToggleHandsFree(!model.HandsFree));
        (pcLit, speakLit, handsFreeLit) = (pcOn, speakOn, handsOn);
        buttons = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 12, 12, 0),
            Children = { pc, speak, hands, Theme.Circle("\uE74D", "Clear conversation", () => model.Clear()).Button, Theme.Circle("\uE8BB", "Close", onClose).Button },
        };

        // Messages
        emptyHint = Theme.Label($"Hold {Hotkeys.Name} and ask anything, or tell me to do something.", 13, Theme.Muted);
        hintBubble = Floating(emptyHint, Theme.Raised, HorizontalAlignment.Right);
        list.Children.Add(hintBubble);
        scroll = new ScrollViewer
        {
            Content = list, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, Padding = new Thickness(8, 0, 12, 0), Focusable = false,
        };

        // Confirmation card
        confirmQuestion = Theme.Label("", 13, weight: FontWeights.SemiBold);
        confirmHeard = Theme.Label("", 12, Theme.Muted);
        var confirmButtons = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0),
            Children = { Theme.Button("Cancel", () => model.ResolveConfirmation(false)), Theme.Button("Confirm", () => model.ResolveConfirmation(true), primary: true) },
        };
        ((FrameworkElement)confirmButtons.Children[0]).Margin = new Thickness(0, 0, 8, 0);
        var hint = Theme.Label($"Or hold {Hotkeys.Name} and say yes or no.", 11, Theme.Muted);
        hint.Margin = new Thickness(0, 4, 0, 0);
        confirmation = new Border
        {
            Margin = new Thickness(0, 6, 0, 4), Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(16),
            Background = Theme.Brush(Theme.Glass, 0.97), BorderBrush = Theme.Brush(Theme.Blue, 0.8), BorderThickness = new Thickness(1.5),
            Child = new StackPanel { Children = { confirmQuestion, hint, confirmHeard, confirmButtons } }, Visibility = Visibility.Collapsed,
            Effect = Theme.Shadow,
        };
        list.Children.Add(confirmation);

        // Ollama is missing: a button gets it.
        ollamaStatus = Theme.Label("", 12.5);
        ollamaInstall = Theme.Button("Install Ollama", OllamaInstaller.Start, primary: true);
        ollamaCancel = Theme.Button("Cancel", OllamaInstaller.Cancel);
        foreach (var b in new FrameworkElement[] { ollamaInstall, ollamaCancel }) { b.HorizontalAlignment = HorizontalAlignment.Right; b.Margin = new Thickness(0, 10, 0, 0); }
        ollamaCard = new Border
        {
            Margin = new Thickness(0, 6, 0, 4), Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(16),
            Background = Theme.Brush(Theme.Glass, 0.97), BorderBrush = Theme.Brush(Theme.Blue, 0.8), BorderThickness = new Thickness(1.5), Effect = Theme.Shadow,
            Child = new StackPanel { Children = { ollamaStatus, ollamaInstall, ollamaCancel } }, Visibility = Visibility.Collapsed,
        };
        list.Children.Add(ollamaCard);
        OllamaInstaller.Changed += QueueRender;
        OllamaInstaller.Installed += model.ModelChanged;

        // What Capsay is doing, shown only while it is doing something.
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

        // A thin, see-through column down the right of the screen. The bubbles rise from the bottom
        // and slide off the top; empty space lets clicks through to what is underneath.
        var column = new DockPanel { LastChildFill = true };
        var foot = new StackPanel { Margin = new Thickness(8, 0, 12, 8), Children = { statusPill } };
        DockPanel.SetDock(buttons, Dock.Top);
        DockPanel.SetDock(foot, Dock.Bottom);
        column.Children.Add(buttons);
        column.Children.Add(foot);
        scroll.VerticalAlignment = VerticalAlignment.Bottom;
        column.Children.Add(scroll);
        window = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, Width = ColumnWidth, ResizeMode = ResizeMode.NoResize, Content = column, Title = "Capsay Ask AI", FontFamily = Theme.Font,
        };
        ScreenGrab.Exclude(window); // never in the pictures the model sees
        window.SourceInitialized += (_, _) =>
        {
            handle = new WindowInteropHelper(window).Handle;
            Native.MakeToolWindow(handle, clickThrough: false);
        };
        meter.Tick += (_, _) => Animate();
        model.Changed += QueueRender;
        settings.Watch(nameof(Settings.PanelBacking), Paint);
        settings.Watch(nameof(Settings.PcControl), QueueRender);
        Paint();
    }

    /// Settings > panel backing sets how solid the bubbles are.
    void Paint() => list.Opacity = 0.85 + 0.15 * Settings.Shared.PanelBacking;

    public bool IsVisible => window.IsVisible;

    /// While a task runs, the task's own buttons take this corner.
    public bool TaskRunning
    {
        set
        {
            taskRunning = value;
            buttons.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    public void Show()
    {
        if (!window.IsVisible)
        {
            var area = FloatingHud.WorkArea();
            window.Left = area.Right - ColumnWidth;
            window.Top = area.Top;
            window.Height = area.Height;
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
        if (handle != IntPtr.Zero) Native.MakeToolWindow(handle, clickThrough: on);
    }

    readonly ChatMessage ghost = new() { Role = ChatMessage.Roles.User };

    void QueueRender()
    {
        if (renderQueued) return;
        renderQueued = true;
        window.Dispatcher.BeginInvoke(DispatcherPriority.Background, () => { renderQueued = false; Render(); });
    }

    void Render()
    {
        var settings = Settings.Shared;
        pcLit(settings.PcControl);
        speakLit(model.SpeakReplies);
        handsFreeLit(model.HandsFree);

        hintBubble.Visibility = model.Messages.Count == 0 && !taskRunning ? Visibility.Visible : Visibility.Collapsed;
        // Only the last five stay on screen; the rest are still remembered.
        var shown = model.Messages.AsEnumerable();
        if (model.LiveWords.Length > 0) { ghost.Text = model.LiveWords; shown = shown.Append(ghost); }
        shown = shown.TakeLast(5).ToList();
        var live = shown.Select(m => m.Id).ToHashSet();
        foreach (var gone in bubbles.Keys.Where(id => !live.Contains(id)).ToList())
        {
            list.Children.Remove((UIElement)bubbles[gone].text.Tag);
            bubbles.Remove(gone);
        }
        var atBottom = scroll.VerticalOffset >= scroll.ScrollableHeight - 4;
        foreach (var m in shown)
        {
            if (bubbles.TryGetValue(m.Id, out var existing)) { if (existing.text.Text != m.Text) existing.text.Text = m.Text; continue; }
            var (box, text) = Bubble(m);
            if (m == ghost) ((UIElement)text.Tag).Opacity = 0.65;
            list.Children.Insert(list.Children.IndexOf(confirmation), box);
            bubbles[m.Id] = (text, m);
        }
        if (atBottom || model.Pending != null) scroll.ScrollToEnd();

        if (model.Pending is { } pending)
        {
            confirmQuestion.Text = pending.Question;
            confirmHeard.Text = model.UnclearAnswer is string heard ? $"Heard \"{heard}\". Say yes or no, or click." : "";
            confirmHeard.Visibility = model.UnclearAnswer == null ? Visibility.Collapsed : Visibility.Visible;
            confirmation.Visibility = Visibility.Visible;
        }
        else confirmation.Visibility = Visibility.Collapsed;

        // The button for getting Ollama, only while it is missing.
        ollamaCard.Visibility = OllamaInstaller.Offer ? Visibility.Visible : Visibility.Collapsed;
        ollamaStatus.Text = OllamaInstaller.Status.Length > 0 ? OllamaInstaller.Status : "Ollama runs the AI on this PC. It's free. The download is about 2 GB, plus 3.3 GB for the AI model.";
        ollamaInstall.Visibility = !OllamaInstaller.Busy ? Visibility.Visible : Visibility.Collapsed;
        ollamaCancel.Visibility = OllamaInstaller.Busy ? Visibility.Visible : Visibility.Collapsed;

        var status = model.Current;
        statusPill.Visibility = status is ConversationModel.Status.Ready && !model.HandsFree ? Visibility.Collapsed : Visibility.Visible;
        statusText.Text = model.HandsFree && status is ConversationModel.Status.Ready ? "Hands-free: just talk" : status.Label;
        statusDot.Fill = Theme.Brush(status switch
        {
            ConversationModel.Status.Listening => Theme.Listening,
            ConversationModel.Status.Ready => Theme.Good,
            ConversationModel.Status.Confirming => Theme.Accent,
            _ => Theme.Accent,
        });
        foreach (var b in bars) b.Visibility = status is ConversationModel.Status.Listening ? Visibility.Visible : Visibility.Collapsed;
    }

    static Border Floating(UIElement child, Color color, HorizontalAlignment side) => new()
    {
        Background = Theme.Brush(color, 0.95), CornerRadius = new CornerRadius(14), Padding = new Thickness(12, 7, 12, 7),
        HorizontalAlignment = side, MaxWidth = 280, Child = child, Margin = new Thickness(0, 4, 0, 4), Effect = Theme.Shadow,
    };

    (FrameworkElement, TextBlock) Bubble(ChatMessage m)
    {
        var text = Theme.Label(m.Text, 13.5, m.IsError ? Theme.Bad : Theme.Ink);
        text.LineHeight = 20;
        var copy = new MenuItem { Header = "Copy" };
        copy.Click += (_, _) => { try { Clipboard.SetText(text.Text); } catch { } };
        text.ContextMenu = new ContextMenu { Items = { copy } };
        Border border;
        switch (m.Role)
        {
            case ChatMessage.Roles.User:
                border = new Border
                {
                    Background = Theme.Brush(Color.FromRgb(0x14, 0x5C, 0x8C), 0.97), CornerRadius = new CornerRadius(16, 16, 4, 16), Effect = Theme.Shadow, Padding = new Thickness(12, 8, 12, 8),
                    HorizontalAlignment = HorizontalAlignment.Right, MaxWidth = 260, Child = text, Margin = new Thickness(36, 4, 0, 4),
                };
                break;
            case ChatMessage.Roles.Action:
                text.FontSize = 12;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Children = { Theme.Glyph(m.IsError ? "" : "", 11, m.IsError ? Theme.Bad : Theme.Good), text } };
                text.Margin = new Thickness(7, 0, 0, 0);
                text.MaxWidth = 225;
                border = new Border
                {
                    Background = Theme.Brush(Theme.Glass, 0.95), CornerRadius = new CornerRadius(12), Padding = new Thickness(10, 5, 12, 5), Effect = Theme.Shadow,
                    HorizontalAlignment = HorizontalAlignment.Right, Child = row, Margin = new Thickness(0, 3, 0, 3),
                    BorderBrush = Theme.Brush(m.IsError ? Theme.Bad : Theme.Line, m.IsError ? 0.5 : 1), BorderThickness = new Thickness(1),
                };
                break;
            default:
                border = new Border
                {
                    Background = Theme.Brush(Theme.Glass, 0.97), CornerRadius = new CornerRadius(16, 16, 16, 4), Padding = new Thickness(12, 8, 12, 8), Effect = Theme.Shadow,
                    HorizontalAlignment = HorizontalAlignment.Left, MaxWidth = 280, Child = text, Margin = new Thickness(0, 4, 20, 4),
                };
                if (m.FromPage) border.ToolTip = "From the page, not from Capsay";
                break;
        }
        text.Tag = border;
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
