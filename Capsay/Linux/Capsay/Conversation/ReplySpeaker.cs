using System.Diagnostics;
using System.Text.RegularExpressions;

namespace Capsay;

sealed record VoiceOption(string Id, string Name, string Language, string Gender)
{
    public string Title => Gender.Length > 0 ? $"{Name} ({Gender}, {Language})" : $"{Name} ({Language})";
}

/// English voices from speech-dispatcher (spd-say), which Ubuntu and most desktops include.
static class Voices
{
    public const string Sample = "Hi, this is how I sound. I can answer questions, open apps, and keep the conversation going.";

    static List<VoiceOption>? cache;

    public static List<VoiceOption> Installed(bool british)
    {
        cache ??= Load();
        return cache.OrderByDescending(v => Rank(v, british)).ToList();
    }

    static List<VoiceOption> Load()
    {
        var list = new List<VoiceOption>();
        var r = Sh.Run("spd-say", "-L");
        foreach (var line in r.Out.Split('\n').Skip(1))
        {
            var f = Regex.Split(line.Trim(), @"\s{2,}");
            if (f.Length < 2 || !f[1].StartsWith("en", StringComparison.OrdinalIgnoreCase)) continue;
            list.Add(new VoiceOption(f[0], f[0], f[1], f.Length > 2 ? f[2] : ""));
        }
        return list;
    }

    public static VoiceOption? Chosen(string id, bool british)
    {
        var all = Installed(british);
        return all.FirstOrDefault(v => v.Id == id) ?? all.FirstOrDefault();
    }

    static (int, int) Rank(VoiceOption v, bool british) =>
        (british && v.Language.Contains("gb", StringComparison.OrdinalIgnoreCase) && !v.Gender.Contains("female", StringComparison.OrdinalIgnoreCase) ? 1 : 0,
         v.Language.Equals("en-us", StringComparison.OrdinalIgnoreCase) || v.Language.Equals("en", StringComparison.OrdinalIgnoreCase) ? 1 : 0);

    /// One sentence, said aloud, until it ends or `stop` fires.
    public static async Task Say(string text, string id, double speed, double pitch, bool british, CancellationToken stop)
    {
        if (!Sh.Has("spd-say")) throw new SayException("Speaking replies needs speech-dispatcher. Run install.sh in the Capsay folder.");
        var start = new ProcessStartInfo("spd-say") { UseShellExecute = false, RedirectStandardError = true, RedirectStandardOutput = true };
        start.ArgumentList.Add("-w");
        start.ArgumentList.Add("-r");
        start.ArgumentList.Add(((int)Math.Clamp((speed - 1) * 60, -100, 100)).ToString());
        start.ArgumentList.Add("-p");
        start.ArgumentList.Add(((int)Math.Clamp((pitch - 1) * 120, -100, 100)).ToString());
        if (Chosen(id, british) is { } v) { start.ArgumentList.Add("-y"); start.ArgumentList.Add(v.Id); }
        start.ArgumentList.Add("--");
        start.ArgumentList.Add(text);
        using var p = Process.Start(start)!;
        using var cancel = stop.Register(() => { Sh.Run("spd-say", "-C"); try { p.Kill(); } catch { } });
        await p.WaitForExitAsync(CancellationToken.None).WaitAsync(TimeSpan.FromSeconds(60));
    }
}

/// Reads a reply aloud sentence by sentence while it is still streaming in.
sealed class ReplySpeaker
{
    readonly Queue<string> queue = new();
    readonly object gate = new();
    string pending = "";
    bool inCode, pumping;
    CancellationTokenSource stop = new();

    public List<string> Recent { get; } = [];

    public bool IsSpeaking { get { lock (gate) return pumping || queue.Count > 0; } }

    public void RefreshVoice() { }

    public void Add(string text)
    {
        pending += text;
        while (SentenceEnd(pending) is int cut)
        {
            Say(pending[..cut]);
            pending = pending[cut..];
        }
    }

    public void Finish()
    {
        Say(pending);
        pending = "";
        inCode = false;
    }

    public void Stop()
    {
        pending = "";
        inCode = false;
        lock (gate) { queue.Clear(); stop.Cancel(); stop = new CancellationTokenSource(); }
    }

    void Say(string raw)
    {
        var spoken = "";
        var parts = raw.Split("```");
        for (int i = 0; i < parts.Length; i++)
        {
            if (i > 0) inCode = !inCode;
            if (!inCode) spoken += parts[i];
        }
        var text = Plain(spoken);
        if (text.Length == 0) return;
        Recent.Add(text);
        if (Recent.Count > 4) Recent.RemoveAt(0);
        lock (gate)
        {
            queue.Enqueue(text);
            if (pumping) return;
            pumping = true;
        }
        _ = Task.Run(Pump);
    }

    async Task Pump()
    {
        try
        {
            var s = Settings.Shared;
            while (true)
            {
                string text;
                CancellationToken token;
                lock (gate)
                {
                    if (queue.Count == 0) { pumping = false; return; }
                    text = queue.Dequeue();
                    token = stop.Token;
                }
                await Voices.Say(text, s.VoiceId, s.VoiceSpeed, s.VoicePitch, s.Butler, token);
            }
        }
        catch (Exception e)
        {
            if (e is not OperationCanceledException) Log.Error("speech output: " + e.Message);
            lock (gate) { queue.Clear(); pumping = false; }
        }
    }

    public static int? SentenceEnd(string text)
    {
        for (int i = 0; i < text.Length; i++)
        {
            if (text[i] == '\n') return i + 1;
            if (".!?".Contains(text[i]) && i + 1 < text.Length && char.IsWhiteSpace(text[i + 1]) && i >= 12) return i + 1;
        }
        return null;
    }

    public static string Plain(string text)
    {
        var t = Regex.Replace(text, @"\[([^\]]+)\]\([^)]*\)", "$1");
        t = Regex.Replace(t, @"(?m)^\s*(#{1,6}|[-*+•])\s+", "");
        t = Regex.Replace(t, @"[*_`~]{1,3}", "");
        t = Regex.Replace(t, @"\p{Cs}|️|[☀-➿]", "");
        return t.Trim();
    }
}

/// Speaks a short sample for the Settings window.
sealed class VoicePreview
{
    CancellationTokenSource? playing;

    public async void Play(string id, double speed, double pitch, bool british)
    {
        playing?.Cancel();
        playing = new CancellationTokenSource();
        try { await Voices.Say(Voices.Sample, id, speed, pitch, british, playing.Token); }
        catch (Exception e) { Log.Error("voice preview: " + e.Message); }
    }
}
