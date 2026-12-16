using System.Runtime.InteropServices;

namespace Capsay;

/// Remembers the last app in front other than Capsay, so "what's on my screen?" reads that app
/// even when Capsay's own Settings window or panel has just taken focus. Lives on the UI thread.
static class AppWatcher
{
    const uint EVENT_SYSTEM_FOREGROUND = 0x0003, WINEVENT_OUTOFCONTEXT = 0;
    delegate void WinEventProc(IntPtr hook, uint type, IntPtr hWnd, int idObject, int idChild, uint thread, uint time);
    [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr module, WinEventProc proc, uint pid, uint thread, uint flags);

    static WinEventProc? proc; // kept alive while hooked
    static ForegroundApp? lastOther;

    /// Apps opened or switched to, in order, for "go back to the first app".
    public static event Action<ForegroundApp>? Activated;

    public static void Start()
    {
        if (proc != null) return;
        Note(ForegroundApp.Current());
        proc = (_, _, hWnd, _, _, _, _) => { if (hWnd != IntPtr.Zero) Note(ForegroundApp.Of(hWnd)); };
        SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, IntPtr.Zero, proc, 0, 0, WINEVENT_OUTOFCONTEXT);
    }

    static void Note(ForegroundApp? app)
    {
        if (app == null || app.IsSelf || app.Process is "" or "explorer" && Native.TitleOf(app.Window).Length == 0) return;
        lastOther = app;
        Activated?.Invoke(app);
    }

    /// The app in front, or the one before it if that is Capsay. Only for reading: keys and
    /// clicks always go to whatever is really in front.
    public static ForegroundApp? ForReading
    {
        get
        {
            var front = ForegroundApp.Current();
            if (front != null && !front.IsSelf) return front;
            return lastOther != null && Native.IsWindow(lastOther.Window) ? lastOther : front;
        }
    }
}
