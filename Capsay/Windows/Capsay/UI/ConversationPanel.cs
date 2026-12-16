using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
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
    readonly Border card;
    readonly StackPanel list = new();
    readonly ScrollViewer scroll;
    readonly TextBlock modelName, statusText, emptyHint;
    readonly Ellipse statusDot;
    readonly Rectangle[] bars = new Rectangle[4];
    readonly Border confirmation;
    readonly TextBlock confirmQuestion, confirmHeard;
    readonly ToggleButton pcToggle, speakToggle, handsFreeToggle;
    readonly Dictionary<Guid, (TextBlock text, ChatMessage message)> bubbles = [];
    readonly DispatcherTimer meter = new() { Interval = TimeSpan.FromMilliseconds(50) };
    bool renderQueued, updatingToggles;
    IntPtr handle;
    double phase;

    public Action<bool> ToggleHandsFree = _ => { };

    public ConversationPanel(ConversationModel model, Action onClose)
    {
        this.model = model;
        this.onClose = onClose;
        var settings = Settings.Shared;

        // Header
        var title = Theme.Label("Ask AI", 14, weight: FontWeights.SemiBold);
        modelName = Theme.Label("", 11, Theme.Muted);
        modelName.Margin = new Thickness(8, 2, 0, 0);
        var titles = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Children = { title, modelName } };
        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right,
            Children = { Theme.IconButton("", "Clear conversation", () => model.Clear()), Theme.IconButton("", "Close", onClose) },
        };
        var header = new Grid { Margin = new Thickness(16, 12, 10, 6), Background = Brushes.Transparent };
        header.Children.Add(titles);
        header.Children.Add(actions);
        header.MouseLeftButtonDown += (_, e) => { if (e.ButtonState == MouseButtonState.Pressed) try { window!.DragMove(); } catch { } };

        pcToggle = Theme.Toggle("", "PC Control", settings.PcControl, on => { if (!updatingToggles) settings.PcControl = on; });
        speakToggle = Theme.Toggle("", "Speak replies", model.SpeakReplies, on => { if (!updatingToggles) model.SpeakReplies = on; });
        handsFreeToggle = Theme.Toggle("", "Hands-free", model.HandsFree, on => { if (!updatingToggles) ToggleHandsFree(on); });
        var toggles = new WrapPanel { Margin = new Thickness(14, 0, 14, 8), Children = { pcToggle, speakToggle, handsFreeToggle } };
        foreach (FrameworkElement t in toggles.Children) t.Margin = new Thickness(2, 0, 6, 0);

        // Messages
        emptyHint = Theme.Label("Hold Caps Lock and ask anything, or tell me to do something: \"open Spotify\", \"turn the volume down\", \"what's the weather tomorrow?\"", 13, Theme.Muted);
        emptyHint.Margin = new Thickness(4, 12, 4, 12);
        list.Children.Add(emptyHint);
        scroll = new ScrollViewer
        {
            Content = list, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(14, 4, 14, 4), MaxHeight = 420, Focusable = false,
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
        var hint = Theme.Label("Or hold Caps Lock and say yes or no.", 11, Theme.Muted);
        hint.Margin = new Thickness(0, 4, 0, 0);
        confirmation = new Border
        {
            Margin = new Thickness(14, 6, 14, 6), Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(12),
            Background = Theme.Brush(Theme.Accent, 0.12), BorderBrush = Theme.Brush(Theme.Accent, 0.6), BorderThickness = new Thickness(1),
            Child = new StackPanel { Children = { confirmQuestion, hint, confirmHeard, confirmButtons } }, Visibility = Visibility.Collapsed,
        };

        // Status
        statusDot = new Ellipse { Width = 7, Height = 7, Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
        statusText = Theme.Label("", 12, Theme.Muted);
        statusText.VerticalAlignment = VerticalAlignment.Center;
        var meterPanel = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        for (int i = 0; i < bars.Length; i++)
        {
            bars[i] = new Rectangle { Width = 3, Height = 3, RadiusX = 1.5, RadiusY = 1.5, Fill = Theme.Brush(Theme.Listening), Margin = new Thickness(1, 0, 1, 0), VerticalAlignment = VerticalAlignment.Center };
            meterPanel.Children.Add(bars[i]);
        }
        var status = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(16, 6, 16, 12), Children = { statusDot, statusText, meterPanel } };

        var stack = new StackPanel { Children = { header, toggles, new Border { Height = 1, Background = Theme.Brush(Theme.Line), Margin = new Thickness(14, 0, 14, 4) }, scroll, confirmation, status } };
        card = new Border
        {
            CornerRadius = new CornerRadius(16), BorderBrush = Theme.Brush(Theme.Line), BorderThickness = new Thickness(1), Child = stack,
            Effect = Theme.Shadow, Margin = new Thickness(18), Width = 430,
        };
        window = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, SizeToContent = SizeToContent.Height, Width = 466, ResizeMode = ResizeMode.NoResize, Content = card, Title = "Capsay Ask AI",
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

    void Paint() => card.Background = Theme.Brush(Theme.Surface, 0.55 + 0.43 * Settings.Shared.PanelBacking);

    public bool IsVisible => window.IsVisible;

    public void Show()
    {
        if (!window.IsVisible)
        {
            window.Show();
            var area = FloatingHud.WorkArea();
            window.Left = area.Right - window.ActualWidth - 8;
            window.Top = area.Bottom - window.ActualHeight - 8;
            window.SizeChanged += KeepBottom;
        }
        meter.Start();
        Render();
    }

    /// Grows upwards, so the status line stays where it was.
    void KeepBottom(object sender, SizeChangedEventArgs e)
    {
        if (e.HeightChanged && e.PreviousSize.Height > 0) window.Top -= e.NewSize.Height - e.PreviousSize.Height;
    }

    public void Hide()
    {
        meter.Stop();
        window.SizeChanged -= KeepBottom;
        window.Hide();
    }

    /// While Capsay drives the pointer, clicks go through the panel to the app beneath.
    public void SetClickThrough(bool on)
    {
        if (handle != IntPtr.Zero) Native.MakeToolWindow(handle, clickThrough: on);
    }

    void QueueRender()
    {
        if (renderQueued) return;
        renderQueued = true;
        window.Dispatcher.BeginInvoke(DispatcherPriority.Background, () => { renderQueued = false; Render(); });
    }

    void Render()
    {
        var settings = Settings.Shared;
        updatingToggles = true;
        pcToggle.IsChecked = settings.PcControl;
        speakToggle.IsChecked = model.SpeakReplies;
        handsFreeToggle.IsChecked = model.HandsFree;
        updatingToggles = false;
        modelName.Text = model.ModelName;

        emptyHint.Visibility = model.Messages.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        var live = model.Messages.Select(m => m.Id).ToHashSet();
        foreach (var gone in bubbles.Keys.Where(id => !live.Contains(id)).ToList())
        {
            list.Children.Remove((UIElement)bubbles[gone].text.Tag);
            bubbles.Remove(gone);
        }
        var atBottom = scroll.VerticalOffset >= scroll.ScrollableHeight - 4;
        foreach (var m in model.Messages)
        {
            if (bubbles.TryGetValue(m.Id, out var existing)) { if (existing.text.Text != m.Text) existing.text.Text = m.Text; continue; }
            var (box, text) = Bubble(m);
            list.Children.Add(box);
            bubbles[m.Id] = (text, m);
        }
        if (atBottom) scroll.ScrollToEnd();

        if (model.Pending is { } pending)
        {
            confirmQuestion.Text = pending.Question;
            confirmHeard.Text = model.UnclearAnswer is string heard ? $"Heard \"{heard}\". Say yes or no, or click." : "";
            confirmHeard.Visibility = model.UnclearAnswer == null ? Visibility.Collapsed : Visibility.Visible;
            confirmation.Visibility = Visibility.Visible;
        }
        else confirmation.Visibility = Visibility.Collapsed;

        var status = model.Current;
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
                    Background = Theme.Brush(Theme.Accent, 0.22), CornerRadius = new CornerRadius(14, 14, 4, 14), Padding = new Thickness(12, 8, 12, 8),
                    HorizontalAlignment = HorizontalAlignment.Right, MaxWidth = 330, Child = text, Margin = new Thickness(40, 4, 0, 4),
                };
                break;
            case ChatMessage.Roles.Action:
                text.FontSize = 12;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Children = { Theme.Glyph(m.IsError ? "" : "", 11, m.IsError ? Theme.Bad : Theme.Good), text } };
                text.Margin = new Thickness(7, 0, 0, 0);
                text.MaxWidth = 330;
                border = new Border
                {
                    Background = Theme.Brush(Theme.Raised), CornerRadius = new CornerRadius(10), Padding = new Thickness(10, 5, 12, 5),
                    HorizontalAlignment = HorizontalAlignment.Left, Child = row, Margin = new Thickness(0, 3, 40, 3),
                    BorderBrush = Theme.Brush(m.IsError ? Theme.Bad : Theme.Line, m.IsError ? 0.5 : 1), BorderThickness = new Thickness(1),
                };
                break;
            default:
                border = new Border
                {
                    Background = Theme.Brush(Theme.Raised, 0.9), CornerRadius = new CornerRadius(14, 14, 14, 4), Padding = new Thickness(12, 8, 12, 8),
                    HorizontalAlignment = HorizontalAlignment.Left, MaxWidth = 360, Child = text, Margin = new Thickness(0, 4, 30, 4),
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
