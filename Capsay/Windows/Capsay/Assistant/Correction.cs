using System.Text.RegularExpressions;

namespace Capsay;

/// "Actually, open Notepad instead", "no, Thursday December 17": the person is changing what they
/// asked for, not giving a new command that begins with "no" or "actually".
static class Correction
{
    const string Lead = @"^(?i)(?:(?:actually|no|nope|nah|wait|sorry|oops|hold on|scratch that|not that(?: one)?|i mean|i meant|i said|rather|instead|don't do that|do not do that|cancel that|forget that)[,.!:;\u2014-]*\s+)+";
    const string Tail = @"(?i)[,.]?\s+(?:instead(?: of that)?|rather)\s*[.!?]*$";

    /// What the correction asks for, or null when the words are not one.
    public static string? Strip(string text)
    {
        var trimmed = text.Trim();
        var rest = Regex.Replace(trimmed, Lead, "");
        rest = Regex.Replace(rest, Tail, "");
        rest = Regex.Replace(rest, @"^(?i)(?:do|try)\s+(?=(?:open|close|quit|play|check|show|read|search|go|text|call|find|turn|set|add)\b)", "");
        rest = rest.Trim(' ', ',', '.', ';', ':', '\u2014', '-');
        if (rest == trimmed || rest.Length < 2 || SpokenAnswer.IsCasual(rest) || SpokenAnswer.Bare(rest) != null
            || Regex.IsMatch(rest, @"(?i)^(?:thanks?|thank you|problem|worries|way|more|one|idea|clue)\b")) return null;
        return rest;
    }

    /// "Clay a youtube video" is "play ...": the two sound alike, and only "play" fits before "a video".
    public static string Misheard(string text) =>
        System.Text.RegularExpressions.Regex.Replace(text, @"(?i)^((?:(?:ok|okay|now|please|hey|can you|could you)[,]?\s+)*)(?:clay|plea|blay|flay|pray|plate|lay|pay|play)(?:\s+in)?(?=\s+(?:me\s+)?(?:a|an|the|some)\s+(?:.{0,60}?\s)?videos?\b)", "$1play");
}
