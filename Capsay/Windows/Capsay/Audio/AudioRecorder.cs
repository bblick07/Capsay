using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace Capsay;

/// The default microphone at 16 kHz mono, as floats. Several can be open at once
/// (dictation, the name listener, the interrupt listener); Windows shares the device.
sealed class AudioRecorder
{
    public const int SampleRate = 16_000;

    readonly object gate = new();
    readonly List<float> samples = [];
    WaveInEvent? input;
    double loudnessSum;
    int loudnessCount;
    volatile float level;

    /// Called on the UI thread when the microphone stops by itself (unplugged).
    public Action? OnInterruption;

    /// Smoothed level 0...1 for the meter.
    public float Level => level;
    public bool IsRecording => input != null;

    public void Start(Action<Exception?> done)
    {
        lock (gate) { samples.Clear(); loudnessSum = 0; loudnessCount = 0; }
        if (input != null) { done(null); return; }
        try
        {
            if (WaveInEvent.DeviceCount == 0) throw new SayException("No microphone is connected.");
            var device = DeviceNumber(Settings.Shared.Microphone);
            var wave = new WaveInEvent { WaveFormat = new WaveFormat(SampleRate, 16, 1), BufferMilliseconds = 50, NumberOfBuffers = 4, DeviceNumber = device };
            wave.DataAvailable += (_, e) => Receive(e.Buffer, e.BytesRecorded);
            wave.RecordingStopped += (_, e) =>
            {
                if (e.Exception != null && input == wave)
                {
                    input = null;
                    Log.Error("microphone stopped: " + e.Exception.Message);
                    System.Windows.Application.Current?.Dispatcher.BeginInvoke(() => OnInterruption?.Invoke());
                }
                wave.Dispose();
            };
            wave.StartRecording();
            input = wave;
            done(null);
        }
        catch (NAudio.MmException)
        {
            done(new SayException("Windows blocked the microphone. Allow it under Settings > Privacy & security > Microphone > Let desktop apps access your microphone."));
        }
        catch (Exception e) { done(e is SayException ? e : new SayException("The microphone couldn't start: " + e.Message)); }
    }

    /// Names of the microphones Windows offers, in its order.
    public static List<string> Microphones()
    {
        var list = new List<string>();
        try { for (int i = 0; i < WaveInEvent.DeviceCount; i++) list.Add(WaveInEvent.GetCapabilities(i).ProductName); } catch { }
        return list;
    }

    /// The chosen microphone, or -1 for the one Windows uses by default (also when the chosen one is unplugged).
    static int DeviceNumber(string name)
    {
        if (name.Length == 0) return -1;
        var all = Microphones();
        var i = all.IndexOf(name);
        return i;
    }

    /// The name of what is being recorded from, for the log and messages.
    public static string CurrentName
    {
        get
        {
            var chosen = Settings.Shared.Microphone;
            if (chosen.Length > 0 && Microphones().Contains(chosen)) return chosen;
            try
            {
                using var e = new MMDeviceEnumerator();
                using var d = e.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications);
                return d.FriendlyName;
            }
            catch { return "the default microphone"; }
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
            return "Windows is sending silence: desktop apps may be blocked from the microphone. Settings > Privacy & security > Microphone: turn on \"Microphone access\" and \"Let desktop apps access your microphone\".";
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
            // Never more than five minutes.
            if (samples.Count > SampleRate * 300) samples.RemoveRange(0, samples.Count - SampleRate * 300);
        }
    }

    /// Stops and returns everything recorded since Start.
    public async Task<float[]> Stop()
    {
        var wave = input;
        input = null;
        if (wave != null)
        {
            await Task.Delay(60); // the last buffer
            try { wave.StopRecording(); } catch { }
        }
        level = 0;
        lock (gate) { var all = samples.ToArray(); samples.Clear(); return all; }
    }

    /// The recording so far, without stopping.
    public float[] Snapshot() { lock (gate) return samples.ToArray(); }

    /// Takes what has been captured and carries on recording, so nothing said meanwhile is lost.
    public float[] Take() { lock (gate) { var all = samples.ToArray(); samples.Clear(); return all; } }

    /// Drops all but the last few seconds, so a long wait for speech holds little audio.
    public void KeepLast(double seconds)
    {
        lock (gate)
        {
            var keep = (int)(seconds * SampleRate);
            if (samples.Count > keep) samples.RemoveRange(0, samples.Count - keep);
        }
    }

    /// Average loudness since the last call; null until the microphone has delivered anything.
    public double? TakeLoudness()
    {
        lock (gate)
        {
            if (loudnessCount == 0) return input == null ? null : (double?)null;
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
            try
            {
                using var enumerator = new MMDeviceEnumerator();
                using var device = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
                var key = new PropertyKey(new Guid("1da5d803-d492-4edd-8c23-e0c0ffee7f0e"), 0); // PKEY_AudioEndpoint_FormFactor
                if (device.Properties.Contains(key) && device.Properties[key].Value is uint form && (form == 3 || form == 5)) return true; // headphones, headset
                return System.Text.RegularExpressions.Regex.IsMatch(device.FriendlyName,
                    @"(?i)airpods|headphone|headset|earbuds|buds|beats (?:studio|solo|fit|flex)|wh-\d|wf-\d|quietcomfort");
            }
            catch { return false; }
        }
    }
}
