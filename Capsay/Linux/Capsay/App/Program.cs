using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;

namespace Capsay;

/// The Avalonia application. Capsay has no main window: it lives in the tray.
sealed class LinuxApp : Avalonia.Application
{
    static CapsayApp? capsay;
    static IClassicDesktopStyleApplicationLifetime? lifetime;

    public override void Initialize()
    {
        Styles.Add(new FluentTheme());
        RequestedThemeVariant = ThemeVariant.Dark;
    }

    public override void OnFrameworkInitializationCompleted()
    {
        lifetime = ApplicationLifetime as IClassicDesktopStyleApplicationLifetime;
        // Keep running whatever goes wrong: Caps Lock must keep working.
        Avalonia.Threading.Dispatcher.UIThread.UnhandledException += (_, e) => { Log.Error("unhandled: " + e.Exception); e.Handled = true; };
        if (lifetime != null) lifetime.ShutdownMode = ShutdownMode.OnExplicitShutdown;
        // A window that never shows gives Capsay the list of displays.
        var probe = new Window { Width = 1, Height = 1, ShowInTaskbar = false, SystemDecorations = SystemDecorations.None, Opacity = 0 };
        Monitors.Update(probe.Screens);
        probe.Screens.Changed += (_, _) => Monitors.Update(probe.Screens);
        try
        {
            capsay = new CapsayApp();
            capsay.Start();
            Log.Info($"started (Linux {Environment.OSVersion.Version}, {(Sh.IsWayland ? "Wayland" : "X11")}, {Sh.Desktop})");
        }
        catch (Exception e)
        {
            Log.Error("start failed: " + e);
            _ = Dialog.Say("Capsay couldn't start:\n" + e.Message).ContinueWith(_ => Quit(1));
        }
        base.OnFrameworkInitializationCompleted();
    }

    public static void Quit(int code = 0)
    {
        try { capsay?.Stop(); } catch (Exception e) { Log.Error("stop: " + e.Message); }
        capsay = null;
        lifetime?.Shutdown(code);
    }
}

static class Program
{
    static FileStream? held; // kept open while Capsay runs
    [STAThread]
    static int Main(string[] args)
    {
        // One Capsay at a time: two would fight over Caps Lock.
        FileStream? lockFile = null;
        for (int i = 0; i < (args.Contains("--updated") ? 60 : 1) && lockFile == null; i++)
        {
            try { lockFile = new FileStream(Path.Combine(Paths.Local, "capsay.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException) { Thread.Sleep(500); } // started by an update: the old Capsay is still closing
        }
        if (lockFile == null)
        {
            Sh.Run("notify-send", "--app-name=Capsay", "Capsay is already running", "Look for its keycap icon in the top bar.");
            return 0;
        }
        held = lockFile;
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Error("fatal: " + e.ExceptionObject);
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Error("task: " + e.Exception.Message); e.SetObserved(); };
        // Avalonia draws with X11 (through XWayland on a Wayland session).
        return AppBuilder.Configure<LinuxApp>()
            .UsePlatformDetect()
            .With(new X11PlatformOptions { EnableIme = false })
            .StartWithClassicDesktopLifetime(args, ShutdownMode.OnExplicitShutdown);
    }
}
