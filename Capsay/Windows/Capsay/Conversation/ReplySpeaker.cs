using System.Globalization;
using System.Text.RegularExpressions;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.SpeechSynthesis;

namespace Capsay;

sealed record VoiceOption(string Id, string Name, string Language, string Gender)
{
    public string Title
    {
        get
        {
            string region;
            try { region = new RegionInfo(Language.Split('-').Last()).EnglishName; } catch { region = Language; }
            return $"{Name} ({Gender}, {region})";
        }
    }
}

/// The English voices installed in Windows.
static class Voices
{
    public const string Sample = "Hi, this is how I sound. I can answer questions, open apps, and keep the conversation going.";

    public static List<VoiceOption> Installed(bool british) =>
        Usable().OrderByDescending(v => Rank(v, british)).Select(v => new VoiceOption(v.Id, Clean(v.DisplayName), v.Language, v.Gender.ToString())).ToList();

    /// The picked voice if it is still installed, otherwise the best one.
    public static VoiceInformation? Chosen(string id, bool british)
    {
        var all = Usable();
        if (id.Length > 0 && all.FirstOrDefault(v => v.Id == id) is { } picked) return picked;
        return all.OrderByDescending(v => Rank(v, british)).FirstOrDefault();
    }

    static string Clean(string name) => Regex.Replace(name, @"^Microsoft\s+|\s+(Desktop|Mobile)$|\s*-\s*English.*$", "");

    static List<VoiceInformation> Usable()
    {
        try { return SpeechSynthesizer.AllVoices.Where(v => v.Language.StartsWith("en", StringComparison.OrdinalIgnoreCase)).ToList(); }
        catch { return []; }
    }

    /// A British man first if asked for; then the user's own region, and Windows' default voice.
    static (int, int, int) Rank(VoiceInformation v, bool british)
    {
        var region = CultureInfo.CurrentCulture.Name.StartsWith("en") ? CultureInfo.CurrentCulture.Name : "en-US";
        var butler = british && v.Language.Equals("en-GB", StringComparison.OrdinalIgnoreCase) && v.Gender == VoiceGender.Male ? 1 : 0;
        string defaultId = "";
        try { defaultId = SpeechSynthesizer.DefaultVoice.Id; } catch { }
        return (butler, v.Language.Equals(region, StringComparison.OrdinalIgnoreCase) ? 2 : v.Language.Equals("en-US", StringComparison.OrdinalIgnoreCase) ? 1 : 0, v.Id == defaultId ? 1 : 0);
    }
}

/// Reads a reply aloud sentence by sentence while it is still streaming in.
sealed class ReplySpeaker
{
    readonly Queue<string> queue = new();
    readonly object gate = new();
    readonly MediaPlayer player = new() { AudioCategory = MediaPlayerAudioCategory.Speech };
    string pending = "";
    bool inCode, pumping;
    int generation;
    VoiceInformation? voice;
    TaskCompletionSource? ended;

    /// The last things said aloud, to tell them apart from someone else talking.
    public List<string> Recent { get; } = [];

    public ReplySpeaker()
    {
        player.MediaEnded += (_, _) => ended?.TrySetResult();
        player.MediaFailed += (_, _) => ended?.TrySetResult();
    }

    public bool IsSpeaking { get { lock (gate) return pumping || queue.Count > 0; } }

    /// Forgets the voice, so the next reply uses the current choice.
    public void RefreshVoice() => voice = null;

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
        lock (gate) { queue.Clear(); generation++; }
        try { player.Pause(); player.Source = null; } catch { }
        ended?.TrySetResult();
    }

    void Say(string raw)
    {
        // Code is for reading. A fence can open in one piece and close in a later one.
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
        _ = Pump();
    }

    async Task Pump()
    {
        try
        {
            var settings = Settings.Shared;
            using var synth = new SpeechSynthesizer();
            while (true)
            {
                string text;
                int current;
                lock (gate)
                {
                    if (queue.Count == 0) { pumping = false; return; }
                    text = queue.Dequeue();
                    current = generation;
                }
                voice ??= Voices.Chosen(settings.VoiceId, settings.Butler);
                if (voice != null) synth.Voice = voice;
                synth.Options.SpeakingRate = Math.Clamp(settings.VoiceSpeed, 0.5, 3);
                synth.Options.AudioPitch = Math.Clamp(settings.VoicePitch, 0.5, 1.5);
                var stream = await synth.SynthesizeTextToStreamAsync(text);
                lock (gate) if (current != generation) continue;
                ended = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                player.Source = MediaSource.CreateFromStream(stream, stream.ContentType);
                player.Play();
                await Task.WhenAny(ended.Task, Task.Delay(TimeSpan.FromSeconds(60)));
            }
        }
        catch (Exception e)
        {
            Log.Error("speech output: " + e.Message);
            lock (gate) { queue.Clear(); pumping = false; }
        }
    }

    /// End of the first complete sentence or line, needing whitespace after it so "3.5" stays whole.
    public static int? SentenceEnd(string text)
    {
        for (int i = 0; i < text.Length; i++)
        {
            if (text[i] == '\n') return i + 1;
            if (".!?".Contains(text[i]) && i + 1 < text.Length && char.IsWhiteSpace(text[i + 1]) && i >= 12) return i + 1;
        }
        return null;
    }

    /// Removes Markdown marks and emoji, which would otherwise be read out.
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
    readonly MediaPlayer player = new();

    public async void Play(string id, double speed, double pitch, bool british)
    {
        try
        {
            using var synth = new SpeechSynthesizer();
            if (Voices.Chosen(id, british) is { } v) synth.Voice = v;
            synth.Options.SpeakingRate = speed;
            synth.Options.AudioPitch = pitch;
            var stream = await synth.SynthesizeTextToStreamAsync(Voices.Sample);
            player.Source = MediaSource.CreateFromStream(stream, stream.ContentType);
            player.Play();
        }
        catch (Exception e) { Log.Error("voice preview: " + e.Message); }
    }
}
