using System.Diagnostics;
using System.Text.RegularExpressions;

namespace Capsay;

/// The default microphone at 16 kHz mono, as floats, read from PipeWire or PulseAudio through
/// pw-record or pacat. Several can be open at once (dictation, the name listener).
sealed class AudioRecorder
{
    public const int SampleRate = 16_000;

    readonly object gate = new();
    readonly List<float> samples = [];
    Process? input;
    double loudnessSum;
    int loudnessCount;
    volatile float level;

    /// Called on the UI thread when the microphone stops by itself (unplugged).
    public Action? OnInterruption;

    public float Level => level;
    public bool IsRecording => input != null;

    public sealed record Mic(string Name, string Description);

    /// The microphones the sound server offers, in its order (speaker monitors left out).
    public static List<Mic> Sources()
    {
        var list = new List<Mic>();
        var r = Sh.Run("pactl", "list", "sources");
        if (!r.Ok) return list;
        string? name = null;
        foreach (var raw in r.Out.Split('\n'))
        {
            var line = raw.Trim();
            if (line.StartsWith("Name: ")) name = line[6..];
            else if (line.StartsWith("Description: ") && name != null && !name.EndsWith(".monitor")) { list.Add(new Mic(name, line[13..])); name = null; }
        }
        return list;
    }

    public static List<string> Microphones() => Sources().Select(m => m.Description).ToList();

    static string? Device(string description) => description.Length == 0 ? null : Sources().FirstOrDefault(m => m.Description == description)?.Name;

    public void Start(Action<Exception?> done)
    {
        lock (gate) { samples.Clear(); loudnessSum = 0; loudnessCount = 0; }
        if (input != null) { done(null); return; }
        try
        {
            var device = Device(Settings.Shared.Microphone);
            ProcessStartInfo start;
            if (Sh.Has("pw-record"))
            {
                start = new ProcessStartInfo("pw-record") { ArgumentList = { "--rate", "16000", "--channels", "1", "--format", "s16", "--latency", "50ms" } };
                if (device != null) { start.ArgumentList.Add("--target"); start.ArgumentList.Add(device); }
                start.ArgumentList.Add("-");
            }
            else if (Sh.Has("pacat"))
            {
                start = new ProcessStartInfo("pacat") { ArgumentList = { "--record", "--raw", "--format=s16le", "--rate=16000", "--channels=1", "--latency-msec=50", "--client-name=Capsay" } };
                if (device != null) start.ArgumentList.Add("--device=" + device);
            }
            else throw new SayException("Capsay needs PipeWire or PulseAudio to hear the microphone. Run install.sh in the Capsay folder.");
            start.UseShellExecute = false;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            var p = Process.Start(start) ?? throw new SayException("The microphone couldn't start.");
            p.ErrorDataReceived += (_, _) => { };
            p.BeginErrorReadLine();
            input = p;
            var thread = new Thread(() => Pump(p)) { IsBackground = true, Name = "Capsay microphone" };
            thread.Start();
            done(null);
        }
        catch (Exception e) { done(e is SayException ? e : new SayException("The microphone couldn't start: " + e.Message)); }
    }

    void Pump(Process p)
    {
        var buffer = new byte[3200]; // 100 ms
        var stream = p.StandardOutput.BaseStream;
        try
        {
            int n;
            while ((n = stream.Read(buffer, 0, buffer.Length)) > 0) Receive(buffer, n & ~1);
        }
        catch { }
        if (input == p)
        {
            input = null;
            Log.Error("microphone stopped by itself");
            System.Windows.Application.Current.Dispatcher.BeginInvoke(() => OnInterruption?.Invoke());
        }
        p.Dispose();
    }

    public static string CurrentName
    {
        get
        {
            var chosen = Settings.Shared.Microphone;
            if (chosen.Length > 0 && Microphones().Contains(chosen)) return chosen;
            var name = Sh.Run("pactl", "get-default-source").Out.Trim();
            return Sources().FirstOrDefault(m => m.Name == name)?.Description ?? "the default microphone";
        }
    }

    public static float Peak(float[] samples)
    {
        float max = 0;
        foreach (var s in samples) { var a = Math.Abs(s); if (a > max) max = a; }
        return max;
    }

    /// Why a recording held nothing to transcribe, in words someone can act on; null when it sounds fine.
    public static string? Diagnose(float[] samples, double heldSeconds)
    {
        if (samples.Length < SampleRate * Math.Min(heldSeconds, 1) / 4)
            return $"The microphone ({CurrentName}) sent no sound. Choose another in Capsay Settings > General, or check it's plugged in.";
        var peak = Peak(samples);
        if (peak == 0)
            return "The microphone sent silence. It may be muted: check Settings > Sound > Input, or the mute switch on the microphone.";
        if (peak < 0.004)
            return $"Barely any sound from {CurrentName}. It may be the wrong microphone or muted: pick one in Capsay Settings > General and use Test.";
        return null;
    }

    void Receive(byte[] buffer, int count)
    {
        int n = count / 2;
        if (n == 0) return;
        double sum = 0;
        var chunk = new float[n];
        for (int i = 0; i < n; i++)
        {
            var v = BitConverter.ToInt16(buffer, i * 2) / 32768f;
            chunk[i] = v;
            sum += v * v;
        }
        var rms = Math.Sqrt(sum / n);
        level = (float)Math.Min(1, level * 0.6 + Math.Min(1, rms * 12) * 0.4);
        lock (gate)
        {
            samples.AddRange(chunk);
            loudnessSum += rms;
            loudnessCount++;
            if (samples.Count > SampleRate * 300) samples.RemoveRange(0, samples.Count - SampleRate * 300);
        }
    }

    public async Task<float[]> Stop()
    {
        var p = input;
        input = null;
        if (p != null)
        {
            await Task.Delay(80); // the last buffer
            try { p.Kill(); } catch { }
        }
        level = 0;
        lock (gate) { var all = samples.ToArray(); samples.Clear(); return all; }
    }

    public float[] Snapshot() { lock (gate) return samples.ToArray(); }

    /// Takes what has been captured and carries on recording, so nothing said meanwhile is lost.
    public float[] Take() { lock (gate) { var all = samples.ToArray(); samples.Clear(); return all; } }

    public void KeepLast(double seconds)
    {
        lock (gate)
        {
            var keep = (int)(seconds * SampleRate);
            if (samples.Count > keep) samples.RemoveRange(0, samples.Count - keep);
        }
    }

    public double? TakeLoudness()
    {
        lock (gate)
        {
            if (loudnessCount == 0) return null;
            var v = loudnessSum / loudnessCount;
            loudnessSum = 0;
            loudnessCount = 0;
            return v;
        }
    }
}

static class AudioOutput
{
    /// True when the sound goes to headphones, so the microphone cannot hear it.
    public static bool IsPrivate
    {
        get
        {
            var sink = Sh.Run("pactl", "get-default-sink").Out.Trim();
            if (sink.Length == 0) return false;
            if (sink.StartsWith("bluez_output") && Regex.IsMatch(sink, "(?i)headset|a2dp|handsfree")) return true;
            var all = Sh.Run("pactl", "list", "sinks").Out;
            var at = all.IndexOf("Name: " + sink, StringComparison.Ordinal);
            if (at < 0) return false;
            var end = all.IndexOf("\nSink #", at, StringComparison.Ordinal);
            var block = end < 0 ? all[at..] : all[at..end];
            var active = Regex.Match(block, @"Active Port: (\S+)");
            return active.Success && Regex.IsMatch(active.Groups[1].Value, "(?i)headphone|headset")
                || Regex.IsMatch(block, @"(?i)Description: .*(airpods|headphone|headset|earbuds|buds|wh-\d|wf-\d|quietcomfort)")
                || block.Contains("device.form_factor = \"headphone\"") || block.Contains("device.form_factor = \"headset\"");
        }
    }
}
