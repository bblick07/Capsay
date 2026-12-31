using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace Capsay;

/// The small pill near the bottom of the screen: listening, transcribing, or a short notice.
/// It never takes focus and clicks pass through it.
sealed class FloatingHud
{
    readonly Window window;
    readonly StackPanel row;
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
        row = new StackPanel { Orientation = Orientation.Horizontal, Children = { dot, meterPanel, text } };
        var pill = new Border
        {
            CornerRadius = new CornerRadius(18), Padding = new Thickness(16, 9, 16, 9), Background = Theme.Brush(Theme.Surface, 0.94),
            BorderBrush = Theme.Brush(Theme.Line), BorderThickness = new Thickness(1), Child = row, Effect = Theme.Shadow, Margin = new Thickness(16),
        };
        window = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize, Content = pill, Focusable = false,
        };
        ScreenGrab.Exclude(window); // never in the pictures the model sees
        window.SourceInitialized += (_, _) => Native.MakeToolWindow(new WindowInteropHelper(window).Handle, clickThrough: true);
        window.SizeChanged += (_, _) => Place();
        meter.Tick += (_, _) => Animate();
        hideLater.Tick += (_, _) => { hideLater.Stop(); Hide(); };
    }

    public void ShowListening(Func<float> level)
    {
        this.level = level;
        dot.Fill = Theme.Brush(Theme.Listening);
        dot.Visibility = Visibility.Visible;
        SetBars(true);
        text.Text = "";
        text.Visibility = Visibility.Collapsed;
        Show(autoHide: null);
        meter.Start();
    }

    public void ShowTranscribing()
    {
        dot.Fill = Theme.Brush(Theme.Accent);
        level = () => 0;
        SetBars(true);
        text.Text = "Transcribing";
        text.Visibility = Visibility.Visible;
        Show(autoHide: null);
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
        text.Visibility = Visibility.Visible;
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
        foreach (var b in bars) b.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
    }

    void Show(TimeSpan? autoHide)
    {
        hideLater.Stop();
        if (!window.IsVisible) window.Show();
        Place();
        if (autoHide is TimeSpan t) { hideLater.Interval = t; hideLater.Start(); }
    }

    /// Above the taskbar, centered on the screen with the window in front.
    void Place()
    {
        var area = WorkArea();
        window.Left = area.Left + (area.Width - window.ActualWidth) / 2;
        window.Top = area.Bottom - window.ActualHeight - 24;
    }

    public static Rect WorkArea()
    {
        var hWnd = Native.GetForegroundWindow();
        var monitor = Native.MonitorFromWindow(hWnd, Native.MONITOR_DEFAULTTONEAREST);
        var info = new Native.MONITORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<Native.MONITORINFO>() };
        if (!Native.GetMonitorInfo(monitor, ref info)) return SystemParameters.WorkArea;
        // Physical pixels to WPF's device-independent units.
        var scale = GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 ? dpi / 96.0 : 1.0;
        var w = info.rcWork;
        return new Rect(w.Left / scale, w.Top / scale, w.Width / scale, w.Height / scale);
    }

    [System.Runtime.InteropServices.DllImport("shcore.dll")]
    static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint dpiX, out uint dpiY);

    void Animate()
    {
        phase += 0.35;
        var l = Math.Clamp(level(), 0, 1);
        for (int i = 0; i < bars.Length; i++)
        {
            var wave = text.Visibility == Visibility.Visible
                ? 0.35 + 0.35 * Math.Sin(phase + i * 0.9)          // transcribing: a calm ripple
                : l * (0.55 + 0.45 * Math.Sin(phase * 1.7 + i * 1.3)); // listening: follows the voice
            bars[i].Height = 4 + 14 * Math.Clamp(wave, 0, 1);
        }
    }
}
