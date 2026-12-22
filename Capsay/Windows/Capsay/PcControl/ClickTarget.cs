using System.Text.RegularExpressions;

namespace Capsay;

/// What "click ..." refers to, and how well a label on screen matches it. Pure text.
sealed class ClickTarget
{
    public enum Kinds { Label, Input, Video, Result }
    public Kinds Kind { get; private set; } = Kinds.Label;
    public int Index { get; private set; }          // for "second video"; -1 is the last
    public List<string> Wanted { get; } = [];       // ways to say it, best first
    public string[] Topic { get; private set; } = []; // "a Minecraft video": the first video about that

    static readonly Dictionary<string, int> Ordinals = new()
    {
        ["first"] = 0, ["1st"] = 0, ["top"] = 0, ["second"] = 1, ["2nd"] = 1, ["third"] = 2, ["3rd"] = 2, ["fourth"] = 3, ["4th"] = 3,
        ["fifth"] = 4, ["5th"] = 4, ["sixth"] = 5, ["seventh"] = 6, ["eighth"] = 7, ["ninth"] = 8, ["tenth"] = 9, ["last"] = -1,
    };
    static readonly Dictionary<string, int> Numbers = new()
    {
        ["one"] = 0, ["two"] = 1, ["three"] = 2, ["four"] = 3, ["five"] = 4, ["six"] = 5, ["1"] = 0, ["2"] = 1, ["3"] = 2, ["4"] = 3, ["5"] = 4, ["6"] = 5,
    };

    public ClickTarget(string label)
    {
        var text = Regex.Replace(Text.Normalize(label), @"^the\s+", "");
        var words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length >= 2 && words[0] is "a" or "an" or "any" or "some" && words[^1] is "video" or "videos")
        {
            Kind = Kinds.Video;
            Topic = words[1..^1];
            return;
        }
        static Kinds? KindOf(string noun) => noun switch
        {
            "video" or "videos" or "clip" or "short" => Kinds.Video,
            "result" or "link" or "article" or "post" or "item" or "option" or "one" or "story" => Kinds.Result,
            _ => null,
        };
        if (words.Length > 0 && Ordinals.TryGetValue(words[0], out var n) && words.Length <= 4)
        {
            var rest = words.Skip(1).ToList();
            var k = rest.Select(KindOf).FirstOrDefault(x => x != null);
            if (k != null && rest.All(w => KindOf(w) != null || w is "search" or "youtube" or "google" or "page" or "web")) { Kind = k.Value; Index = n; return; }
        }
        if (words.Length == 3 && words[1] == "number" && KindOf(words[0]) is { } kind && Numbers.TryGetValue(words[2], out var number)) { Kind = kind; Index = number; return; }

        Wanted.Add(text);
        var noun2 = Regex.Replace(text, @"\s+(button|link|tab|checkbox|check box|icon|menu|option|video)$", "");
        if (noun2 != text && noun2.Length > 0) Wanted.Add(noun2);
        var m = Regex.Match(text, @"\s+(bar|box|field|input)$");
        if (m.Success)
        {
            Kind = Kinds.Input;
            var name = text[..m.Index];
            Wanted.Add(name);
            if (name.EndsWith("search")) Wanted.Add("search"); // "youtube search bar"
        }
    }

    /// 0 exact, 1 starts with, 2 whole phrase inside, 3 part of a word, 4 all the words in order
    /// with others between, 5 sounds alike. Null when it does not match.
    public static int? Rank(string label, string wanted)
    {
        var t = Text.Normalize(label);
        var w = wanted;
        if (t.Length == 0 || w.Length == 0) return null;
        if (t == w) return 0;
        if (w == "skip" && (t == "skip navigation" || t.StartsWith("skip to "))) return null;
        if (w.Length < 3) return null; // too short to match loosely
        if ((" " + t + " ").Contains(" " + w + " ")) return t.StartsWith(w) ? 1 : 2;
        var want = w.Split(' ');
        var have = t.Split(' ');
        if (want.Length == 1) return t.Contains(w) ? 3 : null;
        int InOrder(Func<string, string, bool> same)
        {
            int i = 0, hits = 0;
            foreach (var word in want)
            {
                var at = -1;
                for (int j = i; j < have.Length; j++) if (same(have[j], word)) { at = j; break; }
                if (at >= 0) { hits++; i = at + 1; }
                if (i >= have.Length) break;
            }
            return hits;
        }
        if (InOrder((a, b) => a == b) == want.Length) return 4;
        if (want.Length < 3) return null;
        static bool Alike(string a, string b)
        {
            if (a == b) return true;
            var x = HardWords.Sounds(HardWords.Letters(a));
            var y = HardWords.Sounds(HardWords.Letters(b));
            var n = (double)Math.Max(Math.Max(x.Length, y.Length), 1);
            return a.Length > 2 && b.Length > 2 && (HardWords.Distance(x, y, n) ?? n) / n <= 0.2;
        }
        // Three words in four may be right for a title that was slightly misheard.
        return (double)InOrder(Alike) / want.Length >= 0.75 ? 5 : null;
    }

    /// One entry per video, whatever else is in the link.
    public static string? VideoKey(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u)) return null;
        if (u.AbsolutePath == "/watch")
        {
            var v = System.Web.HttpUtility.ParseQueryString(u.Query)["v"];
            if (!string.IsNullOrEmpty(v)) return "v:" + v;
        }
        foreach (var prefix in new[] { "/shorts/", "/video/", "/videos/" })
            if (u.AbsolutePath.StartsWith(prefix) && u.AbsolutePath.Length > prefix.Length) return u.AbsolutePath;
        if (u.Host.EndsWith("vimeo.com") && u.AbsolutePath.Length > 4 && u.AbsolutePath[1..].All(char.IsDigit)) return u.AbsolutePath;
        return null;
    }
}
