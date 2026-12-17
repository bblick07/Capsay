// The few WPF types the shared code uses, built on Avalonia, so those files compile on Linux unchanged.
namespace System.Windows
{
    public struct Point(double x, double y)
    {
        public double X { get; set; } = x;
        public double Y { get; set; } = y;
        public static Vector operator -(Point a, Point b) => new(a.X - b.X, a.Y - b.Y);
        public override readonly string ToString() => $"{X},{Y}";
    }

    public readonly record struct Vector(double X, double Y)
    {
        public double Length => Math.Sqrt(X * X + Y * Y);
    }

    public struct Rect
    {
        public double X, Y, Width, Height;
        public Rect(double x, double y, double width, double height) { X = x; Y = y; Width = Math.Max(0, width); Height = Math.Max(0, height); }
        public static Rect Empty => new() { X = double.PositiveInfinity, Y = double.PositiveInfinity };
        public readonly bool IsEmpty => double.IsPositiveInfinity(X) || Width < 0;
        public readonly double Left => X;
        public readonly double Top => Y;
        public readonly double Right => X + Width;
        public readonly double Bottom => Y + Height;
        public readonly bool Contains(Point p) => !IsEmpty && p.X >= X && p.X <= Right && p.Y >= Y && p.Y <= Bottom;
        public readonly bool Contains(Rect r) => !IsEmpty && !r.IsEmpty && r.X >= X && r.Right <= Right && r.Y >= Y && r.Bottom <= Bottom;
        public readonly bool IntersectsWith(Rect r) => !IsEmpty && !r.IsEmpty && r.Left <= Right && r.Right >= Left && r.Top <= Bottom && r.Bottom >= Top;
        public void Inflate(double width, double height) { X -= width; Y -= height; Width = Math.Max(0, Width + 2 * width); Height = Math.Max(0, Height + 2 * height); }
        public readonly override string ToString() => $"{X},{Y},{Width},{Height}";
    }

    /// `Application.Current.Dispatcher` as the shared code uses it.
    public sealed class Application
    {
        public static Application Current { get; } = new();
        public Threading.Dispatcher Dispatcher { get; } = Threading.Dispatcher.CurrentDispatcher;
        public void Shutdown(int code = 0) => Capsay.LinuxApp.Quit(code);
    }
}

namespace System.Windows.Threading
{
    using Ava = Avalonia.Threading;

    public enum DispatcherPriority { Normal, Background, Input, Loaded, Render, Send, ApplicationIdle, ContextIdle }

    public sealed class DispatcherOperation(Task task)
    {
        public Task Task { get; } = task;
    }

    public sealed class DispatcherOperation<T>(Task<T> task)
    {
        public Task<T> Task { get; } = task;
    }

    public sealed class Dispatcher
    {
        public static Dispatcher CurrentDispatcher { get; } = new();
        static Ava.Dispatcher Ui => Ava.Dispatcher.UIThread;
        internal static Ava.DispatcherPriority Map(DispatcherPriority p) => p switch
        {
            DispatcherPriority.Background or DispatcherPriority.ApplicationIdle or DispatcherPriority.ContextIdle => Ava.DispatcherPriority.Background,
            DispatcherPriority.Input => Ava.DispatcherPriority.Input,
            DispatcherPriority.Loaded => Ava.DispatcherPriority.Loaded,
            DispatcherPriority.Render => Ava.DispatcherPriority.Render,
            DispatcherPriority.Send => Ava.DispatcherPriority.Send,
            _ => Ava.DispatcherPriority.Normal,
        };
        public bool CheckAccess() => Ui.CheckAccess();
        public DispatcherOperation BeginInvoke(Action action) => new(Ui.InvokeAsync(action).GetTask());
        public DispatcherOperation BeginInvoke(DispatcherPriority priority, Action action) => new(Ui.InvokeAsync(action, Map(priority)).GetTask());
        public DispatcherOperation BeginInvoke(Delegate action, params object?[] args) => new(Ui.InvokeAsync(() => { action.DynamicInvoke(args); }).GetTask());
        public void Invoke(Action action) { if (Ui.CheckAccess()) action(); else Ui.Invoke(action); }
        public T Invoke<T>(Func<T> func) => Ui.CheckAccess() ? func() : Ui.Invoke(func);
        public DispatcherOperation InvokeAsync(Action action) => new(Ui.InvokeAsync(action).GetTask());
        public DispatcherOperation<T> InvokeAsync<T>(Func<T> func) => new(Ui.InvokeAsync(func).GetTask());
    }

    public class DispatcherTimer : Ava.DispatcherTimer
    {
        public DispatcherTimer() { }
        public DispatcherTimer(DispatcherPriority priority) : base(System.Windows.Threading.Dispatcher.Map(priority)) { }
    }
}

namespace System.Media
{
    /// The desktop's own notification sounds.
    public sealed class SystemSound(string name)
    {
        public void Play() => Task.Run(() =>
        {
            if (Capsay.Sh.Run("canberra-gtk-play", "-i", name).Ok) return;
            var file = $"/usr/share/sounds/freedesktop/stereo/{name}.oga";
            if (File.Exists(file)) Capsay.Sh.Run("paplay", file);
        });
    }

    public static class SystemSounds
    {
        public static SystemSound Asterisk { get; } = new("message");
        public static SystemSound Exclamation { get; } = new("dialog-warning");
        public static SystemSound Beep { get; } = new("bell");
    }
}

namespace System.Media
{
    public sealed class SoundPlayer(string path)
    {
        public void Play() => Task.Run(() => Capsay.Sh.Run("paplay", path));
    }
}
