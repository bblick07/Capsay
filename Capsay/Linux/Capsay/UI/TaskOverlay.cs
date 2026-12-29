using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Rect = System.Windows.Rect;

namespace Capsay;

/// Drawn over the screen while a task runs: a soft glowing edge, Capsay's own cursor and a ring
/// around what it is about to press (all click-through), plus a short note and round Pause, Resume
/// and Stop buttons in the top right corner, the only parts that take clicks. Capsay's windows are
/// hidden in the pictures the model sees. Positions are screen pixels; Avalonia draws in
/// device-independent units, so they are scaled.
sealed class TaskOverlay
{
    public static string RunningHint => $"Esc twice to stop · click or type to pause · hold {Hotkeys.Name} to steer";

    public Action OnPause = () => { }, OnResume = () => { }, OnStop = () => { };

    readonly Window glow, controls;
    readonly Canvas canvas = new();
    readonly Border edge, line, ring, note;
    readonly LinearGradientBrush lineBrush;
    readonly Avalonia.Controls.Shapes.Path pointer;
    readonly Ellipse ripple;
    readonly StackPanel row;
    readonly TextBlock caption = Theme.Label("", 13, weight: FontWeight.SemiBold), hint = Theme.Label(RunningHint, 11, Theme.Muted),
        goal = Theme.Label("", 11, weight: FontWeight.SemiBold), progress = Theme.Label("", 11, Theme.Blue, FontWeight.SemiBold);
    readonly Border pause, resume, stop;
    readonly DispatcherTimer frames = new() { Interval = TimeSpan.FromMilliseconds(40) };
    readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    Rect screen;
    double scale = 1;
    bool paused;
    Point? cursorAt;
    (Point From, Point To, double Start, double Seconds)? glide;
    double rippleAt = -1, pulseAt = -1;

    public bool IsShowing => glow.IsVisible;

    public TaskOverlay()
    {
        // A soft inner glow, and a thin bright line whose colors drift around the edge.
        edge = new Border { CornerRadius = new CornerRadius(18), BoxShadow = BoxShadows.Parse("inset 0 0 46 10 #993DB8F5") };
        lineBrush = new LinearGradientBrush
        {
            GradientStops = { new GradientStop(Color.FromRgb(0x8B, 0xDD, 0xFF), 0), new GradientStop(Theme.Blue, 0.3), new GradientStop(Color.FromRgb(0x5B, 0x7C, 0xFF), 0.65), new GradientStop(Color.FromRgb(0x8B, 0xDD, 0xFF), 1) },
        };
        line = new Border { CornerRadius = new CornerRadius(18), BorderThickness = new Thickness(3), BorderBrush = lineBrush };

        ring = new Border
        {
            BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(10), BorderBrush = Theme.Brush(Theme.Blue), Background = Theme.Brush(Theme.Blue, 0.12),
            IsVisible = false, BoxShadow = BoxShadows.Parse("0 0 14 0 #E63DB8F5"), RenderTransformOrigin = RelativePoint.Center,
        };
        ripple = new Ellipse { Width = 46, Height = 46, Stroke = Theme.Brush(Theme.Blue), StrokeThickness = 2, Opacity = 0, RenderTransformOrigin = RelativePoint.Center };
        pointer = new Avalonia.Controls.Shapes.Path
        {
            Data = Geometry.Parse("M0,0 L0,21 L5.5,16 L9.5,25 L14,23 L10,14.5 L17,14.5 Z"),
            Fill = Theme.Brush(Theme.Blue), Stroke = Brushes.White, StrokeThickness = 1.8, StrokeJoin = PenLineJoin.Round, IsVisible = false,
            Effect = new DropShadowEffect { Color = Theme.Blue, BlurRadius = 16, OffsetX = 0, OffsetY = 0, Opacity = 0.95 },
        };
        canvas.Children.Add(ring);
        canvas.Children.Add(ripple);
        canvas.Children.Add(pointer);
        glow = OwnWindows.Overlay("Capsay task");
        glow.Content = new Grid { Children = { edge, line, canvas } };
        glow.Opened += (_, _) => OwnWindows.SetClickable(glow, []);
        ScreenGrab.Exclude(glow);

        (pause, _) = Theme.Circle(Theme.Icons.Pause, "Pause", () => OnPause());
        (resume, var resumeLit) = Theme.Circle(Theme.Icons.Play, "Resume", () => OnResume());
        resumeLit(true);
        (stop, _) = Theme.Circle(Theme.Icons.Stop, "Stop", () => OnStop());
        row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Children = { pause, resume, stop } };
        goal.TextAlignment = progress.TextAlignment = caption.TextAlignment = hint.TextAlignment = TextAlignment.Right;
        goal.TextWrapping = TextWrapping.NoWrap;
        goal.TextTrimming = TextTrimming.CharacterEllipsis;
        note = new Border
        {
            CornerRadius = new CornerRadius(16), Padding = new Thickness(14, 9, 14, 9), Background = Theme.Brush(Theme.Glass, 0.94), BoxShadow = Theme.Shadow,
            BorderBrush = Theme.Brush(Theme.Blue, 0.45), BorderThickness = new Thickness(1), Margin = new Thickness(0, 8, 0, 0), HorizontalAlignment = HorizontalAlignment.Right,
            MaxWidth = 290, Child = new StackPanel { Children = { goal, progress, caption, hint } },
        };
        controls = OwnWindows.Overlay("Capsay task controls");
        controls.Width = 320;
        controls.Height = 230;
        controls.Content = new StackPanel { Margin = new Thickness(12), Children = { row, note } };
        controls.LayoutUpdated += (_, _) => { if (controls.IsVisible) OwnWindows.SetClickable(controls, OwnWindows.Areas(controls, [row, note])); };
        ScreenGrab.Exclude(controls);
        frames.Tick += (_, _) => Animate();
        Paused = false;
    }

    public string Caption { get => caption.Text ?? ""; set => caption.Text = value; }
    /// The job, in the person's words, and how far it has got.
    public string Goal { get => goal.Text ?? ""; set => goal.Text = value; }
    public string Progress { get => progress.Text ?? ""; set => progress.Text = value; }
    public string Hint { get => hint.Text ?? ""; set => hint.Text = value; }

    public bool Paused
    {
        get => paused;
        set
        {
            paused = value;
            pause.IsVisible = !value;
            resume.IsVisible = value;
            canvas.Opacity = value ? 0.5 : 1;
            edge.IsVisible = !value;
            if (value) { caption.Text = "Paused"; ring.IsVisible = false; }
        }
    }

    /// Covers the display showing `area` (screen pixels), else the one under the pointer.
    public void Show(Rect? area)
    {
        screen = ScreenGrab.Display(area);
        scale = Monitors.At((int)screen.X + 1, (int)screen.Y + 1).Scale;
        Caption = "Getting started";
        Goal = Progress = "";
        Hint = RunningHint;
        Paused = false;
        ring.IsVisible = false;
        cursorAt = null;
        pointer.IsVisible = false;
        glow.Position = new PixelPoint((int)screen.X, (int)screen.Y);
        glow.Width = screen.Width / scale;
        glow.Height = screen.Height / scale;
        if (!glow.IsVisible) glow.Show();
        var work = FloatingHud.WorkArea();
        controls.Position = new PixelPoint((int)(work.Right - controls.Width * scale), (int)work.Y);
        if (!controls.IsVisible) controls.Show();
        frames.Start();
    }

    public void Hide()
    {
        frames.Stop();
        glow.Hide();
        controls.Hide();
        ring.IsVisible = false;
        pointer.IsVisible = false;
        Caption = "";
        Paused = false;
    }

    /// While Capsay clicks for the task, a click under the buttons must reach the app.
    public void SetBarClickThrough(bool on) => OwnWindows.SetClickable(controls, on ? [] : OwnWindows.Areas(controls, [row, note]));

    Point Local(double x, double y) => new((x - screen.X) / scale, (y - screen.Y) / scale);

    /// Glides Capsay's cursor to a point (screen pixels) and ripples there. The real pointer is
    /// not touched. Does nothing when no task is on screen.
    public async Task MoveCursor(int x, int y)
    {
        if (!glow.IsVisible) return;
        var to = Local(x, y);
        var from = cursorAt ?? new Point(screen.Width / scale / 2, screen.Height / scale / 2);
        cursorAt = to;
        pointer.IsVisible = true;
        var (pause, perStep, least, most) = PointerSpeeds.Pace(Settings.Shared.PointerSpeed);
        var distance = Math.Sqrt(Math.Pow(to.X - from.X, 2) + Math.Pow(to.Y - from.Y, 2));
        var seconds = pause == 0 || distance < 4 ? 0 : pause * Math.Min(most, Math.Max(least, (int)(distance / perStep))) / 1000.0;
        glide = (from, to, clock.Elapsed.TotalSeconds, seconds);
        Animate();
        await Task.Delay(TimeSpan.FromSeconds(seconds));
        rippleAt = clock.Elapsed.TotalSeconds;
    }

    /// `target` is in screen pixels.
    public void Step(string text, Rect? target)
    {
        if (paused) return;
        Caption = text;
        if (target is not { } t) { ring.IsVisible = false; return; }
        ring.Width = (t.Width + 12) / scale;
        ring.Height = (t.Height + 12) / scale;
        var p = Local(t.X - 6, t.Y - 6);
        Canvas.SetLeft(ring, p.X);
        Canvas.SetTop(ring, p.Y);
        ring.IsVisible = true;
        pulseAt = clock.Elapsed.TotalSeconds;
    }

    void Animate()
    {
        var now = clock.Elapsed.TotalSeconds;
        // The line's colors turn once every eight seconds; the glow breathes.
        var angle = now / 8 * Math.PI * 2;
        lineBrush.StartPoint = new RelativePoint(0.5 + 0.5 * Math.Cos(angle), 0.5 + 0.5 * Math.Sin(angle), RelativeUnit.Relative);
        lineBrush.EndPoint = new RelativePoint(0.5 - 0.5 * Math.Cos(angle), 0.5 - 0.5 * Math.Sin(angle), RelativeUnit.Relative);
        edge.Opacity = 0.85 - 0.15 * (0.5 + 0.5 * Math.Sin(now * Math.PI / 1.8));

        if (glide is { } g)
        {
            var t = g.Seconds <= 0 ? 1 : Math.Clamp((now - g.Start) / g.Seconds, 0, 1);
            var e = t < 0.5 ? 4 * t * t * t : 1 - Math.Pow(-2 * t + 2, 3) / 2;
            Canvas.SetLeft(pointer, g.From.X + (g.To.X - g.From.X) * e);
            Canvas.SetTop(pointer, g.From.Y + (g.To.Y - g.From.Y) * e);
            if (t >= 1) glide = null;
        }
        if (rippleAt >= 0 && cursorAt is { } c)
        {
            var t = (now - rippleAt) / 0.38;
            Canvas.SetLeft(ripple, c.X - ripple.Width / 2);
            Canvas.SetTop(ripple, c.Y - ripple.Height / 2);
            ripple.RenderTransform = new ScaleTransform(0.3 + 0.9 * Math.Min(1, t), 0.3 + 0.9 * Math.Min(1, t));
            ripple.Opacity = Math.Max(0, 0.95 * (1 - t));
            if (t >= 1) rippleAt = -1;
        }
        if (pulseAt >= 0)
        {
            var t = Math.Min(1, (now - pulseAt) / 0.35);
            var s = 1.12 - 0.12 * (1 - (1 - t) * (1 - t));
            ring.RenderTransform = new ScaleTransform(s, s);
            if (t >= 1) pulseAt = -1;
        }
    }
}
