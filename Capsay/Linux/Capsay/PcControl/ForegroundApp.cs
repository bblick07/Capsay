namespace Capsay;

/// The app whose window is in front.
sealed record ForegroundApp(IntPtr Window, uint Pid, string Process, string Name)
{
    static readonly HashSet<string> Browsers = ["chrome", "google-chrome", "chromium", "chromium-browser", "firefox", "firefox-bin", "brave", "brave-browser",
        "opera", "vivaldi", "vivaldi-bin", "librewolf", "waterfox", "zen", "zen-bin", "thorium", "msedge", "microsoft-edge", "epiphany"];
    static readonly HashSet<string> Chromium = ["chrome", "google-chrome", "chromium", "chromium-browser", "brave", "brave-browser", "opera", "vivaldi",
        "vivaldi-bin", "thorium", "msedge", "microsoft-edge", "spotify", "discord", "slack", "code", "teams", "obsidian", "notion", "figma-linux", "signal-desktop", "electron"];

    public bool IsBrowser => Browsers.Contains(Process);
    /// Chromium and Electron build their accessibility tree only once asked, which takes a moment.
    public bool IsChromium => Chromium.Contains(Process);
    public bool IsSelf => Pid == (uint)Environment.ProcessId;

    public static ForegroundApp? Current()
    {
        var w = Native.GetForegroundWindow();
        return w == IntPtr.Zero ? null : Of(w);
    }

    /// The program's own name: the file it runs, which is steadier than the short name Linux keeps.
    public static string ProcessName(int pid)
    {
        try
        {
            var exe = Path.GetFileName(new FileInfo($"/proc/{pid}/exe").LinkTarget ?? "");
            if (exe is "" or "python3" or "python" or "java" or "electron" or "bwrap" or "node")
            {
                // Run through an interpreter or sandbox: the name it calls itself is better.
                var comm = File.ReadAllText($"/proc/{pid}/comm").Trim();
                if (comm.Length > 0) exe = comm;
            }
            return exe.ToLowerInvariant();
        }
        catch
        {
            try { return File.ReadAllText($"/proc/{pid}/comm").Trim().ToLowerInvariant(); } catch { return ""; }
        }
    }

    static readonly Dictionary<string, string> Names = new()
    {
        ["chrome"] = "Google Chrome", ["google-chrome"] = "Google Chrome", ["chromium"] = "Chromium", ["chromium-browser"] = "Chromium", ["firefox"] = "Firefox",
        ["firefox-bin"] = "Firefox", ["brave"] = "Brave", ["brave-browser"] = "Brave", ["code"] = "Visual Studio Code", ["gnome-terminal-server"] = "Terminal",
        ["ptyxis"] = "Terminal", ["kgx"] = "Terminal", ["konsole"] = "Konsole", ["nautilus"] = "Files", ["dolphin"] = "Dolphin", ["gnome-text-editor"] = "Text Editor",
        ["gedit"] = "Text Editor", ["soffice.bin"] = "LibreOffice", ["thunderbird"] = "Thunderbird", ["spotify"] = "Spotify", ["discord"] = "Discord", ["slack"] = "Slack",
        ["gnome-control-center"] = "Settings", ["systemsettings"] = "System Settings", ["gnome-calculator"] = "Calculator", ["evince"] = "Document Viewer",
        ["vlc"] = "VLC", ["gimp-2.10"] = "GIMP", ["gimp"] = "GIMP", ["obsidian"] = "Obsidian", ["msedge"] = "Microsoft Edge", ["microsoft-edge"] = "Microsoft Edge",
        ["vivaldi-bin"] = "Vivaldi", ["opera"] = "Opera", ["signal-desktop"] = "Signal", ["gnome-system-monitor"] = "System Monitor", ["eog"] = "Image Viewer",
    };

    public static string Friendly(string process)
    {
        if (Names.TryGetValue(process, out var name)) return name;
        if (process.Length == 0) return "this app";
        var words = process.Replace('-', ' ').Replace('_', ' ').Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return string.Join(" ", words.Select(w => char.ToUpperInvariant(w[0]) + w[1..]));
    }

    public static ForegroundApp Of(IntPtr w)
    {
        var pid = Native.ProcessOf(w);
        var process = pid == 0 ? "" : ProcessName((int)pid);
        return new ForegroundApp(w, pid, process, Friendly(process));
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
