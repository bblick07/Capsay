using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace Capsay;

/// Repairs rare words that speech recognition spelled by ear: "onomonopea" -> "onomatopoeia".
///
/// Only touches words Windows' spell checker rejects, and only when one dictionary word
/// clearly sounds the same. Real words, names it knows, vocabulary terms, web addresses
/// and anything with digits or inner capitals are left alone.
static class HardWords
{
    const int MinimumLength = 6;
    const double MaximumDistance = 0.10;
    /// Long words carry more evidence, so a looser match is still unmistakable.
    const int LongWord = 10;
    const double MaximumDistanceLong = 0.162, Margin = 0.03;
    /// When the spell checker independently suggests the same word.
    const double MaximumDistanceAgreed = 0.17;

    static double Limit(int length) => length >= LongWord ? MaximumDistanceLong : MaximumDistance;
    static string List => Path.Combine(Paths.AppDir, "Resources", "words.txt");
    static readonly Lazy<byte[]?> Words = new(() => File.Exists(List) ? File.ReadAllBytes(List) : null);

    /// `capitalized` also allows words starting with a capital, which may be names.
    public static Task<string> Repair(string text, bool capitalized, List<string> vocabulary) => Task.Run(() =>
    {
        try { return RepairNow(text, capitalized, vocabulary); }
        catch (Exception e) { Log.Error("hard words: " + e.Message); return text; }
    });

    static string RepairNow(string text, bool capitalized, List<string> vocabulary)
    {
        var keep = vocabulary.SelectMany(v => System.Text.RegularExpressions.Regex.Split(v.ToLowerInvariant(), @"[^\p{L}]+")).Where(w => w.Length > 0).ToHashSet();
        var words = Candidates(text, capitalized, keep);
        if (words.Count == 0 || Words.Value == null || SpellChecker.Instance == null) return text;
        var unknown = words.Where(r => SpellChecker.Instance.Misspelled(text.Substring(r.start, r.length))).ToList();
        if (unknown.Count == 0) return text;
        var result = text;
        foreach (var (start, length) in Enumerable.Reverse(unknown))
        {
            var word = text.Substring(start, length);
            var guesses = SpellChecker.Instance.Suggestions(word);
            // "iphone", "hermione": a known name in other capitals, not a misheard word.
            if (guesses.Any(g => g != word && g.Equals(word, StringComparison.OrdinalIgnoreCase) && g != g.ToLowerInvariant())) continue;
            var options = Soundalikes(word.ToLowerInvariant());
            // The word list holds many obsolete entries; keep only words the spell checker also knows.
            var real = options.Where(o => !SpellChecker.Instance.Misspelled(o.Word)).ToList();
            var best = Pick(real, word.Length, guesses.FirstOrDefault()?.ToLowerInvariant());
            if (best == null) continue;
            var replacement = char.IsUpper(word[0]) && start == 0 ? char.ToUpperInvariant(best[0]) + best[1..] : best;
            result = result[..start] + replacement + result[(start + length)..];
        }
        return result;
    }

    public static List<(int start, int length)> Candidates(string text, bool capitalized, HashSet<string> keep)
    {
        var ranges = new List<(int, int)>();
        int i = 0;
        while (i < text.Length)
        {
            if (char.IsWhiteSpace(text[i])) { i++; continue; }
            int j = i;
            while (j < text.Length && !char.IsWhiteSpace(text[j])) j++;
            int a = i;
            while (a < j && !char.IsLetter(text[a])) a++;
            int b = j - 1;
            while (b >= a && !char.IsLetter(text[b])) b--;
            if (b >= a)
            {
                var word = text.Substring(a, b - a + 1);
                // Letters only: no addresses, apostrophes, hyphens, digits.
                if (word.Length >= MinimumLength && word.All(c => c < 128 && char.IsLetter(c)) && word[1..].All(char.IsLower)
                    && !keep.Contains(word.ToLowerInvariant()) && (capitalized || char.IsLower(word[0])))
                    ranges.Add((a, word.Length));
            }
            i = j;
        }
        return ranges;
    }

    public sealed record Option(string Word, double Distance);

    public static string? Pick(List<Option> options, int length, string? agreed)
    {
        var sorted = options.OrderBy(o => o.Distance).ToList();
        if (sorted.Count == 0) return null;
        var best = sorted[0];
        if (best.Distance > (agreed == best.Word ? MaximumDistanceAgreed : Limit(length))) return null;
        // A rival that is not just another form of the same word makes it a guess, so do nothing.
        var stem = best.Word[..Math.Min(best.Word.Length, Math.Max(4, best.Word.Length - 3))];
        var rival = sorted.Skip(1).FirstOrDefault(o => !o.Word.StartsWith(stem, StringComparison.Ordinal));
        if (rival != null && rival.Distance - best.Distance < Margin) return null;
        return best.Word;
    }

    /// Scans the word list; tens of milliseconds, and only for an unknown word.
    static List<Option> Soundalikes(string word)
    {
        var bytes = Words.Value;
        var w = System.Text.Encoding.ASCII.GetBytes(word);
        var found = new List<Option>();
        if (bytes == null || w.Length < 2) return found;
        var target = Sounds(w);
        int start = 0;
        for (int i = 0; i < bytes.Length; i++)
        {
            if (bytes[i] != 10) continue;
            int end = i > start && bytes[i - 1] == 13 ? i - 1 : i;
            int n = end - start;
            if (n >= MinimumLength - 1 && Math.Abs(n - w.Length) <= 4 && bytes[start] >= 97) // lowercase entries only: no names
            {
                // Same opening sound, give or take a vowel: skips most of the list cheaply.
                if (Opening(bytes[start], bytes[start + 1], w[0], w[1]))
                {
                    var entry = bytes.AsSpan(start, n).ToArray();
                    var s = Sounds(entry);
                    var limit = (Math.Max(Limit(w.Length), MaximumDistanceAgreed) + Margin) * Math.Max(s.Length, target.Length);
                    if (Math.Abs(s.Length - target.Length) <= 3 && Distance(target, s, limit) is double d)
                        found.Add(new Option(System.Text.Encoding.ASCII.GetString(entry), d / Math.Max(s.Length, target.Length)));
                }
            }
            start = i + 1;
        }
        return found;
    }

    // Sound

    static readonly HashSet<byte> Vowels = [.. "aeiou"u8.ToArray()];

    static bool Opening(byte a, byte a2, byte b, byte b2)
    {
        if (a == b || (Vowels.Contains(a) && Vowels.Contains(b))) return true;
        static byte Sound(byte x, byte y) => ((char)x, (char)y) switch
        {
            ('p', 'h') => (byte)'f',
            ('p', 'n') or ('k', 'n') or ('g', 'n') or ('m', 'n') => (byte)'n',
            ('p', 's') or ('c', 'e') or ('c', 'i') or ('c', 'y') or ('z', _) or ('x', _) => (byte)'s',
            ('p', 't') => (byte)'t',
            ('w', 'r') => (byte)'r',
            ('c', _) or ('q', _) => (byte)'k',
            _ => x,
        };
        if (Sound(a, a2) == Sound(b, b2)) return true;
        return (a == 'h' && Vowels.Contains(b)) || (b == 'h' && Vowels.Contains(a));
    }

    /// Rough pronunciation: S is "sh", C is "ch", doubled letters collapse.
    public static byte[] Sounds(byte[] w)
    {
        byte At(int i) => i >= 0 && i < w.Length ? w[i] : (byte)0;
        bool Has(int i, string s)
        {
            if (i + s.Length > w.Length) return false;
            for (int k = 0; k < s.Length; k++) if (w[i + k] != s[k]) return false;
            return true;
        }
        var output = new List<byte>(w.Length + 2);
        void Add(string s) { foreach (var ch in s) if (output.Count == 0 || output[^1] != ch) output.Add((byte)ch); }
        int i = 0;
        while (i < w.Length)
        {
            var c = (char)w[i];
            if (i == 0 && (Has(0, "pn") || Has(0, "ps") || Has(0, "pt") || Has(0, "kn") || Has(0, "gn") || Has(0, "wr") || Has(0, "mn"))) { i++; continue; }
            if (Has(i, "tious") || Has(i, "cious") || Has(i, "xious")) { Add(c == 'x' ? "kSus" : "Sus"); i += 5; continue; }
            if (Has(i, "tion") || Has(i, "sion")) { Add("Sun"); i += 4; continue; }
            if (Has(i, "sch")) { Add("sk"); i += 3; continue; }
            if (Has(i, "ph")) { Add("f"); i += 2; continue; }
            if (Has(i, "th")) { Add("t"); i += 2; continue; }
            if (Has(i, "sh")) { Add("S"); i += 2; continue; }
            if (Has(i, "ch")) { Add(i == 0 || At(i + 2) == 'r' || At(i + 2) == 'l' ? "k" : "C"); i += 2; continue; }
            if (Has(i, "ck")) { Add("k"); i += 2; continue; }
            if (Has(i, "qu")) { Add("kw"); i += 2; continue; }
            if (Has(i, "gh")) { Add(i == 0 ? "g" : ""); i += 2; continue; }
            if (Has(i, "rh")) { Add("r"); i += 2; continue; }
            if (Has(i, "oe") || Has(i, "ae")) { Add("e"); i += 2; continue; }
            switch (c)
            {
                case 'c': Add("eiy".Contains((char)At(i + 1)) && At(i + 1) != 0 ? "s" : "k"); break;
                case 'q': Add("k"); break;
                case 'x': Add(i == 0 ? "s" : "ks"); break;
                case 'y': Add("i"); break;
                case 'z': Add("s"); break;
                case 'h': break;
                case 'j': Add("j"); break;
                case >= 'a' and <= 'z': if (output.Count == 0 || output[^1] != w[i]) output.Add(w[i]); break;
            }
            i++;
        }
        if (w.Length > 4 && w[^1] == 'e' && output.Count > 0 && output[^1] == 'e') output.RemoveAt(output.Count - 1);
        return [.. output];
    }

    static readonly HashSet<(byte, byte)> Close = new[] { "td", "bp", "sS", "fv", "kg", "mn", "SC", "jS", "Ck", "tS", "kS", "jg", "uw", "rl" }
        .SelectMany(p => new[] { ((byte)p[0], (byte)p[1]), ((byte)p[1], (byte)p[0]) }).ToHashSet();

    static double Cost(byte a, byte b)
    {
        if (a == b) return 0;
        return (Vowels.Contains(a), Vowels.Contains(b)) switch
        {
            (true, true) => 0.35,
            (false, false) => Close.Contains((a, b)) ? 0.45 : 1,
            _ => 1,
        };
    }

    static double Gap(byte c) => Vowels.Contains(c) ? 0.4 : 0.9;

    /// Weighted edit distance; null once it must exceed `limit`.
    public static double? Distance(byte[] a, byte[] b, double limit)
    {
        var row = new double[b.Length + 1];
        for (int j = 0; j < b.Length; j++) row[j + 1] = row[j] + Gap(b[j]);
        foreach (var x in a)
        {
            var next = new double[b.Length + 1];
            next[0] = row[0] + Gap(x);
            var low = next[0];
            for (int j = 0; j < b.Length; j++)
            {
                var v = Math.Min(row[j] + Cost(x, b[j]), Math.Min(row[j + 1] + Gap(x), next[j] + Gap(b[j])));
                next[j + 1] = v;
                low = Math.Min(low, v);
            }
            if (low > limit) return null;
            row = next;
        }
        return row[^1] <= limit ? row[^1] : null;
    }

    public static byte[] Letters(string s) => System.Text.Encoding.ASCII.GetBytes(new string(s.ToLowerInvariant().Where(c => c is >= 'a' and <= 'z').ToArray()));
}

/// Windows' own spell checker (the one Edge and Office use), through its COM interface.
sealed class SpellChecker
{
    [ComImport, Guid("8E018A9D-2415-4677-BF08-794EA61F94BB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellCheckerFactory
    {
        IEnumString SupportedLanguages { get; }
        int IsSupported([MarshalAs(UnmanagedType.LPWStr)] string languageTag);
        ISpellChecker CreateSpellChecker([MarshalAs(UnmanagedType.LPWStr)] string languageTag);
    }

    [ComImport, Guid("B6FD0B71-E2BC-4653-8D05-F197E412770B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellChecker
    {
        [return: MarshalAs(UnmanagedType.LPWStr)] string get_LanguageTag();
        IEnumSpellingError Check([MarshalAs(UnmanagedType.LPWStr)] string text);
        IEnumString Suggest([MarshalAs(UnmanagedType.LPWStr)] string word);
    }

    [ComImport, Guid("803E3BD4-2828-4410-8290-418D1D73C762"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEnumSpellingError
    {
        [PreserveSig] int Next(out ISpellingError? error);
    }

    [ComImport, Guid("B7C82D61-FBE8-4B47-9B27-6C0D2E0DE0A3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISpellingError
    {
        uint get_StartIndex();
        uint get_Length();
    }

    [ComImport, Guid("7AB36653-1796-484B-BDFA-E74F1DB7C1DC")]
    class SpellCheckerFactoryClass { }

    static readonly Lazy<SpellChecker?> Shared = new(() =>
    {
        try
        {
            var factory = (ISpellCheckerFactory)new SpellCheckerFactoryClass();
            foreach (var tag in new[] { System.Globalization.CultureInfo.CurrentCulture.Name, "en-US", "en-GB" })
                if (tag.StartsWith("en", StringComparison.OrdinalIgnoreCase) && factory.IsSupported(tag) != 0)
                    return new SpellChecker(factory.CreateSpellChecker(tag));
        }
        catch (Exception e) { Log.Error("spell checker unavailable: " + e.Message); }
        return null;
    });

    public static SpellChecker? Instance => Shared.Value;

    readonly ISpellChecker checker;
    readonly object gate = new();
    SpellChecker(ISpellChecker checker) { this.checker = checker; }

    public bool Misspelled(string word)
    {
        lock (gate)
        {
            try { return checker.Check(word).Next(out var error) == 0 && error != null; }
            catch { return false; }
        }
    }

    public List<string> Suggestions(string word)
    {
        var list = new List<string>();
        lock (gate)
        {
            try
            {
                var e = checker.Suggest(word);
                var one = new string[1];
                while (e.Next(1, one, IntPtr.Zero) == 0) list.Add(one[0]);
            }
            catch { }
        }
        return list;
    }
}
