using Avalonia;
using Avalonia.Controls;

namespace Capsay;

/// Capsay's own windows: where they take clicks, letting Capsay's clicks through them, and keeping
/// them out of the pictures taken of the screen.
static class OwnWindows
{
    sealed class Entry { public List<(int X, int Y, int Width, int Height)> Areas = []; public int X, Y; public bool Visible; }
    static readonly Dictionary<Window, Entry> Clickable = [];
    static readonly HashSet<Window> Hidden = [];
    static readonly object Gate = new();
    static int passing;

    static nuint Handle(Window w) => (nuint)(w.TryGetPlatformHandle()?.Handle ?? IntPtr.Zero);

    /// The parts of a window that take clicks, in window pixels; anywhere else clicks fall through.
    /// Call it on the UI thread.
    public static void SetClickable(Window window, List<(int X, int Y, int Width, int Height)> areas)
    {
        lock (Gate)
        {
            if (!Clickable.TryGetValue(window, out var entry))
            {
                Clickable[window] = entry = new Entry();
                window.PositionChanged += (_, e) => { lock (Gate) (entry.X, entry.Y) = (e.Point.X, e.Point.Y); };
                window.PropertyChanged += (_, e) => { if (e.Property == Visual.IsVisibleProperty) lock (Gate) entry.Visible = window.IsVisible; };
            }
            entry.Areas = areas;
            (entry.X, entry.Y, entry.Visible) = (window.Position.X, window.Position.Y, window.IsVisible);
        }
        if (passing == 0) X11.InputShape(Handle(window), areas);
    }

    /// Whether a screen point is on a part of Capsay that takes clicks. Safe from any thread.
    public static bool Hit(int x, int y)
    {
        lock (Gate)
            foreach (var e in Clickable.Values)
                if (e.Visible && e.Areas.Any(a => x >= e.X + a.X && x < e.X + a.X + a.Width && y >= e.Y + a.Y && y < e.Y + a.Y + a.Height)) return true;
        return false;
    }

    /// Every window of Capsay's, made click-through while it clicks or scrolls.
    public static IDisposable PassThrough()
    {
        System.Windows.Application.Current.Dispatcher.Invoke(() =>
        {
            if (passing++ > 0) return;
            lock (Gate) foreach (var w in Clickable.Keys) X11.InputShape(Handle(w), []);
        });
        return new Scope(() => System.Windows.Application.Current.Dispatcher.Invoke(() =>
        {
            if (--passing > 0) return;
            lock (Gate) foreach (var (w, e) in Clickable) X11.InputShape(Handle(w), e.Areas);
        }));
    }

    public static void HideInPictures(Window window) { lock (Gate) Hidden.Add(window); }

    /// Hides Capsay's own windows for the moment a picture of the screen is taken.
    public static IDisposable OutOfPicture()
    {
        var hidden = System.Windows.Application.Current.Dispatcher.Invoke(() =>
        {
            List<Window> list;
            lock (Gate) list = Hidden.Where(w => w.IsVisible && w.Opacity > 0).ToList();
            foreach (var w in list) w.Opacity = 0;
            return list;
        });
        if (hidden.Count > 0) Thread.Sleep(70); // a frame or two for the compositor
        return new Scope(() => System.Windows.Application.Current.Dispatcher.BeginInvoke(() => { foreach (var w in hidden) w.Opacity = 1; }));
    }

    sealed class Scope(Action done) : IDisposable
    {
        int disposed;
        public void Dispose() { if (Interlocked.Exchange(ref disposed, 1) == 0) done(); }
    }

    /// A borderless, see-through window that stays on top, off the taskbar, and never takes focus.
    public static Window Overlay(string title)
    {
        var w = new Window
        {
            Title = title, SystemDecorations = SystemDecorations.None, TransparencyLevelHint = [WindowTransparencyLevel.Transparent],
            Background = Avalonia.Media.Brushes.Transparent, Topmost = true, ShowInTaskbar = false, ShowActivated = false, CanResize = false,
            Focusable = false, FontFamily = Theme.Font,
        };
        w.Opened += (_, _) => X11.MakeOverlay(Handle(w));
        return w;
    }

    /// The bounds of some controls, in a window's pixels.
    public static List<(int X, int Y, int Width, int Height)> Areas(Window window, IEnumerable<Avalonia.Controls.Control> controls)
    {
        var scale = window.RenderScaling;
        var list = new List<(int, int, int, int)>();
        foreach (var c in controls)
        {
            if (!c.IsEffectivelyVisible || c.Bounds.Width < 1) continue;
            if (c.TranslatePoint(new Avalonia.Point(0, 0), window) is not { } p) continue;
            list.Add(((int)(p.X * scale), (int)(p.Y * scale), (int)Math.Ceiling(c.Bounds.Width * scale), (int)Math.Ceiling(c.Bounds.Height * scale)));
        }
        return list;
    }
}
