using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Capsay;

/// The small pill near the bottom of the screen: listening, transcribing, or a short notice.
/// It never takes focus and clicks pass through it.
sealed class FloatingHud
{
    readonly Window window;
    readonly Rectangle[] bars = new Rectangle[5];
    readonly Ellipse dot;
    readonly TextBlock text;
    readonly DispatcherTimer meter = new() { Interval = TimeSpan.FromMilliseconds(40) };
    readonly DispatcherTimer hideLater = new();
    Func<float> level = () => 0;
    double phase;

    public FloatingHud()
    {
        dot = new Ellipse { Width = 8, Height = 8, Fill = Theme.Brush(Theme.Listening), Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
        var meterPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        for (int i = 0; i < bars.Length; i++)
        {
            bars[i] = new Rectangle { Width = 3, Height = 4, RadiusX = 1.5, RadiusY = 1.5, Fill = Theme.Brush(Theme.Ink), Margin = new Thickness(1.5, 0, 1.5, 0), VerticalAlignment = VerticalAlignment.Center };
            meterPanel.Children.Add(bars[i]);
        }
        text = Theme.Label("", 13);
        text.TextWrapping = TextWrapping.NoWrap;
        text.MaxWidth = 520;
        text.TextTrimming = TextTrimming.CharacterEllipsis;
        text.VerticalAlignment = VerticalAlignment.Center;
        text.Margin = new Thickness(10, 0, 0, 0);
        var pill = new Border
        {
            CornerRadius = new CornerRadius(18), Padding = new Thickness(16, 9, 16, 9), Background = Theme.Brush(Theme.Surface, 0.94),
            BorderBrush = Theme.Brush(Theme.Line), BorderThickness = new Thickness(1), BoxShadow = Theme.Shadow, Margin = new Thickness(16),
            Child = new StackPanel { Orientation = Orientation.Horizontal, Children = { dot, meterPanel, text } },
        };
        window = OwnWindows.Overlay("Capsay");
        window.SizeToContent = SizeToContent.WidthAndHeight;
        window.Content = pill;
        ScreenGrab.Exclude(window);
        window.Opened += (_, _) => OwnWindows.SetClickable(window, []);
        window.Resized += (_, _) => Place();
        meter.Tick += (_, _) => Animate();
        hideLater.Tick += (_, _) => { hideLater.Stop(); Hide(); };
    }

    public void ShowListening(Func<float> level)
    {
        this.level = level;
        dot.Fill = Theme.Brush(Theme.Listening);
        SetBars(true);
        text.Text = "";
        text.IsVisible = false;
        Show(null);
        meter.Start();
    }

    public void ShowTranscribing()
    {
        dot.Fill = Theme.Brush(Theme.Accent);
        level = () => 0;
        SetBars(true);
        text.Text = "Transcribing";
        text.IsVisible = true;
        Show(null);
        meter.Start();
    }

    /// Hands-free dictation is on: a notice gives way to the bars again, so an open microphone always shows.
    public Func<float>? StaysListening;
    int notices;

    async void BackToListening(TimeSpan after)
    {
        var mine = ++notices;
        await Task.Delay(after);
        if (mine == notices && StaysListening is { } level) ShowListening(level);
    }

    public void ShowNotice(string message)
    {
        meter.Stop();
        dot.Fill = Theme.Brush(Theme.Accent);
        SetBars(false);
        text.Text = message;
        text.IsVisible = true;
        var time = TimeSpan.FromSeconds(Math.Clamp(message.Length / 14.0, 2.5, 6));
        if (StaysListening != null) { Show(null); BackToListening(time); } else Show(time);
    }

    public void Hide()
    {
        meter.Stop();
        hideLater.Stop();
        window.Hide();
    }

    void SetBars(bool visible)
    {
        foreach (var b in bars) b.IsVisible = visible;
    }

    void Show(TimeSpan? autoHide)
    {
        hideLater.Stop();
        if (!window.IsVisible) window.Show();
        Place();
        if (autoHide is TimeSpan t) { hideLater.Interval = t; hideLater.Start(); }
    }

    /// Above the dock or panel, centered on the screen with the window in front.
    void Place()
    {
        var area = WorkArea();
        var scale = window.RenderScaling;
        window.Position = new PixelPoint((int)(area.X + (area.Width - window.Bounds.Width * scale) / 2), (int)(area.Bottom - window.Bounds.Height * scale - 24 * scale));
    }

    /// The work area (screen pixels) of the display with the window in front.
    public static System.Windows.Rect WorkArea()
    {
        var front = Native.FrameOf(Native.GetForegroundWindow());
        var (x, y) = front.Width > 0 ? (front.Left + front.Width / 2, front.Top + front.Height / 2) : X11.Pointer();
        var w = Monitors.At(x, y).Work;
        return new System.Windows.Rect(w.Left, w.Top, w.Width, w.Height);
    }

    void Animate()
    {
        phase += 0.35;
        var l = Math.Clamp(level(), 0, 1);
        for (int i = 0; i < bars.Length; i++)
        {
            var wave = text.IsVisible
                ? 0.35 + 0.35 * Math.Sin(phase + i * 0.9)
                : l * (0.55 + 0.45 * Math.Sin(phase * 1.7 + i * 1.3));
            bars[i].Height = 4 + 14 * Math.Clamp(wave, 0, 1);
        }
    }
}
