using System.Diagnostics;
using Microsoft.Win32;
using NAudio.CoreAudioApi;
using Windows.Media.Control;

namespace Capsay;

/// Volume, dark mode, media, windows and notes, through Windows' own interfaces.
/// What the user said is only ever data, never part of a command line.
static class SystemControl
{
    public static async Task<string> Run(SystemCommand command, ForegroundApp? front, CancellationToken token)
    {
        switch (command)
        {
            case SystemCommand.Volume v:
                Speakers(e => { e.MasterVolumeLevelScalar = v.Value / 100f; if (v.Value > 0) e.Mute = false; });
                return $"Volume {v.Value}%";
            case SystemCommand.VolumeStep s:
                var now = 0;
                Speakers(e =>
                {
                    var value = Math.Clamp((int)Math.Round(e.MasterVolumeLevelScalar * 100) + s.By, 0, 100);
                    e.MasterVolumeLevelScalar = value / 100f;
                    if (value > 0) e.Mute = false;
                    now = value;
                });
                return $"Volume {now}%";
            case SystemCommand.Mute m:
                Speakers(e => e.Mute = m.On);
                return m.On ? "Muted" : "Unmuted";
            case SystemCommand.DarkMode d:
                return SetDarkMode(d.On) ? "Dark mode on" : "Dark mode off";
            case SystemCommand.Play: return await Media.Play(true, front, token);
            case SystemCommand.Pause: return await Media.Play(false, front, token);
            case SystemCommand.PlayVideo: return await Media.Play(true, front, token);
            case SystemCommand.PauseVideo: return await Media.Play(false, front, token);
            case SystemCommand.Next: return await Media.Skip(true);
            case SystemCommand.Previous: return await Media.Skip(false);
            case SystemCommand.Note n:
                var file = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Capsay Notes.txt");
                await File.AppendAllTextAsync(file, $"{DateTime.Now:g}  {n.Text}{Environment.NewLine}", token);
                return "Added a note to Capsay Notes in Documents";
            case SystemCommand.TileLeft or SystemCommand.TileRight:
                var left = command is SystemCommand.TileLeft;
                if (front == null || front.IsSelf || Native.ClassOf(front.Window) is "Progman" or "WorkerW" or "Shell_TrayWnd") throw new SayException("There's no window to move.");
                var monitor = Native.MonitorFromWindow(front.Window, Native.MONITOR_DEFAULTTONEAREST);
                var info = new Native.MONITORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<Native.MONITORINFO>() };
                if (!Native.GetMonitorInfo(monitor, ref info)) throw new SayException("There's no window to move.");
                var area = info.rcWork;
                var half = area.Width / 2;
                UiaScanner.Place(front.Window, new Native.RECT
                {
                    Left = left ? area.Left : area.Right - half, Top = area.Top, Right = left ? area.Left + half : area.Right, Bottom = area.Bottom,
                });
                return left ? "Moved to the left half" : "Moved to the right half";
            case SystemCommand.Quit q:
                var app = AppFinder.Running(q.App) ?? throw new SayException($"{q.App} isn't open.");
                var name = AppFinder.DisplayName(app);
                app.CloseMainWindow(); // polite: the app can still ask about unsaved work
                return $"Closed {name}";
        }
        throw new SayException("I can't do that.");
    }

    public static int? ReadVolume()
    {
        int? level = null;
        try { Speakers(e => level = e.Mute ? null : (int)Math.Round(e.MasterVolumeLevelScalar * 100)); } catch { }
        return level;
    }
    public static void WriteVolume(int percent) { try { Speakers(e => e.MasterVolumeLevelScalar = percent / 100f); } catch { } }

    static void Speakers(Action<AudioEndpointVolume> change)
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            using var device = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            change(device.AudioEndpointVolume);
        }
        catch (Exception e) when (e is not SayException) { throw new SayException("Windows has no speakers set up."); }
    }

    /// Sets apps and Windows itself to dark or light; null switches. Returns whether it is now dark.
    static bool SetDarkMode(bool? on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", true);
        var dark = on ?? (key.GetValue("AppsUseLightTheme") is int light && light == 1);
        key.SetValue("AppsUseLightTheme", dark ? 0 : 1, RegistryValueKind.DWord);
        key.SetValue("SystemUsesLightTheme", dark ? 0 : 1, RegistryValueKind.DWord);
        Native.SendMessageTimeout(Native.HWND_BROADCAST, Native.WM_SETTINGCHANGE, IntPtr.Zero, "ImmersiveColorSet", Native.SMTO_ABORTIFHUNG, 200, out _);
        return dark;
    }

    public static bool IsDark()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        return key?.GetValue("AppsUseLightTheme") is int light && light == 0;
    }
}

/// Whatever Windows considers "now playing": Spotify, a browser video, any app with media controls.
static class Media
{
    public static async Task<GlobalSystemMediaTransportControlsSessionManager?> Manager()
    {
        try { return await GlobalSystemMediaTransportControlsSessionManager.RequestAsync(); } catch { return null; }
    }

    public static bool IsPlaying(GlobalSystemMediaTransportControlsSession s)
    {
        try { return s.GetPlaybackInfo().PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing; } catch { return false; }
    }

    /// Plays or pauses, choosing the session that is actually playing (to pause) or the current one (to play).
    public static async Task<string> Play(bool play, ForegroundApp? front, CancellationToken token)
    {
        var manager = await Manager();
        if (manager != null)
        {
            var sessions = manager.GetSessions().ToList();
            if (!play)
            {
                var playing = sessions.Where(IsPlaying).ToList();
                if (playing.Count == 0) return sessions.Count == 0 ? "Nothing is playing" : "It's already paused";
                foreach (var s in playing) await s.TryPauseAsync();
                return $"Paused {Describe(playing[0])}";
            }
            var current = manager.GetCurrentSession() ?? sessions.FirstOrDefault();
            if (current != null)
            {
                if (IsPlaying(current)) return "It's already playing";
                if (await current.TryPlayAsync()) return $"Playing {Describe(current)}";
            }
        }
        InputInjector.Tap(Native.VK_MEDIA_PLAY_PAUSE);
        return play ? "Pressed play" : "Pressed pause";
    }

    public static async Task<string> Skip(bool next)
    {
        var current = (await Manager())?.GetCurrentSession();
        if (current != null && await (next ? current.TrySkipNextAsync() : current.TrySkipPreviousAsync()))
            return next ? "Skipped" : "Previous track";
        InputInjector.Tap(next ? Native.VK_MEDIA_NEXT_TRACK : Native.VK_MEDIA_PREV_TRACK);
        return next ? "Skipped" : "Previous track";
    }

    static string Describe(GlobalSystemMediaTransportControlsSession s)
    {
        var id = s.SourceAppUserModelId ?? "";
        if (id.Contains("Spotify", StringComparison.OrdinalIgnoreCase)) return "in Spotify";
        if (id.Contains("chrome", StringComparison.OrdinalIgnoreCase)) return "in Chrome";
        if (id.Contains("Edge", StringComparison.OrdinalIgnoreCase)) return "in Edge";
        if (id.Contains("firefox", StringComparison.OrdinalIgnoreCase)) return "in Firefox";
        return "";
    }

    public sealed record Track(string Id, string Name, string Artist, bool Playing);

    public static async Task<Track?> Current(string appContains)
    {
        var manager = await Manager();
        var session = manager?.GetSessions().FirstOrDefault(s => (s.SourceAppUserModelId ?? "").Contains(appContains, StringComparison.OrdinalIgnoreCase));
        if (session == null) return null;
        try
        {
            var props = await session.TryGetMediaPropertiesAsync();
            return new Track(props.Title + "|" + props.Artist + "|" + props.AlbumTitle, props.Title, props.Artist, IsPlaying(session));
        }
        catch { return null; }
    }

    public static async Task<bool> SetShuffle(string appContains, bool on)
    {
        var manager = await Manager();
        var session = manager?.GetSessions().FirstOrDefault(s => (s.SourceAppUserModelId ?? "").Contains(appContains, StringComparison.OrdinalIgnoreCase));
        if (session == null) return false;
        try { return await session.TryChangeShuffleActiveAsync(on); } catch { return false; }
    }
}

/// Finds apps by the name a person would say: everything in the Start menu, including Store apps.
static class AppFinder
{
    static readonly Dictionary<string, string> Nicknames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["vs code"] = "Visual Studio Code", ["vscode"] = "Visual Studio Code", ["code"] = "Visual Studio Code", ["chrome"] = "Google Chrome",
        ["edge"] = "Microsoft Edge", ["word"] = "Word", ["excel"] = "Excel", ["powerpoint"] = "PowerPoint", ["outlook"] = "Outlook",
        ["settings"] = "Settings", ["system settings"] = "Settings", ["control panel"] = "Control Panel", ["files"] = "File Explorer",
        ["file explorer"] = "File Explorer", ["explorer"] = "File Explorer", ["finder"] = "File Explorer", ["terminal"] = "Terminal",
        ["command prompt"] = "Command Prompt", ["notes"] = "Sticky Notes", ["sticky notes"] = "Sticky Notes", ["calculator"] = "Calculator",
        ["store"] = "Microsoft Store", ["app store"] = "Microsoft Store", ["photos"] = "Photos", ["mail"] = "Outlook", ["calendar"] = "Outlook",
        ["teams"] = "Microsoft Teams", ["task manager"] = "Task Manager", ["paint"] = "Paint", ["notepad"] = "Notepad", ["camera"] = "Camera",
        ["messages"] = "Phone Link", ["phone"] = "Phone Link", ["safari"] = "Microsoft Edge", ["music"] = "Media Player",
    };

    public sealed record App(string Name, string Target);

    static List<App>? cache;
    static DateTime cachedAt;

    public static string Resolve(string name) => Nicknames.TryGetValue(name.Trim(), out var real) ? real : name;

    /// Every app in the Start menu. Takes a moment the first time; cached for a minute.
    public static List<App> All()
    {
        if (cache != null && DateTime.UtcNow - cachedAt < TimeSpan.FromMinutes(1)) return cache;
        var list = new List<App>();
        try
        {
            var type = Type.GetTypeFromProgID("Shell.Application");
            dynamic shell = Activator.CreateInstance(type!)!;
            dynamic folder = shell.NameSpace("shell:AppsFolder");
            foreach (dynamic item in folder.Items())
            {
                string name = item.Name, path = item.Path;
                if (name.Length > 0 && path.Length > 0) list.Add(new App(name, path));
            }
        }
        catch (Exception e) { Log.Error("app list: " + e.Message); }
        cache = list;
        cachedAt = DateTime.UtcNow;
        return list;
    }

    /// Exact name first, then a unique name starting with it ("photoshop" finds "Adobe Photoshop 2026").
    public static App? Installed(string name)
    {
        var wanted = Text.Key(Resolve(name));
        if (wanted.Length == 0) return null;
        var apps = All();
        var exact = apps.FirstOrDefault(a => Text.Key(a.Name) == wanted);
        if (exact != null) return exact;
        if (wanted.Length < 3) return null;
        var close = apps.Where(a => Text.Key(a.Name).StartsWith(wanted) || Text.Key(a.Name).EndsWith(wanted)).ToList();
        if (close.Count == 1) return close[0];
        // "Spotify" vs "Spotify - Music and Podcasts": the shortest name, when it starts with what was said.
        var prefixed = close.Where(a => Text.Key(a.Name).StartsWith(wanted)).OrderBy(a => a.Name.Length).ToList();
        if (prefixed.Count > 0 && prefixed.Count <= 3) return prefixed[0];
        // Misheard: "Bodify" is Spotify.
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

    public static Process? Running(string name)
    {
        var wanted = Text.Key(Resolve(name));
        if (wanted.Length == 0) return null;
        var own = Environment.ProcessId;
        foreach (var p in Process.GetProcesses())
        {
            try
            {
                if (p.Id == own || p.MainWindowHandle == IntPtr.Zero) continue;
                if (Text.Key(p.ProcessName) == wanted || Text.Key(DisplayName(p)) == wanted) return p;
            }
            catch { }
        }
        // Misheard: "Bodify" is Spotify.
        var open = new List<Process>();
        foreach (var p in Process.GetProcesses())
        {
            try { if (p.Id != own && p.MainWindowHandle != IntPtr.Zero) open.Add(p); } catch { }
        }
        return Soundalike(wanted, open.Select(p => Text.Key(DisplayName(p))).ToList()) is int i ? open[i] : null;
    }

    public static string DisplayName(Process p)
    {
        try { var d = p.MainModule?.FileVersionInfo.FileDescription; if (!string.IsNullOrWhiteSpace(d)) return d; } catch { }
        return p.ProcessName;
    }

    public static void Launch(App app)
    {
        // Every Start menu entry, desktop or Store, opens through its shell path.
        Process.Start(new ProcessStartInfo("explorer.exe", "shell:AppsFolder\\" + app.Target) { UseShellExecute = false });
    }
}
