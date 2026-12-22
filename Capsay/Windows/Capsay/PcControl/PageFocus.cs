using System.Text.RegularExpressions;

namespace Capsay;

/// Picks the part of a page a question is about. Reading a full page takes the model several
/// seconds; the lines that share the question's words, what surrounds them and the top of the page
/// usually hold the answer. Whenever that is unclear, the whole page is used.
static class PageFocus
{
    public const int Limit = 2400, Most = 5200;

    /// What was sent last, so a follow-up about the same page adds to it: the model has already read that part.
    public sealed record Sent(string Page, string Text);

    public static string Excerpt(string page, string question, Sent? last)
    {
        var wanted = Pick(page, question);
        if (last == null || last.Page != page) return wanted;
        if (last.Text == page || wanted == page) return page;
        var more = Units(wanted).Where(u => !last.Text.Contains(u)).ToList();
        if (more.Count == 0) return last.Text;
        var joined = last.Text + "\n\nMore of the same page:\n" + string.Join("\n", more);
        return joined.Length > Most ? page : joined;
    }

    public static string Pick(string page, string question)
    {
        if (page.Length <= Limit + 400) return page;
        var q = question.ToLowerInvariant().Replace('’', '\'');
        // These need the whole page: steps and reasons are spread over it. In a chat the newest message is at the end, whatever its words.
        if (QuestionKind.WantsDetail(question) || Regex.IsMatch(q, @"\b(?:summar\w*|translate|read|list|all|every\w*|each|whole|entire|compare|how many|main points?|key points?|tl;?dr|about|last|latest|recent\w*|new|newest|said|sen[dt]|text\w*|messages?|repl\w+|respond\w*|e-?mails?|how (?:do|to|can|would|should|does|did)|why|steps?|instructions?|can (?:it|this|i|you|they)|options?|features?|differen\w*|requirements?|need(?:ed|s)? to)\b")) return page;
        var parts = Units(page);
        var want = Keywords(q);
        var kept = new SortedSet<int>();
        int used = 0;
        void Keep(int i, int cap)
        {
            if (i < 0 || i >= parts.Count || kept.Contains(i) || used + parts[i].Length + 1 > cap) return;
            kept.Add(i);
            used += parts[i].Length + 1;
        }
        if (want.Count == 0)
        {
            // "What's on my screen?": the top says what it is. Anything vaguer gets the whole page.
            if (!Regex.IsMatch(q, @"\b(?:on|see) (?:my |the |this )?(?:screen|page)\b|\blooking at\b")) return page;
        }
        else
        {
            var hits = parts.Select((p, i) => (i, n: Keywords(p.ToLowerInvariant()).Count(want.Contains))).Where(h => h.n > 0).ToList();
            if (hits.Count == 0) return page;
            for (int i = 0; i < parts.Count && used + parts[i].Length <= 400; i++) Keep(i, 400);
            foreach (var (i, _) in hits.OrderByDescending(h => h.n).ThenBy(h => h.i))
                foreach (var near in new[] { i, i + 1, i - 1, i + 2, i + 3 }) Keep(near, Limit);
        }
        for (int i = 0; i < parts.Count; i++) Keep(i, Limit);
        return string.Join("\n", kept.Select(i => parts[i]));
    }

    /// The page's lines, long ones cut at a space so one line can't take all the room.
    static List<string> Units(string text)
    {
        var output = new List<string>();
        foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            if (line.Length <= 220) { output.Add(line); continue; }
            var now = "";
            foreach (var word in line.Split(' ', StringSplitOptions.RemoveEmptyEntries))
            {
                if (now.Length + word.Length > 160) { output.Add(now); now = ""; }
                now += (now.Length == 0 ? "" : " ") + word;
            }
            if (now.Length > 0) output.Add(now);
        }
        return output;
    }

    static readonly HashSet<string> Common = ["the", "and", "for", "you", "what", "whats", "which", "who", "whos", "when", "whens", "where", "wheres", "why", "how",
        "does", "did", "was", "are", "were", "has", "have", "had", "will", "would", "could", "should", "can", "this", "that", "these", "those", "there", "here",
        "with", "from", "screen", "page", "see", "say", "tell", "show", "look", "looking", "now", "right", "please", "it", "its", "any", "get", "got", "much", "many",
        "just", "current", "currently", "hey", "okay", "mine", "your", "yours", "them", "they", "his", "her", "she", "him", "our", "not", "but", "out", "one", "is", "my"];

    /// Words worth matching, without plural endings.
    static HashSet<string> Keywords(string text) =>
        Regex.Split(text.Replace("'", ""), @"[^\p{L}\p{Nd}]+").Where(w => w.Length >= 3 && !Common.Contains(w)).Select(w => w.Length > 3 && w.EndsWith('s') ? w[..^1] : w).ToHashSet();

    /// The reply says the answer isn't there. After an excerpt, that may only mean it was left out.
    public static bool SaysMissing(string reply) => Regex.IsMatch(reply, @"(?i)\b(?:(?:don['’]?t|do not|doesn['’]?t|does not|can['’]?t|cannot|isn['’]?t|is not|not|no)\b.{0,40}\b(?:see|show\w*|mention\w*|list\w*|visible|find|specif\w*|say|provided|available|information|include\w*|there|on (?:the|your) screen))\b");
}
