using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

namespace Capsay;

/// Drawn over the screen while a task runs: a soft glowing edge, Capsay's own cursor and a ring
/// around what it is about to press (all click-through), plus a short note and round Pause, Resume
/// and Stop buttons in the top right corner, the only parts that take clicks. Capsay's windows are
/// left out of the pictures the model sees. Positions are physical pixels; WPF draws in
/// device-independent units, so they are scaled.
sealed class TaskOverlay
{
    public static string RunningHint => $"Esc twice to stop · click or type to pause · hold {Hotkeys.Name} to steer";

    public Action OnPause = () => { }, OnResume = () => { }, OnStop = () => { };

    readonly Window glow, controls;
    readonly Canvas canvas = new();
    readonly Grid edge = new();
    readonly Border ring;
    readonly System.Windows.Shapes.Path pointer;
    readonly Ellipse ripple;
    readonly TextBlock caption = Theme.Label("", 13, weight: FontWeights.SemiBold), hint = Theme.Label(RunningHint, 11, Theme.Muted),
        goal = Theme.Label("", 11, weight: FontWeights.SemiBold), progress = Theme.Label("", 11, Theme.Blue, FontWeights.SemiBold);
    readonly Button pause, resume, stop;
    Point? cursorAt; // canvas coordinates
    Rect screen;
    bool paused;

    public bool IsShowing => glow.IsVisible;

    public TaskOverlay()
    {
        // Three layers, wide and faint to thin and bright, so the edge fades into the screen.
        var colors = new GradientStopCollection
        {
            new(Color.FromRgb(0x8B, 0xDD, 0xFF), 0), new(Theme.Blue, 0.3), new(Color.FromRgb(0x5B, 0x7C, 0xFF), 0.65), new(Color.FromRgb(0x8B, 0xDD, 0xFF), 1),
        };
        var brush = new LinearGradientBrush(colors, 0) { MappingMode = BrushMappingMode.RelativeToBoundingBox };
        foreach (var (thickness, blur, opacity) in new[] { (22.0, 44.0, 0.40), (9.0, 16.0, 0.65), (3.0, 3.0, 0.95) })
            edge.Children.Add(new Border
            {
                BorderThickness = new Thickness(thickness), CornerRadius = new CornerRadius(18), BorderBrush = brush, Opacity = opacity,
                Effect = new System.Windows.Media.Effects.BlurEffect { Radius = blur, RenderingBias = System.Windows.Media.Effects.RenderingBias.Performance },
            });
        // The colors drift around the edge, and it breathes.
        var rotate = new RotateTransform(0, 0.5, 0.5);
        brush.RelativeTransform = rotate;
        rotate.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(0, 360, TimeSpan.FromSeconds(8)) { RepeatBehavior = RepeatBehavior.Forever });
        var breathe = new DoubleAnimation(1, 0.7, TimeSpan.FromSeconds(1.8)) { AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever, EasingFunction = new SineEase() };

        ring = new Border
        {
            BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(10), BorderBrush = Theme.Brush(Theme.Blue), Background = Theme.Brush(Theme.Blue, 0.12),
            Visibility = Visibility.Collapsed, RenderTransformOrigin = new Point(0.5, 0.5),
            Effect = new System.Windows.Media.Effects.DropShadowEffect { Color = Theme.Blue, BlurRadius = 14, ShadowDepth = 0, Opacity = 0.9 },
        };
        ripple = new Ellipse { Width = 46, Height = 46, Stroke = Theme.Brush(Theme.Blue), StrokeThickness = 2, Opacity = 0, RenderTransformOrigin = new Point(0.5, 0.5) };
        pointer = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse("M0,0 L0,21 L5.5,16 L9.5,25 L14,23 L10,14.5 L17,14.5 Z"),
            Fill = Theme.Brush(Theme.Blue), Stroke = Brushes.White, StrokeThickness = 1.8, StrokeLineJoin = PenLineJoin.Round, Visibility = Visibility.Collapsed,
            Effect = new System.Windows.Media.Effects.DropShadowEffect { Color = Theme.Blue, BlurRadius = 16, ShadowDepth = 0, Opacity = 0.95 },
        };
        canvas.Children.Add(ring);
        canvas.Children.Add(ripple);
        canvas.Children.Add(pointer);
        var grid = new Grid();
        grid.Children.Add(edge);
        grid.Children.Add(canvas);
        edge.BeginAnimation(UIElement.OpacityProperty, breathe);
        glow = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, ResizeMode = ResizeMode.NoResize, Focusable = false, Content = grid,
        };
        glow.SourceInitialized += (_, _) => Native.MakeToolWindow(new WindowInteropHelper(glow).Handle, clickThrough: true);
        ScreenGrab.Exclude(glow);

        (pause, _) = Theme.Circle("\uE769", "Pause", () => OnPause());
        (resume, var resumeLit) = Theme.Circle("\uE768", "Resume", () => OnResume());
        resumeLit(true);
        (stop, _) = Theme.Circle("\uE71A", "Stop", () => OnStop());
        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Children = { pause, resume, stop } };
        goal.TextAlignment = progress.TextAlignment = caption.TextAlignment = hint.TextAlignment = TextAlignment.Right;
        goal.TextWrapping = TextWrapping.NoWrap;
        goal.TextTrimming = TextTrimming.CharacterEllipsis;
        var note = new Border
        {
            CornerRadius = new CornerRadius(16), Padding = new Thickness(14, 9, 14, 9), Background = Theme.Brush(Theme.Glass, 0.94), Effect = Theme.Shadow,
            BorderBrush = Theme.Brush(Theme.Blue, 0.45), BorderThickness = new Thickness(1), Margin = new Thickness(0, 8, 0, 0), HorizontalAlignment = HorizontalAlignment.Right,
            MaxWidth = 290, Child = new StackPanel { Children = { goal, progress, caption, hint } },
        };
        controls = new Window
        {
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, Topmost = true, ShowInTaskbar = false,
            ShowActivated = false, ResizeMode = ResizeMode.NoResize, Width = 320, Height = 230, FontFamily = Theme.Font,
            Content = new StackPanel { Margin = new Thickness(12), Children = { row, note } },
        };
        // Takes clicks, but never the focus: the task's app stays in front.
        controls.SourceInitialized += (_, _) => Native.MakeToolWindow(new WindowInteropHelper(controls).Handle, clickThrough: false);
        ScreenGrab.Exclude(controls);
        Paused = false;
    }

    public string Caption { get => caption.Text; set => caption.Text = value; }
    /// The job, in the person's words, and how far it has got.
    public string Goal { get => goal.Text ?? ""; set => goal.Text = value; }
    public string Progress { get => progress.Text ?? ""; set => progress.Text = value; }
    public string Hint { get => hint.Text; set => hint.Text = value; }

    public bool Paused
    {
        get => paused;
        set
        {
            paused = value;
            pause.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
            resume.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
            canvas.Opacity = value ? 0.5 : 1;
            foreach (UIElement layer in edge.Children) layer.Visibility = value && layer != edge.Children[2] ? Visibility.Hidden : Visibility.Visible;
            if (value) { caption.Text = "Paused"; ring.Visibility = Visibility.Collapsed; }
        }
    }

    /// Covers the monitor showing `area` (physical pixels), else the one under the pointer.
    public void Show(Rect? area)
    {
        screen = ScreenGrab.Display(area);
        Caption = "Getting started";
        Goal = Progress = "";
        Hint = RunningHint;
        Paused = false;
        ring.Visibility = Visibility.Collapsed;
        cursorAt = null;
        pointer.Visibility = Visibility.Collapsed;
        if (!glow.IsVisible) glow.Show();
        if (!controls.IsVisible) controls.Show();
        Place(glow, screen);
        var work = FloatingHud.WorkArea();
        controls.Left = work.Right - controls.Width;
        controls.Top = work.Top;
    }

    public void Hide()
    {
        glow.Hide();
        controls.Hide();
        ring.Visibility = Visibility.Collapsed;
        pointer.Visibility = Visibility.Collapsed;
        Caption = "";
        Paused = false;
    }

    /// While Capsay clicks for the task, a click under the buttons must reach the app.
    public void SetBarClickThrough(bool on)
    {
        var handle = new WindowInteropHelper(controls).Handle;
        if (handle != IntPtr.Zero) Native.MakeToolWindow(handle, clickThrough: on);
    }

    /// Glides Capsay's cursor to a point (physical pixels) and ripples there. The real pointer
    /// is not touched. Does nothing when no task is on screen.
    public async Task MoveCursor(int x, int y)
    {
        if (!glow.IsVisible) return;
        var scale = Scale(glow);
        var to = new Point((x - screen.X) / scale, (y - screen.Y) / scale);
        var from = cursorAt ?? new Point(screen.Width / scale / 2, screen.Height / scale / 2);
        cursorAt = to;
        pointer.Visibility = Visibility.Visible;

        var (pause, perStep, least, most) = PointerSpeeds.Pace(Settings.Shared.PointerSpeed);
        var distance = (to - from).Length;
        var time = TimeSpan.FromMilliseconds(pause == 0 || distance < 4 ? 0 : pause * Math.Min(most, Math.Max(least, (int)(distance / perStep))));
        var ease = new CubicEase { EasingMode = EasingMode.EaseInOut };
        pointer.BeginAnimation(Canvas.LeftProperty, new DoubleAnimation(from.X, to.X, time) { EasingFunction = ease });
        pointer.BeginAnimation(Canvas.TopProperty, new DoubleAnimation(from.Y, to.Y, time) { EasingFunction = ease });
        await Task.Delay(time);

        Canvas.SetLeft(ripple, to.X - ripple.Width / 2);
        Canvas.SetTop(ripple, to.Y - ripple.Height / 2);
        var grow = new ScaleTransform();
        ripple.RenderTransform = grow;
        var spread = new DoubleAnimation(0.3, 1.2, TimeSpan.FromMilliseconds(320)) { EasingFunction = new QuadraticEase() };
        grow.BeginAnimation(ScaleTransform.ScaleXProperty, spread);
        grow.BeginAnimation(ScaleTransform.ScaleYProperty, spread);
        ripple.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.95, 0, TimeSpan.FromMilliseconds(380)));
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
