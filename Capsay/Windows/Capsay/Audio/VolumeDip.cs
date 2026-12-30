namespace Capsay;

/// Turns the computer down while someone talks to hands-free, and back to where it was afterwards.
static class VolumeDip
{
    static int? before;
    static int lowered;
    /// One change at a time, off the main thread: asking for the volume can take a moment.
    static Task last = Task.CompletedTask;
    static readonly object gate = new();

    static Task Next(Action change) { lock (gate) return last = last.ContinueWith(_ => { try { change(); } catch { } }, TaskScheduler.Default); }

    public static void Down() => Next(() =>
    {
        if (before != null || SystemControl.ReadVolume() is not { } now || now <= 5) return;
        before = now;
        SystemControl.WriteVolume(now * 3 / 10);
        lowered = SystemControl.ReadVolume() ?? now * 3 / 10;
    });

    public static Task Up() => Next(() =>
    {
        if (before is not { } level) return;
        before = null;
        // Changed by hand in the meantime: theirs stays.
        if (SystemControl.ReadVolume() is { } now && Math.Abs(now - lowered) <= 2) SystemControl.WriteVolume(level);
    });
}
