using System.Text.RegularExpressions;
using SherpaOnnx;

namespace Capsay;

/// Stage 1. Takes 16 kHz mono PCM, returns the raw transcript.
interface ISpeechEngine : IDisposable
{
    string Transcribe(float[] samples);
}

static class SpeechEngines
{
    public static async Task<ISpeechEngine> Load(SttModel model, Action<double> progress, CancellationToken token)
    {
        Func<ISpeechEngine> make;
        var custom = Settings.Shared.SpeechModelPath;
        if (CustomModels.Clean(custom).Length > 0)
        {
            // The user's own model folder, in place of the one picked.
            var f = CustomModels.Speech(custom);
            Log.Info($"speech: using own {(f.Parakeet ? "Parakeet" : "Whisper")} model in {Path.GetDirectoryName(f.Encoder)}");
            make = f.Parakeet ? () => new ParakeetEngine(f.Encoder, f.Decoder, f.Joiner!, f.Tokens) : () => new WhisperEngine(f.Encoder, f.Decoder, f.Tokens);
        }
        else
        {
            var files = await ModelStore.Ensure(model switch
            {
                SttModel.WhisperSmallEn => ModelStore.WhisperSmall,
                SttModel.WhisperBaseEn => ModelStore.WhisperBase,
                _ => ModelStore.Parakeet,
            }, progress, token);
            make = SttModels.IsWhisper(model) ? () => new WhisperEngine(files[0], files[1], files[2]) : () => new ParakeetEngine(files[0], files[1], files[2], files[3]);
        }
        token.ThrowIfCancellationRequested();
        return await Task.Run(() =>
        {
            var engine = make();
            // The first run sets up the runtime; do it now, not on the first dictation.
            // Noise rather than silence, so the decoder runs too.
            var random = new Random(1);
            try { engine.Transcribe(Enumerable.Range(0, 32_000).Select(_ => (float)(random.NextDouble() * 0.1 - 0.05)).ToArray()); } catch { }
            return engine;
        }, token);
    }

    public static int Threads => Math.Clamp(Environment.ProcessorCount / 2, 2, 8);
}

sealed class ParakeetEngine : ISpeechEngine
{
    readonly OfflineRecognizer recognizer;
    readonly object gate = new();

    public ParakeetEngine(string encoder, string decoder, string joiner, string tokens)
    {
        var config = new OfflineRecognizerConfig();
        config.FeatConfig.SampleRate = 16_000;
        config.FeatConfig.FeatureDim = 80;
        config.ModelConfig.Transducer.Encoder = encoder;
        config.ModelConfig.Transducer.Decoder = decoder;
        config.ModelConfig.Transducer.Joiner = joiner;
        config.ModelConfig.Tokens = tokens;
        config.ModelConfig.ModelType = "nemo_transducer";
        config.ModelConfig.NumThreads = SpeechEngines.Threads;
        config.ModelConfig.Provider = "cpu";
        config.DecodingMethod = "greedy_search";
        recognizer = new OfflineRecognizer(config);
    }

    public string Transcribe(float[] samples)
    {
        // The model needs about a second of audio; pad short phrases with silence.
        var padded = samples.Length < 16_000 ? [.. samples, .. new float[16_000 - samples.Length]] : samples;
        lock (gate)
        {
            using var stream = recognizer.CreateStream();
            stream.AcceptWaveform(16_000, padded);
            recognizer.Decode(stream);
            return stream.Result.Text.Trim();
        }
    }

    public void Dispose() => recognizer.Dispose();
}

sealed class WhisperEngine : ISpeechEngine
{
    readonly OfflineRecognizer recognizer;
    readonly object gate = new();

    public WhisperEngine(string encoder, string decoder, string tokens)
    {
        var config = new OfflineRecognizerConfig();
        config.FeatConfig.SampleRate = 16_000;
        config.FeatConfig.FeatureDim = 80;
        config.ModelConfig.Whisper.Encoder = encoder;
        config.ModelConfig.Whisper.Decoder = decoder;
        config.ModelConfig.Whisper.Language = "en";
        config.ModelConfig.Whisper.Task = "transcribe";
        config.ModelConfig.Whisper.TailPaddings = -1;
        config.ModelConfig.Tokens = tokens;
        config.ModelConfig.NumThreads = SpeechEngines.Threads;
        config.ModelConfig.Provider = "cpu";
        config.DecodingMethod = "greedy_search";
        recognizer = new OfflineRecognizer(config);
    }

    public string Transcribe(float[] samples)
    {
        lock (gate)
        {
            // Whisper reads 30 seconds at a time.
            var parts = new List<string>();
            for (int start = 0; start < samples.Length; start += 28 * 16_000)
            {
                var chunk = samples.AsSpan(start, Math.Min(30 * 16_000, samples.Length - start)).ToArray();
                if (!TranscriptionPipeline.HasSpeech(chunk)) continue;
                using var stream = recognizer.CreateStream();
                stream.AcceptWaveform(16_000, chunk);
                recognizer.Decode(stream);
                parts.Add(stream.Result.Text);
            }
            return Clean(string.Join(' ', parts));
        }
    }

    /// Drops Whisper's non-speech annotations, e.g. "[BLANK_AUDIO]" or "(wind blowing)".
    public static string Clean(string text)
    {
        text = Regex.Replace(text, @"\[[A-Z_ ]+\]|<\|[^|]*\|>", "");
        text = Regex.Replace(text, @"^\s*\([a-z ]+\)\s*$", "");
        return Regex.Replace(text, @"\s+", " ").Trim();
    }

    public void Dispose() => recognizer.Dispose();
}
