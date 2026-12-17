using System.Diagnostics;

namespace Capsay;

/// Sleep and screen lock, from systemd-logind. `Changed(true)` means nobody is at the computer.
static class LinuxSession
{
    public static event Action<bool>? Changed;
    static readonly List<Process> Watchers = [];

    public static void Start()
    {
        Watch(["monitor", "--system", "--dest", "org.freedesktop.login1", "--object-path", "/org/freedesktop/login1"], line =>
        {
            if (line.Contains("PrepareForSleep")) Changed?.Invoke(line.Contains("true"));
        });
        var session = Environment.GetEnvironmentVariable("XDG_SESSION_ID");
        if (session is { Length: > 0 })
            Watch(["monitor", "--system", "--dest", "org.freedesktop.login1", "--object-path", $"/org/freedesktop/login1/session/{session}"], line =>
            {
                if (line.Contains(".Lock ") || line.EndsWith(".Lock ()")) Changed?.Invoke(true);
                else if (line.Contains(".Unlock")) Changed?.Invoke(false);
            });
        // GNOME's own screen shield, which is what most lock screens are.
        Watch(["monitor", "--session", "--dest", "org.gnome.ScreenSaver", "--object-path", "/org/gnome/ScreenSaver"], line =>
        {
            if (line.Contains("ActiveChanged")) Changed?.Invoke(line.Contains("true"));
        });
    }

    static void Watch(string[] args, Action<string> line)
    {
        if (!Sh.Has("gdbus")) return;
        try
        {
            var start = new ProcessStartInfo("gdbus") { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true };
            foreach (var a in args) start.ArgumentList.Add(a);
            var p = Process.Start(start)!;
            p.OutputDataReceived += (_, e) => { if (e.Data != null) line(e.Data); };
            p.ErrorDataReceived += (_, _) => { };
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            Watchers.Add(p);
            Job.Add(p);
        }
        catch (Exception e) { Log.Error("session watch: " + e.Message); }
    }

    public static void Stop()
    {
        foreach (var p in Watchers) try { p.Kill(); } catch { }
        Watchers.Clear();
    }
}
