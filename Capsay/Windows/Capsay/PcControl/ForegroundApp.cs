using System.Diagnostics;

namespace Capsay;

/// The app whose window is in front.
sealed record ForegroundApp(IntPtr Window, uint Pid, string Process, string Name)
{
    static readonly HashSet<string> Browsers = ["chrome", "msedge", "firefox", "brave", "opera", "vivaldi", "arc", "chromium", "iexplore", "librewolf", "waterfox", "zen", "thorium"];
    static readonly HashSet<string> Chromium = ["chrome", "msedge", "brave", "opera", "vivaldi", "arc", "chromium", "thorium", "spotify", "discord", "slack", "code", "teams", "ms-teams", "whatsapp", "notion", "obsidian", "claude", "chatgpt", "figma"];

    public bool IsBrowser => Browsers.Contains(Process);
    /// Chromium and Electron build their accessibility tree only once asked, which takes a moment.
    public bool IsChromium => Chromium.Contains(Process);
    public bool IsSelf => Pid == (uint)Environment.ProcessId;

    public static ForegroundApp? Current()
    {
        var hWnd = Native.GetForegroundWindow();
        return hWnd == IntPtr.Zero ? null : Of(hWnd);
    }

    public static ForegroundApp Of(IntPtr hWnd)
    {
        var pid = Native.ProcessOf(hWnd);
        string process = "", name = "";
        try
        {
            using var p = System.Diagnostics.Process.GetProcessById((int)pid);
            process = p.ProcessName.ToLowerInvariant();
            try { name = p.MainModule?.FileVersionInfo.FileDescription ?? ""; } catch { }
        }
        catch { }
        // Store apps all live in ApplicationFrameHost; the window title is the app's own name.
        if (process == "applicationframehost" || name.Length == 0 || name.Contains("Host", StringComparison.Ordinal))
        {
            var title = Native.TitleOf(hWnd);
            var dash = title.LastIndexOf(" - ", StringComparison.Ordinal);
            name = dash >= 0 ? title[(dash + 3)..] : title;
        }
        if (name.Length == 0) name = process.Length > 0 ? char.ToUpperInvariant(process[0]) + process[1..] : "this app";
        return new ForegroundApp(hWnd, pid, process, name.Trim());
    }

    public static async Task WaitUntilInFront(Func<ForegroundApp, bool> matches, CancellationToken token)
    {
        for (int i = 0; i < 40; i++)
        {
            if (Current() is { } app && matches(app)) break;
            await Task.Delay(75, token);
        }
        await Task.Delay(250, token); // let its window take focus
    }
}
