namespace Capsay;

/// Remembers the last app in front other than Capsay, so "what's on my screen?" reads that app
/// even when Capsay's own Settings window or panel has just taken focus. Looks a few times a second.
static class AppWatcher
{
    static ForegroundApp? lastOther;
    static IntPtr lastWindow;
    static Timer? timer;
    static volatile uint frontPid;

    /// The app in front's process, for the key monitor, which can't wait to ask.
    public static uint FrontPid => frontPid;

    /// Apps opened or switched to, in order, for "go back to the first app".
    public static event Action<ForegroundApp>? Activated;

    public static void Start()
    {
        if (timer != null) return;
        timer = new Timer(_ =>
        {
            try
            {
                var w = Native.GetForegroundWindow();
                if (w == lastWindow) return;
                lastWindow = w;
                if (w == IntPtr.Zero) return;
                var app = ForegroundApp.Of(w);
                frontPid = app.Pid;
                System.Windows.Application.Current.Dispatcher.BeginInvoke(() => Note(app));
            }
            catch (Exception e) { Log.Error("watching apps: " + e.Message); }
        }, null, 0, 400);
    }

    static void Note(ForegroundApp? app)
    {
        if (app == null || app.IsSelf || app.Process is "" or "gnome-shell" or "plasmashell" or "xdg-desktop-portal-gnome") return;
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
