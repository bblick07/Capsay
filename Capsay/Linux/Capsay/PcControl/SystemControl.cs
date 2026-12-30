using System.Diagnostics;
using System.Text.RegularExpressions;

namespace Capsay;

/// Volume, dark mode, media, windows and notes, through the desktop's own tools.
/// What the user said is only ever data, passed as one argument, never part of a command line.
static class SystemControl
{
    public static async Task<string> Run(SystemCommand command, ForegroundApp? front, CancellationToken token)
    {
        switch (command)
        {
            case SystemCommand.Volume v:
                SetVolume(v.Value);
                return $"Volume {v.Value}%";
            case SystemCommand.VolumeStep s:
                var now = Math.Clamp((GetVolume() ?? 50) + s.By, 0, 100);
                SetVolume(now);
                return $"Volume {now}%";
            case SystemCommand.Mute m:
                Mute(m.On);
                return m.On ? "Muted" : "Unmuted";
            case SystemCommand.DarkMode d:
                return SetDarkMode(d.On) ? "Dark mode on" : "Dark mode off";
            case SystemCommand.Play or SystemCommand.PlayVideo: return await Media.Play(true, front, token);
            case SystemCommand.Pause or SystemCommand.PauseVideo: return await Media.Play(false, front, token);
            case SystemCommand.Next: return await Media.Skip(true);
            case SystemCommand.Previous: return await Media.Skip(false);
            case SystemCommand.Note n:
                var file = Path.Combine(LinuxPaths.Documents, "Capsay Notes.txt");
                await File.AppendAllTextAsync(file, $"{DateTime.Now:g}  {n.Text}{Environment.NewLine}", token);
                return "Added a note to Capsay Notes in Documents";
            case SystemCommand.TileLeft or SystemCommand.TileRight:
                var left = command is SystemCommand.TileLeft;
                if (front == null || front.IsSelf) throw new SayException("There's no window to move.");
                if (X11.Available && !Sh.Desktop.Contains("gnome"))
                {
                    var f = Native.FrameOf(front.Window);
                    var area = Monitors.At(f.Left + f.Width / 2, f.Top + f.Height / 2).Work;
                    var half = area.Width / 2;
                    X11.Place((nuint)front.Window, new Native.RECT { Left = left ? area.Left : area.Right - half, Top = area.Top, Right = left ? area.Left + half : area.Right, Bottom = area.Bottom });
                }
                else InputInjector.Press(new Shortcut(["win"], left ? "left" : "right")); // GNOME and KDE tile with Super + arrow
                return left ? "Moved to the left half" : "Moved to the right half";
            case SystemCommand.Quit q:
                var app = AppFinder.Running(q.App) ?? throw new SayException($"{q.App} isn't open.");
                var name = AppFinder.DisplayName(app);
                AppFinder.Close(app); // polite: the app can still ask about unsaved work
                return $"Closed {name}";
        }
        throw new SayException("I can't do that.");
    }

    public static int? ReadVolume() => GetVolume();
    public static void WriteVolume(int percent) { try { SetVolume(percent); } catch { } }

    static int? GetVolume()
    {
        var r = Sh.Run("pactl", "get-sink-volume", "@DEFAULT_SINK@");
        if (r.Ok && Regex.Match(r.Out, @"(\d+)%") is { Success: true } m) return int.Parse(m.Groups[1].Value);
        r = Sh.Run("wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@");
        if (r.Ok && Regex.Match(r.Out, @"(\d+\.\d+)") is { Success: true } w) return (int)Math.Round(double.Parse(w.Groups[1].Value, System.Globalization.CultureInfo.InvariantCulture) * 100);
        return null;
    }

    static void SetVolume(int percent)
    {
        if (Sh.Run("pactl", "set-sink-volume", "@DEFAULT_SINK@", $"{percent}%").Ok) { if (percent > 0) Sh.Run("pactl", "set-sink-mute", "@DEFAULT_SINK@", "0"); return; }
        if (Sh.Run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", $"{percent}%").Ok) { if (percent > 0) Sh.Run("wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "0"); return; }
        throw new SayException("Capsay couldn't reach the sound system (pactl or wpctl).");
    }

    static void Mute(bool on)
    {
        if (!Sh.Run("pactl", "set-sink-mute", "@DEFAULT_SINK@", on ? "1" : "0").Ok && !Sh.Run("wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", on ? "1" : "0").Ok)
            throw new SayException("Capsay couldn't reach the sound system (pactl or wpctl).");
    }

    /// Sets apps and the desktop to dark or light; null switches. Returns whether it is now dark.
    static bool SetDarkMode(bool? on)
    {
        var dark = on ?? !IsDark();
        if (Sh.Desktop.Contains("kde"))
        {
            if (!Sh.Run("plasma-apply-colorscheme", dark ? "BreezeDark" : "BreezeLight").Ok) throw new SayException("KDE didn't change its colors.");
            return dark;
        }
        if (!Sh.Run("gsettings", "set", "org.gnome.desktop.interface", "color-scheme", dark ? "prefer-dark" : "default").Ok)
            throw new SayException("This desktop doesn't let Capsay switch dark mode.");
        // Ubuntu's Yaru theme has its own dark variant for older apps.
        var theme = Sh.Run("gsettings", "get", "org.gnome.desktop.interface", "gtk-theme").Out.Trim().Trim('\'');
        if (theme.StartsWith("Yaru"))
        {
            var basis = theme.Replace("-dark", "");
            Sh.Run("gsettings", "set", "org.gnome.desktop.interface", "gtk-theme", dark ? basis + "-dark" : basis);
        }
        return dark;
    }

    public static bool IsDark()
    {
        if (Sh.Desktop.Contains("kde"))
            return Sh.Run("kreadconfig5", "--group", "General", "--key", "ColorScheme").Out.Contains("Dark", StringComparison.OrdinalIgnoreCase)
                || Sh.Run("kreadconfig6", "--group", "General", "--key", "ColorScheme").Out.Contains("Dark", StringComparison.OrdinalIgnoreCase);
        return Sh.Run("gsettings", "get", "org.gnome.desktop.interface", "color-scheme").Out.Contains("dark");
    }
}

/// Whatever the desktop considers "now playing" (MPRIS): Spotify, a browser video, any player.
static class Media
{
    static bool HasPlayerctl => Sh.Has("playerctl");

    static string Status(string? player = null)
    {
        var args = new List<string>();
        if (player != null) args.AddRange(["-p", player]);
        args.Add("status");
        return Sh.Run("playerctl", args).Out.Trim();
    }

    public static async Task<string> Play(bool play, ForegroundApp? front, CancellationToken token)
    {
        if (HasPlayerctl)
        {
            var players = Sh.Run("playerctl", "-l").Out.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Trim()).ToList();
            if (!play)
            {
                var playing = players.Where(p => Status(p) == "Playing").ToList();
                if (players.Count > 0 && playing.Count == 0) return "It's already paused";
                foreach (var p in playing) Sh.Run("playerctl", "-p", p, "pause");
                if (playing.Count > 0) return $"Paused {Describe(playing[0])}".TrimEnd();
            }
            else if (players.Count > 0)
            {
                if (Status() == "Playing") return "It's already playing";
                if (Sh.Run("playerctl", "play").Ok) return $"Playing {Describe(players[0])}".TrimEnd();
            }
        }
        await Task.Yield();
        InputInjector.Tap(Native.VK_MEDIA_PLAY_PAUSE);
        return play ? "Pressed play" : "Pressed pause";
    }

    public static Task<string> Skip(bool next)
    {
        if (!HasPlayerctl || !Sh.Run("playerctl", next ? "next" : "previous").Ok) InputInjector.Tap(next ? Native.VK_MEDIA_NEXT_TRACK : Native.VK_MEDIA_PREV_TRACK);
        return Task.FromResult(next ? "Skipped" : "Previous track");
    }

    static string Describe(string player)
    {
        if (player.Contains("spotify", StringComparison.OrdinalIgnoreCase)) return "in Spotify";
        if (player.Contains("chrom", StringComparison.OrdinalIgnoreCase)) return "in Chrome";
        if (player.Contains("firefox", StringComparison.OrdinalIgnoreCase)) return "in Firefox";
        return "";
    }

    public sealed record Track(string Id, string Name, string Artist, bool Playing);

    public static Task<Track?> Current(string appContains)
    {
        if (!HasPlayerctl) return Task.FromResult<Track?>(null);
        var player = appContains.ToLowerInvariant();
        var r = Sh.Run("playerctl", "-p", player, "metadata", "--format", "{{title}}\t{{artist}}\t{{album}}");
        if (!r.Ok) return Task.FromResult<Track?>(null);
        var f = r.Out.TrimEnd('\n').Split('\t');
        if (f.Length < 3) return Task.FromResult<Track?>(null);
        return Task.FromResult<Track?>(new Track(string.Join("|", f), f[0], f[1], Status(player) == "Playing"));
    }

    public static Task<bool> SetShuffle(string appContains, bool on) =>
        Task.FromResult(HasPlayerctl && Sh.Run("playerctl", "-p", appContains.ToLowerInvariant(), "shuffle", on ? "On" : "Off").Ok);
}

/// Finds apps by the name a person would say: every app with a menu entry (.desktop file),
/// including Flatpak and Snap apps.
static class AppFinder
{
    static readonly Dictionary<string, string> Nicknames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["vs code"] = "Visual Studio Code", ["vscode"] = "Visual Studio Code", ["code"] = "Visual Studio Code", ["chrome"] = "Google Chrome",
        ["settings"] = "Settings", ["system settings"] = "Settings", ["control panel"] = "Settings", ["files"] = "Files",
        ["file explorer"] = "Files", ["explorer"] = "Files", ["finder"] = "Files", ["file manager"] = "Files", ["terminal"] = "Terminal",
        ["command prompt"] = "Terminal", ["calculator"] = "Calculator", ["store"] = "App Center", ["app store"] = "App Center",
        ["software"] = "App Center", ["photos"] = "Image Viewer", ["task manager"] = "System Monitor", ["notepad"] = "Text Editor",
        ["text editor"] = "Text Editor", ["camera"] = "Camera", ["mail"] = "Thunderbird", ["calendar"] = "Calendar", ["music"] = "Rhythmbox",
        ["word"] = "LibreOffice Writer", ["excel"] = "LibreOffice Calc", ["powerpoint"] = "LibreOffice Impress", ["safari"] = "Firefox", ["edge"] = "Microsoft Edge",
    };

    public sealed record App(string Name, string Target);

    static List<App>? cache;
    static DateTime cachedAt;

    public static string Resolve(string name) => Nicknames.TryGetValue(name.Trim(), out var real) ? real : name;

    static IEnumerable<string> Folders()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var data = (Environment.GetEnvironmentVariable("XDG_DATA_DIRS") ?? "/usr/local/share:/usr/share").Split(':').ToList();
        data.Insert(0, Environment.GetEnvironmentVariable("XDG_DATA_HOME") ?? Path.Combine(home, ".local", "share"));
        data.AddRange(["/var/lib/flatpak/exports/share", Path.Combine(home, ".local/share/flatpak/exports/share"), "/var/lib/snapd/desktop"]);
        return data.Distinct().Select(d => Path.Combine(d, "applications")).Where(Directory.Exists);
    }

    /// Every app in the menu. Cached for a minute.
    public static List<App> All()
    {
        if (cache != null && DateTime.UtcNow - cachedAt < TimeSpan.FromMinutes(1)) return cache;
        var list = new List<App>();
        var seen = new HashSet<string>();
        var language = System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName;
        foreach (var folder in Folders())
            foreach (var file in Directory.EnumerateFiles(folder, "*.desktop", SearchOption.AllDirectories))
            {
                var id = Path.GetFileName(file);
                if (!seen.Add(id)) continue; // the user's own copy wins
                try
                {
                    string? name = null, localName = null;
                    bool hidden = false, entry = false;
                    foreach (var line in File.ReadLines(file))
                    {
                        if (line.StartsWith('[')) { if (entry) break; entry = line == "[Desktop Entry]"; continue; }
                        if (!entry) continue;
                        if (line.StartsWith("Name=")) name = line[5..];
                        else if (line.StartsWith($"Name[{language}]=")) localName = line[(line.IndexOf('=') + 1)..];
                        else if (line is "NoDisplay=true" or "Hidden=true" || line.StartsWith("Type=") && line != "Type=Application") hidden = true;
                    }
                    var shown = localName ?? name;
                    if (!hidden && !string.IsNullOrWhiteSpace(shown)) list.Add(new App(shown.Trim(), file));
                }
                catch { }
            }
        cache = list;
        cachedAt = DateTime.UtcNow;
        return list;
    }

    /// Exact name first, then a unique name starting with it ("gimp" finds "GNU Image Manipulation Program" by its file name too).
    public static App? Installed(string name)
    {
        var wanted = Text.Key(Resolve(name));
        if (wanted.Length == 0) return null;
        var apps = All();
        var exact = apps.FirstOrDefault(a => Text.Key(a.Name) == wanted)
            ?? apps.FirstOrDefault(a => Text.Key(Path.GetFileNameWithoutExtension(a.Target).Split('.').Last()) == wanted);
        if (exact != null) return exact;
        if (wanted.Length < 3) return null;
        var close = apps.Where(a => Text.Key(a.Name).StartsWith(wanted) || Text.Key(a.Name).EndsWith(wanted)).ToList();
        if (close.Count == 1) return close[0];
        var prefixed = close.Where(a => Text.Key(a.Name).StartsWith(wanted)).OrderBy(a => a.Name.Length).ToList();
        if (prefixed.Count > 0 && prefixed.Count <= 3) return prefixed[0];
        return close.Count == 0 && Soundalike(wanted, apps.Select(a => Text.Key(a.Name)).ToList()) is int i ? apps[i] : null;
    }

    /// The one name that sounds like what was heard, when it is long enough to judge and no other comes close.
    public static int? Soundalike(string heard, List<string> names)
    {
        if (ActionExecutor.Sites.ContainsKey(Text.Key(heard))) return null; // a site's name is not a misheard app
        var said = Text.Key(heard);
        if (said.Length < 5) return null;
        var target = HardWords.Sounds(HardWords.Letters(said));
        var scored = new List<(int Index, double Score)>();
        for (int i = 0; i < names.Count; i++)
        {
            var name = names[i];
            if (name.Length < 4 || Math.Abs(name.Length - said.Length) > 3) continue;
            var other = HardWords.Sounds(HardWords.Letters(name));
            var n = (double)Math.Max(Math.Max(target.Length, other.Length), 1);
            if (HardWords.Distance(target, other, n * 0.3) is double d) scored.Add((i, d / n));
        }
        if (scored.Count == 0) return null;
        scored.Sort((a, b) => a.Score.CompareTo(b.Score));
        if (scored.Count > 1 && scored[1].Score - scored[0].Score < 0.1 && names[scored[1].Index] != names[scored[0].Index]) return null;
        return scored[0].Index;
    }

    /// Processes with a window on screen (X11), or every app the accessibility tree lists.
    static List<Process> Windowed()
    {
        var own = Environment.ProcessId;
        var pids = X11.Available ? X11.Stacking().Select(X11.Pid).Where(p => p > 0 && p != own).Distinct().ToList() : [];
        var list = new List<Process>();
        foreach (var pid in pids) try { list.Add(Process.GetProcessById((int)pid)); } catch { }
        if (list.Count == 0)
            foreach (var p in Process.GetProcesses())
                try { if (p.Id != own && File.Exists($"/proc/{p.Id}/exe") && p.SessionId == Process.GetCurrentProcess().SessionId) list.Add(p); } catch { }
        return list;
    }

    public static Process? Running(string name)
    {
        var wanted = Text.Key(Resolve(name));
        if (wanted.Length == 0) return null;
        var open = Windowed();
        foreach (var p in open)
            try { if (Text.Key(ForegroundApp.ProcessName(p.Id)) == wanted || Text.Key(DisplayName(p)) == wanted) return p; } catch { }
        if (!X11.Available) return null; // without a window list, a guess could close the wrong process
        return Soundalike(wanted, open.Select(p => Text.Key(DisplayName(p))).ToList()) is int i ? open[i] : null;
    }

    public static string DisplayName(Process p) => ForegroundApp.Friendly(ForegroundApp.ProcessName(p.Id));

    /// The process's front window, or IntPtr.Zero.
    public static IntPtr WindowOf(int pid) => X11.Available ? (IntPtr)X11.Stacking().FirstOrDefault(w => X11.Pid(w) == pid) : (IntPtr)pid;

    public static void Close(Process p)
    {
        if (X11.Available)
        {
            var windows = X11.Stacking().Where(w => X11.Pid(w) == p.Id).ToList();
            foreach (var w in windows) X11.Close(w);
            if (windows.Count > 0) return;
        }
        Sh.Run("kill", "-TERM", p.Id.ToString()); // asks it to quit; it can still save its work
    }

    public static void Launch(App app)
    {
        var id = Path.GetFileNameWithoutExtension(app.Target);
        if (Sh.Launch("gtk-launch", id) || Sh.Launch("gio", "launch", app.Target)) return;
        throw new SayException($"{app.Name} didn't open.");
    }
}
