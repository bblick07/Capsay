namespace Capsay;

/// The displays, in screen pixels, as Avalonia reports them. Refreshed on the UI thread, read anywhere.
static class Monitors
{
    public readonly record struct Monitor(Native.RECT Bounds, Native.RECT Work, double Scale);

    static volatile Monitor[] all = [];

    public static IReadOnlyList<Monitor> All => all;

    public static void Update(Avalonia.Controls.Screens screens)
    {
        static Native.RECT R(Avalonia.PixelRect r) => new() { Left = r.X, Top = r.Y, Right = r.Right, Bottom = r.Bottom };
        all = screens.All.Select(s => new Monitor(R(s.Bounds), R(s.WorkingArea), s.Scaling)).ToArray();
    }

    /// The display containing a point, else the first.
    public static Monitor At(int x, int y)
    {
        var list = all;
        foreach (var m in list) if (x >= m.Bounds.Left && x < m.Bounds.Right && y >= m.Bounds.Top && y < m.Bounds.Bottom) return m;
        if (list.Length > 0) return list[0];
        var (w, h) = X11.ScreenSize();
        var r = new Native.RECT { Right = Math.Max(w, 1920), Bottom = Math.Max(h, 1080) };
        return new Monitor(r, r, 1);
    }
}
