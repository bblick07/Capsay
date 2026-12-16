using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

namespace Capsay;

/// Drawn over the screen while a task runs: a glowing edge and a ring around what is about to be
/// clicked (both click-through), plus a small bar with what is happening and Pause, Resume and
/// Stop, the only part that takes clicks. Capsay's windows are left out of the pictures the model
/// sees. Positions are physical pixels; WPF draws in device-independent units, so they are scaled.
sealed class TaskOverlay
{
    public const string RunningHint = "Esc twice to stop · move the mouse to pause · hold Caps Lock to steer";

    public Action OnPause = () => { }, OnResume = () => { }, OnStop = () => { };

    readonly Window glow, bar;
    readonly Canvas canvas = new();
    readonly Border edge, ring;
    readonly TextBlock caption = Theme.Label("", 13, weight: FontWeights.SemiBold), hint = Theme.Label(RunningHint, 11, Theme.Muted);
    readonly Ellipse dot = new() { Width = 9, Height = 9, Fill = Theme.Brush(Theme.Accent), VerticalAlignment = VerticalAlignment.Center };
    readonly Button pause, resume, stop;
    Rect screen;
    bool paused;

    public bool IsShowing => glow.IsVisible;

    public TaskOverlay()
    {
        var colors = new GradientStopCollection
        {
            new(Color.FromRgb(0x4F, 0x8B, 0xFF), 0), new(Color.FromRgb(0xA8, 0x5C, 0xFF), 0.25), new(Color.FromRgb(0xFF, 0x5C, 0xA8), 0.5),
            new(Theme.Accent, 0.75), new(Color.FromRgb(0x4F, 0xD8, 0xFF), 1),
        };
        var brush = new LinearGradientBrush(colors, 0) { MappingMode = BrushMappingMode.RelativeToBoundingBox };
        edge = new Border
        {
            BorderThickness = new Thickness(5), CornerRadius = new CornerRadius(14), BorderBrush = brush, Opacity = 0.9,
            Effect = new System.Windows.Media.Effects.BlurEffect { Radius = 6 },
        };
        // The colors drift around the edge.
        var turn = new DoubleAnimation(0, 360, TimeSpan.FromSeconds(6)) { RepeatBehavior = RepeatBehavior.Forever };
        var rotate = new RotateTransform(0, 0.5, 0.5);
        brush.RelativeTransform = rotate;
        rotate.BeginAnimation(RotateTransform.AngleProperty, turn);

        var cross = new System.Windows.Shapes.Path
        {
            Stroke = Theme.Brush(Theme.Accent), StrokeThickness = 1.5, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            Data = Geometry.Parse("M0,8 L16,8 M8,0 L8,16"),
        };
        ring = new Border
        {
            BorderThickness = new Thickness(3), CornerRadius = new CornerRadius(10), BorderBrush = Theme.Brush(Theme.Accent), Background = Theme.Brush(Theme.Accent, 0.12),
            Child = cross, Visibility = Visibility.Collapsed, RenderTransformOrigin = new Point(0.5, 0.5),
            Effect = new System.Windows.Media.Effects.DropShadowEffect { Color = Theme.Accent, BlurRadius = 12, ShadowDepth = 0, Opacity = 0.8 },
        };
        var grid = new Grid();
        grid.Children.Add(edge);
        grid.Children.Add(canvas);
        canvas.Children.Add(ring);
        glow = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, ResizeMode = ResizeMode.NoResize, Focusable = false, Content = grid,
        };
        glow.SourceInitialized += (_, _) => Native.MakeToolWindow(new WindowInteropHelper(glow).Handle, clickThrough: true);
        ScreenGrab.Exclude(glow);

        pause = Theme.Button("Pause", () => OnPause());
        resume = Theme.Button("Resume", () => OnResume(), primary: true);
        stop = Theme.Button("Stop", () => OnStop());
        foreach (var b in new[] { pause, resume, stop }) { b.Margin = new Thickness(8, 0, 0, 0); b.Focusable = false; }
        caption.TextTrimming = hint.TextTrimming = TextTrimming.CharacterEllipsis;
        var words = new StackPanel { Margin = new Thickness(12, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center, Children = { caption, hint } };
        var row = new DockPanel { LastChildFill = true };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Children = { pause, resume, stop } };
        DockPanel.SetDock(dot, Dock.Left);
        DockPanel.SetDock(buttons, Dock.Right);
        row.Children.Add(dot);
        row.Children.Add(buttons);
        row.Children.Add(words);
        var pill = new Border
        {
            Width = 560, Height = 56, CornerRadius = new CornerRadius(28), Padding = new Thickness(18, 8, 12, 8), Background = Theme.Brush(Theme.Surface, 0.95),
            BorderBrush = Theme.Brush(Theme.Line), BorderThickness = new Thickness(1), Child = row, Effect = Theme.Shadow, Margin = new Thickness(12),
        };
        bar = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, ResizeMode = ResizeMode.NoResize, SizeToContent = SizeToContent.WidthAndHeight, Content = pill, FontFamily = Theme.Font,
        };
        // Takes clicks, but never the focus: the task's app stays in front.
        bar.SourceInitialized += (_, _) => Native.MakeToolWindow(new WindowInteropHelper(bar).Handle, clickThrough: false);
        ScreenGrab.Exclude(bar);
        Paused = false;
    }

    public string Caption { get => caption.Text; set => caption.Text = value; }
    public string Hint { get => hint.Text; set => hint.Text = value; }

    public bool Paused
    {
        get => paused;
        set
        {
            paused = value;
            pause.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
            resume.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
            dot.Fill = Theme.Brush(value ? Theme.Bad : Theme.Accent);
            edge.Opacity = value ? 0.4 : 0.9;
            if (value) { caption.Text = "Paused"; ring.Visibility = Visibility.Collapsed; }
        }
    }

    /// Covers the monitor showing `area` (physical pixels), else the one under the pointer.
    public void Show(Rect? area)
    {
        screen = ScreenGrab.Display(area);
        Caption = "Getting started";
        Hint = RunningHint;
        Paused = false;
        ring.Visibility = Visibility.Collapsed;
        if (!glow.IsVisible) glow.Show();
        if (!bar.IsVisible) bar.Show();
        Place(glow, screen);
        bar.UpdateLayout();
        var scale = Scale(bar);
        var width = bar.ActualWidth * scale;
        var height = bar.ActualHeight * scale;
        Place(bar, new Rect(screen.X + (screen.Width - width) / 2, screen.Bottom - height - 24 * scale, width, height));
    }

    public void Hide()
    {
        glow.Hide();
        bar.Hide();
        ring.Visibility = Visibility.Collapsed;
        Caption = "";
        Paused = false;
    }

    /// While Capsay clicks for the task, a click under the bar must reach the app.
    public void SetBarClickThrough(bool on)
    {
        var handle = new WindowInteropHelper(bar).Handle;
        if (handle != IntPtr.Zero) Native.MakeToolWindow(handle, clickThrough: on);
    }

    /// `target` is in physical screen pixels.
    public void Step(string text, Rect? target)
    {
        if (paused) return;
        Caption = text;
        if (target is not { } t) { ring.Visibility = Visibility.Collapsed; return; }
        var scale = Scale(glow);
        ring.Width = (t.Width + 12) / scale;
        ring.Height = (t.Height + 12) / scale;
        Canvas.SetLeft(ring, (t.X - 6 - screen.X) / scale);
        Canvas.SetTop(ring, (t.Y - 6 - screen.Y) / scale);
        ring.Visibility = Visibility.Visible;
        // A short pulse each time it moves, so the eye follows it.
        var pulse = new DoubleAnimation(1.12, 1, TimeSpan.FromMilliseconds(350)) { EasingFunction = new QuadraticEase() };
        var scaleTransform = new ScaleTransform();
        ring.RenderTransform = scaleTransform;
        scaleTransform.BeginAnimation(ScaleTransform.ScaleXProperty, pulse);
        scaleTransform.BeginAnimation(ScaleTransform.ScaleYProperty, pulse);
    }

    static double Scale(Visual visual)
    {
        try { return VisualTreeHelper.GetDpi(visual).DpiScaleX; } catch { return 1; }
    }

    /// Moves a window to a rect in physical pixels; WPF then picks up that monitor's scale.
    static void Place(Window window, Rect r)
    {
        var handle = new WindowInteropHelper(window).Handle;
        if (handle == IntPtr.Zero) return;
        Native.SetWindowPos(handle, IntPtr.Zero, (int)r.X, (int)r.Y, (int)r.Width, (int)r.Height, Native.SWP_NOACTIVATE | Native.SWP_NOZORDER);
        if (window.SizeToContent == SizeToContent.Manual)
        {
            var scale = Scale(window);
            window.Width = r.Width / scale;
            window.Height = r.Height / scale;
        }
    }
}
