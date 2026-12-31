#if !LINUX
using NAudio.CoreAudioApi;
#endif

namespace Capsay;

/// Keeps the music player low while hands-free listens through the speakers, so that it doesn't take the
/// singer for the person. Only the player goes down: Capsay's own voice stays as loud as it was.
static class MusicDip
{
    const int Low = 15;
    /// What each was at, kept on disk so a crash can't leave the music quiet for good.
    static readonly string Kept = Path.Combine(Paths.Local, "music-before.txt");
    static readonly Dictionary<string, int> before = Load();
    static Task last = Task.CompletedTask;
    static readonly object gate = new();
    static volatile bool listening;

    /// One at a time and in order, off the main thread.
    static Task Next(Action change) { lock (gate) return last = last.ContinueWith(_ => { try { change(); } catch { } }, TaskScheduler.Default); }

    /// Called at the start of every turn: a song may have started since the last one.
    public static void Down()
    {
        listening = true;
        Next(() =>
        {
            if (!listening || AudioOutput.IsPrivate) return;
            Players((name, get, set) =>
            {
                if (before.ContainsKey(name) || get() is not (> Low and var was)) return;
                before[name] = was;
                Save();
                set(Low);
            });
        });
    }

    public static Task Up()
    {
        listening = false;
        return Next(() =>
        {
            if (before.Count == 0) return;
            // Changed by hand in the meantime: theirs stays.
            Players((name, get, set) => { if (before.TryGetValue(name, out var was) && Math.Abs(get() - Low) <= 2) set(was); }, playing: false);
            before.Clear();
            Save();
        });
    }

    static Dictionary<string, int> Load()
    {
        var kept = new Dictionary<string, int>();
        try
        {
            foreach (var line in File.ReadAllLines(Kept))
                if (line.Split('\t') is [var name, var at] && int.TryParse(at, out var level)) kept[name] = level;
        }
        catch { }
        return kept;
    }

    static void Save()
    {
        try { if (before.Count == 0) File.Delete(Kept); else File.WriteAllLines(Kept, before.Select(b => $"{b.Key}\t{b.Value}")); } catch { }
    }

#if LINUX
    static void Players(Action<string, Func<int>, Action<int>> each, bool playing = true)
    {
        if (!Sh.Has("playerctl")) return;
        foreach (var p in Sh.Run("playerctl", "-l").Out.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Trim()))
        {
            if (playing && Sh.Run("playerctl", "-p", p, "status").Out.Trim() != "Playing") continue;
            each(p, () => double.TryParse(Sh.Run("playerctl", "-p", p, "volume").Out.Trim(), System.Globalization.CultureInfo.InvariantCulture, out var v) ? (int)Math.Round(v * 100) : 0,
                at => Sh.Run("playerctl", "-p", p, "volume", (at / 100.0).ToString(System.Globalization.CultureInfo.InvariantCulture)));
        }
    }
#else
    /// The music apps' own sliders in the volume mixer.
    static readonly string[] Apps = ["spotify", "applemusic", "itunes", "music.ui", "microsoft.media.player", "vlc", "tidal", "deezer"];

    static void Players(Action<string, Func<int>, Action<int>> each, bool playing = true)
    {
        using var enumerator = new MMDeviceEnumerator();
        using var device = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
        var sessions = device.AudioSessionManager.Sessions;
        for (int i = 0; i < sessions.Count; i++)
        {
            using var session = sessions[i];
            string name;
            try { using var process = System.Diagnostics.Process.GetProcessById((int)session.GetProcessID); name = process.ProcessName.ToLowerInvariant(); } catch { continue; }
            if (!Apps.Contains(name) || playing && session.State != NAudio.CoreAudioApi.Interfaces.AudioSessionState.AudioSessionStateActive) continue;
            var slider = session.SimpleAudioVolume;
            each(name, () => (int)Math.Round(slider.Volume * 100), at => slider.Volume = at / 100f);
        }
    }
#endif
}
