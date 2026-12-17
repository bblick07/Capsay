using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Windows;

namespace Capsay;

/// Plays things in Spotify. Named things go through its quick search (Ctrl+K), saved links
/// exactly. What started is read back from Windows' media controls, so the reply is never a guess.
static class Spotify
{
    static Settings S => Settings.Shared;

    /// Only Spotify's own identifiers, whatever else is on the clipboard.
    public static string? Uri(string text)
    {
        var t = text.Trim();
        var m = Regex.Match(t, @"^(?:https://open\.spotify\.com/(?:intl-[a-z]+/)?|spotify:)(playlist|album|artist|track|show)[/:]([A-Za-z0-9]{15,30})(?:[?].*)?$");
        return m.Success ? $"spotify:{m.Groups[1].Value}:{m.Groups[2].Value}" : null;
    }

    public static string Save(string name)
    {
        string clip = "";
        try { clip = Clipboard.GetText(); } catch { }
        var link = Uri(clip) ?? throw new SayException("Copy a Spotify link first: in Spotify, choose Share, then Copy link.");
        S.SpotifyLinks[PlaylistMatch.Key(name)] = link;
        S.Save();
        return $"Saved. Say \"play {name}\" or \"shuffle {name}\".";
    }

    static bool IsFront => ForegroundApp.Current()?.Process == "spotify";

#if LINUX
    static Process? Running => Process.GetProcessesByName("spotify").FirstOrDefault(p => WindowOf(p) != IntPtr.Zero);
    static IntPtr WindowOf(Process p) => AppFinder.WindowOf(p.Id);
#else
    static Process? Running => Process.GetProcessesByName("Spotify").FirstOrDefault(p => p.MainWindowHandle != IntPtr.Zero);
    static IntPtr WindowOf(Process p) => p.MainWindowHandle;
#endif

    public static async Task<string> Play(string query, bool shuffle, bool mine, CancellationToken token)
    {
        var match = PlaylistMatch.Find(query, S.SpotifyLinks.Keys);
        var wasRunning = Running != null;
        if (Running is { } p) ActionExecutor.BringToFront(WindowOf(p));
        else if (AppFinder.Installed("Spotify") is { } app) AppFinder.Launch(app);
        else throw new SayException("Spotify isn't installed.");
        if (!wasRunning) await Task.Delay(4000, token); // it signs in and loads first
        for (int i = 0; i < 30 && !IsFront; i++) await Task.Delay(100, token);
        if (!IsFront) throw new SayException("Spotify lost focus, so I stopped.");
        await Task.Delay(200, token);
        var before = await Media.Current("Spotify");
        if (shuffle) await Media.SetShuffle("Spotify", true);

        if (match != null && S.SpotifyLinks.TryGetValue(match, out var link))
        {
            // Opening a link shows it; its big Play button starts it.
            Process.Start(new ProcessStartInfo(link) { UseShellExecute = true });
            await Task.Delay(1800, token);
            var window = Running is { } running ? WindowOf(running) : IntPtr.Zero;
            var play = await Task.Run(() => UiaScanner.Find("play", window).match, token);
            if (play == null || !await Task.Run(() => UiaScanner.Invoke(play.Element), token)) InputInjector.Tap(Native.VK_MEDIA_PLAY_PAUSE);
        }
        else
        {
            if (!InputInjector.Press(new Shortcut(["ctrl"], "k"))) throw new SayException("Spotify lost focus, so I stopped.");
            await Task.Delay(600, token);
            if (!IsFront) throw new SayException("Spotify lost focus, so I stopped.");
            InputInjector.Press(new Shortcut(["ctrl"], "a")); // an earlier search may still be there
            await InputInjector.Type(query, token);
            await Task.Delay(1600, token); // results come over the network
            if (!IsFront) throw new SayException("Spotify lost focus, so I stopped.");
            InputInjector.Press(new Shortcut(["shift"], "enter"));
        }
        for (int i = 0; i < 16; i++)
        {
            await Task.Delay(300, token);
            var now = await Media.Current("Spotify");
            if (now == null || !now.Playing || (before != null && now.Id == before.Id && before.Playing)) continue;
            if (IsFront && match == null) InputInjector.Press(new Shortcut([], "escape")); // closes the search box
            var note = "";
            if (shuffle)
            {
                // Starting something new can switch shuffle back off.
                await Task.Delay(400, token);
                if (!await Media.SetShuffle("Spotify", true)) note = " (shuffle didn't turn on)";
            }
            if (mine && match == null) note += $". If that's not yours, copy its link in Spotify and say \"save this playlist as {query}\"";
            return (match != null ? $"{(shuffle ? "Shuffling" : "Playing")} {match}: " : shuffle ? "Shuffling " : "Playing ") + $"{now.Name} by {now.Artist}" + note;
        }
        if (IsFront && match == null) InputInjector.Press(new Shortcut([], "escape"));
        throw new SayException($"I searched Spotify for \"{query}\" but nothing new started.");
    }

    public static async Task<string> SetShuffle(bool on)
    {
        if (Running == null) throw new SayException("Spotify isn't open.");
        return await Media.SetShuffle("Spotify", on) ? $"Shuffle {(on ? "on" : "off")}" : throw new SayException("Spotify didn't accept the shuffle change. Use its shuffle button.");
    }

    public static async Task<string> WhatsPlaying()
    {
        if (Running == null) throw new SayException("Spotify isn't open.");
        var t = await Media.Current("Spotify");
        return t == null || t.Name.Length == 0 ? "Nothing is loaded in Spotify." : $"{(t.Playing ? "Playing" : "Paused on")} {t.Name} by {t.Artist}.";
    }
}
