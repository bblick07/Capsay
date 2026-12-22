using System.Diagnostics;
using System.Text.RegularExpressions;

namespace Capsay;

sealed record PipelineResult(string Raw, string Text, double SttMs, double CleanupMs, string? Fallback);

/// Owns both models and keeps them warm. Only one transcription runs at a time.
sealed class TranscriptionPipeline
{
    ISpeechEngine? speech;
    ICleanupEngine? cleanup;
    readonly SemaphoreSlim gate = new(1, 1);

    public bool IsReady => speech != null;

    public async Task LoadSpeech(SttModel model, Action<double> progress, CancellationToken token)
    {
        var old = speech;
        speech = null; // free the old model first
        old?.Dispose();
        var engine = await SpeechEngines.Load(model, progress, token);
        if (token.IsCancellationRequested) { engine.Dispose(); token.ThrowIfCancellationRequested(); }
        speech = engine;
    }

    public async Task LoadCleanup(CleanupModel model, S1Styling styling, string ollamaModel, Action<double> progress, CancellationToken token)
    {
        var old = cleanup;
        cleanup = null;
        old?.Dispose();
        var engine = await CleanupEngines.Load(model, styling, ollamaModel, progress, token);
        if (token.IsCancellationRequested) { engine?.Dispose(); token.ThrowIfCancellationRequested(); }
        cleanup = engine;
    }

    public void Shutdown()
    {
        cleanup?.Dispose();
        cleanup = null;
    }

    /// `namesMayChange` lets hard-word repair touch capitalized words, for questions rather than writing.
    public async Task<PipelineResult> Process(float[] samples, List<string> vocabulary, bool bypassCleanup, Func<string, bool>? namesMayChange = null)
    {
        var engine = speech ?? throw new SayException("The speech model is still loading.");
        var corrector = new VocabularyCorrector(vocabulary);
        var clock = Stopwatch.StartNew();
        // Trailing/leading silence is where Whisper invents text; skip silent recordings outright.
        if (!HasSpeech(samples)) return new PipelineResult("", "", 0, 0, "silence");
        await gate.WaitAsync();
        string heardText;
        try { heardText = corrector.Apply(await Task.Run(() => engine.Transcribe(samples))); }
        finally { gate.Release(); }
        var raw = await HardWords.Repair(heardText, namesMayChange?.Invoke(heardText) ?? false, vocabulary);
        var sttMs = clock.Elapsed.TotalMilliseconds;
        if (raw.Length == 0) return new PipelineResult(raw, raw, sttMs, 0, null);
        if (bypassCleanup || cleanup == null) return new PipelineResult(raw, raw, sttMs, 0, "bypassed");
        // A long dictation is cleaned a few sentences at a time. All at once, a 4-minute one took
        // over 20 s and then ran out of room anyway, so the raw words were pasted after the wait.
        string? fallback = null;
        var cleanedParts = new List<string>();
        int fallbacks = 0;
        foreach (var piece in Pieces(SpokenSymbols(WithoutHesitations(raw))))
        {
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
                var cleaned = Tidy(await cleanup.Clean(piece, cts.Token));
                if (IsPlausible(cleaned, piece)) cleanedParts.Add(cleaned);
                else { cleanedParts.Add(piece); fallbacks++; }
            }
            catch (Exception e)
            {
                // Never lose what the user said because the second model failed.
                cleanedParts.Add(piece);
                fallbacks++;
                fallback = e.Message;
            }
        }
        var text = corrector.Apply(string.Join(" ", cleanedParts));
        if (fallbacks == cleanedParts.Count) { text = raw; fallback ??= "implausible cleanup output"; }
        return new PipelineResult(raw, text, sttMs, clock.Elapsed.TotalMilliseconds - sttMs, fallback);
    }

    /// "Three? Uh, actually two": with the "uh" left in, the cleanup model keeps both times.
    public static string WithoutHesitations(string text)
    {
        // "for three? Uh, actually two": a full stop before a hesitant correction is only a pause.
        var joined = Regex.Replace(text, @"[?.][ \t]+(?:[Uu](?:m+|h+)[,.]?[ \t]+)+(?=(?:[Aa]ctually|[Nn]o|I mean)\b)", ", ");
        var t = Regex.Replace(joined, @"(?<![\w'-])[Uu](?:m+|h+|hm+)(?![\w'-])[,.]?[ \t]*", "").Trim();
        return t.Length == 0 ? text : char.ToUpper(t[0]) + t[1..];
    }

    /// Symbols said as words that the cleanup model gets wrong: "dash dash save" is a flag.
    public static string SpokenSymbols(string text)
    {
        var t = Regex.Replace(text, @"(?i)\bdash[ -]dash[ -](?=\w)", "--");
        // Versions: "3 point 14 point 2" said as words, and "3.14 2" where the speech model drops the
        // last dot, which cleanup would then merge into "3.142". Only after a word that introduces
        // a version, so "pi is 3.14" and "3 to 2" stay as they are.
        const string lead = @"(?i)(\b(?:version|versions|release|build|update|v|python|node|ios|windows|macos|swift|android|chrome|edge|ruby|java|php|go|rust|dotnet|net)\b(?: (?:to|is|was|of|number|from))? )";
        for (int i = 0; i < 2; i++) t = Regex.Replace(t, lead + @"(\d+(?:\.\d+)*) point (\d+)\b", "$1$2.$3");
        return Regex.Replace(t, lead + @"(\d+\.\d+) (\d{1,3})\b(?![.,]?\d)", "$1$2.$3");
    }

    /// Whole sentences, about `size` characters at a time; short text stays one piece.
    public static List<string> Pieces(string text, int size = 600)
    {
        if (text.Length <= size + size / 2) return [text];
        // Split only at the space after a sentence's end, so "3.14" and "e.g." stay whole and nothing is lost.
        var sentences = Regex.Split(text, @"(?<=[.!?])\s+").Select(x => x.Trim()).Where(x => x.Length > 0).ToList();
        var pieces = new List<string>();
        var current = "";
        foreach (var sentence in sentences)
        {
            if (current.Length > 0 && current.Length + sentence.Length + 1 > size) { pieces.Add(current); current = ""; }
            current += (current.Length == 0 ? "" : " ") + sentence;
        }
        if (current.Length > 0) pieces.Add(current);
        return pieces.Count == 0 ? [text] : pieces;
    }

    /// Speech to text alone, for spotting a name.
    public async Task<string> Listen(float[] samples, List<string> vocabulary)
    {
        var engine = speech;
        if (engine == null || !HasSpeech(samples)) return "";
        await gate.WaitAsync();
        try { return await Task.Run(() => engine.Transcribe(samples)); }
        catch { return ""; }
        finally { gate.Release(); }
    }

    /// The cleanup stage alone.
    public async Task<string> Polish(string raw)
    {
        if (cleanup == null) return raw;
        try
        {
            var tidy = Tidy(await cleanup.Clean(raw));
            return IsPlausible(tidy, raw) && tidy.Length > 0 ? tidy : raw;
        }
        catch { return raw; }
    }

    public static bool HasSpeech(float[] samples)
    {
        float max = 0;
        foreach (var s in samples) { var a = Math.Abs(s); if (a > max) max = a; }
        return max > 0.004;
    }

    public static string Tidy(string text)
    {
        var t = text.Trim();
        var end = t.IndexOf("</think>", StringComparison.Ordinal);
        if (end >= 0) t = t[(end + 8)..].Trim();
        if (t.Length > 2 && t[0] == '"' && t[^1] == '"' && !t[1..^1].Contains('"')) t = t[1..^1];
        return t;
    }

    /// Catches a small model answering or rambling instead of cleaning: good
    /// output is about as long as the input or shorter, and reuses its words.
    public static bool IsPlausible(string cleaned, string raw)
    {
        static List<string> Words(string s) =>
            Regex.Split(s.ToLowerInvariant().Replace("'", "").Replace("’", ""), @"[^\p{L}\p{N}]+").Where(w => w.Length > 0).ToList();
        var source = Words(raw);
        var result = Words(cleaned);
        // Empty is right for pure filler ("um, uh"), wrong for a real sentence.
        if (result.Count == 0) return source.Count <= 4;
        if (result.Count > source.Count * 3 / 2 + 6) return false;
        if (result.Count < 5) return true;
        var known = source.ToHashSet();
        var reused = result.Count(w => known.Contains(w) || w.All(char.IsDigit));
        return (double)reused / result.Count >= 0.5;
    }
}

/// Rewrites near-exact matches of the user's terms to their exact spelling:
/// "swift ui" -> "SwiftUI", "m l x" -> "MLX". Only case, spacing, hyphens and
/// dots may differ, so ordinary words are never replaced by guesswork.
sealed class VocabularyCorrector
{
    readonly List<(Regex regex, string term)> rules = [];

    public VocabularyCorrector(IEnumerable<string> terms)
    {
        foreach (var term in terms.OrderByDescending(t => t.Length))
        {
            var characters = term.Where(char.IsLetterOrDigit).ToArray();
            if (characters.Length < 2) continue;
            var body = string.Join(@"[\s.\-]?", characters.Select(c => Regex.Escape(c.ToString())));
            // A plain short word ("Us") must not swallow spaces between letters of other words,
            // which the word boundaries guarantee.
            rules.Add((new Regex(@"(?<![\p{L}\p{N}])" + body + @"(?![\p{L}\p{N}])", RegexOptions.IgnoreCase), term));
        }
    }

    public string Apply(string text) => rules.Aggregate(text, (current, rule) => rule.regex.Replace(current, _ => rule.term));
}
