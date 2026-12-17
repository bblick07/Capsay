using System.Windows;

namespace Capsay;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if (args is ["--apply", var home, var pid] && int.TryParse(pid, out var old))
        {
            Updater.Apply(home, old);
            return 0;
        }
        // One Capsay at a time: two would fight over Caps Lock.
        using var single = new Mutex(true, @"Local\Capsay.SingleInstance", out var first);
        // Started by an update: give the old Capsay a moment to close.
        if (!first && args.Contains("--updated"))
            try { first = single.WaitOne(TimeSpan.FromSeconds(30)); } catch (AbandonedMutexException) { first = true; }
        if (!first)
        {
            MessageBox.Show("Capsay is already running. Look for its keycap icon in the system tray (click ^ next to the clock).", "Capsay",
                MessageBoxButton.OK, MessageBoxImage.Information);
            return 0;
        }

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        CapsayApp? capsay = null;
        app.DispatcherUnhandledException += (_, e) =>
        {
            Log.Error("unhandled: " + e.Exception);
            e.Handled = true; // keep running: Caps Lock must keep working
        };
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Error("fatal: " + e.ExceptionObject);
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Error("task: " + e.Exception.Message); e.SetObserved(); };
        app.Startup += (_, _) =>
        {
            try
            {
                capsay = new CapsayApp();
                capsay.Start();
                Updater.CleanUp();
                Log.Info("started");
            }
            catch (Exception e)
            {
                Log.Error("start failed: " + e);
                MessageBox.Show("Capsay couldn't start:\n" + e.Message, "Capsay", MessageBoxButton.OK, MessageBoxImage.Error);
                app.Shutdown(1);
            }
        };
        app.Exit += (_, _) => capsay?.Stop();
        return app.Run();
    }
}
