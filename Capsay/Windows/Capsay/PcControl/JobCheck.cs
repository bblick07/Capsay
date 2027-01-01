namespace Capsay;

/// Capsay's models sometimes report a job as done that isn't: "Document renamed", with nothing renamed. Before its
/// last words are believed, the last thing the job needed is held against what was really done.
static class JobCheck
{
    public static async Task<bool> Happened(string goal, List<string> done, string screen, string say, OllamaModel model)
    {
        var user = $"Job: {goal}\n\nSteps that happened:\n" + (done.Count == 0 ? "(none)" : string.Join("\n", done.Select(d => "- " + d))) + $"\n\nScreen now: {screen}\n\nThe helper says: \"{say}\"";
        // Asked Speed's way, Performance doubts jobs that are done. It is good at pointing to the step that did it.
        if (model.Name != ModelTiers.Speed)
        {
            var p = await PageSearch.Ask("""
                You check a helper's work on a computer. You see the job, the steps that really happened, and what the screen shows now. The helper says it is done, but may be wrong. Reply with ONE JSON object.
                "a_final": what the job asks for last, copied from the job.
                "b_step": the step in the list that did that, copied from the list, or "none".
                "z_done": "yes" if there is such a step, or the screen shows the result. "no" if there is no such step.
                A click on the button that does it counts, and so does typing that ends with pressing Return. You don't need more proof than the step. Opening an app or a menu, filling in a field without submitting it, waiting or scrolling don't count for a job that sends, books, deletes, renames or changes something.
                """, user, """{"type":"object","properties":{"a_final":{"type":"string"},"b_step":{"type":"string"},"z_done":{"type":"string","enum":["yes","no"]}},"required":["a_final","b_step","z_done"]}""", model, 200);
            return (string?)p["z_done"] != "no" || ((string?)p["b_step"] ?? "").Trim(' ', '.', '"', '\'', '-', '(', ')').ToLowerInvariant() is not ("" or "none");
        }
        var o = await PageSearch.Ask("""
            You check a helper's work on a computer. You see the job, the steps that really happened, and what the screen shows now. The helper says it is done, but may be wrong. Reply with ONE JSON object.
            "a_needed": the very last thing that has to happen for this job (if it lists several, the final one), like "press Send" or "the name changes".
            "b_happened": "yes" if a step above did that or the screen shows its result. "no" if no step did it, or the screen shows it didn't work.
            Opening an app or a menu, filling in a field or scrolling is not the last step of a job that sends, books, deletes, renames or changes something. When the job is only to click, open, search, scroll or play something, the step that did it is enough, and the screen may show anything.
            """, user,
            """{"type":"object","properties":{"a_needed":{"type":"string"},"b_happened":{"type":"string","enum":["yes","no"]}},"required":["a_needed","b_happened"]}""", model, 120);
        return (string?)o["b_happened"] != "no";
    }

    /// A step that must not happen twice: with one of these done, a doubted job is left for the user to look at.
    public static bool OnlyOnce(string step) => System.Text.RegularExpressions.Regex.IsMatch(step,
        @"(?i)(?:clicked|pressed) [^;]{0,12}\b(?:send|submit|post|publish|share|buy|pay|order|check ?out|book|reserve|confirm|add|create|delete|remove|sign up|subscribe|register|finish|done|save|upload|transfer|reply)\b|^sent |pressed (?:Return|Enter)");
}
