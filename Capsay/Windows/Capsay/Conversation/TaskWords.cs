using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Capsay;

/// What someone says while a task is running: a change to it, another job for afterwards, or
/// nothing to do with Capsay. The model decides, from the task and the words; "stop" never waits for it.
static class TaskWords
{
    public enum Kind { Change, After, Other, Unsure }

    const string Prompt = """
        A computer assistant is in the middle of a task when its microphone hears something. Decide what the words are:
        change: they correct, narrow, answer or redirect the task that is running, or ask to do it differently.
        after: they ask the assistant for something more, once the task is done: a new job, a question for it, or the next step.
        other: they ask the assistant for nothing. People talking to each other or on the phone, small talk, "sounds good, see you then", and lines from a video, a show or a song, even one the task is playing.
        unsure: they ask the assistant for something, but it could be either a change or a new job.
        Words like "then", "after that", "when you're done", "also" and "next" mean after, even when the new job is about the same thing. Words like "actually", "no", "wait", "instead", "not that one" and "make it" mean change. A request that has nothing to do with the task is after, even with no such word.
        Examples, for the running task "Order a large cheese pizza":
        "make that a medium" is change. "with mushrooms too" is change. "no, from the other place" is change.
        "then play a movie" is after. "and dim the lights" is after. "how long is the drive to Boston" is after. "start a new note called groceries" is after.
        "did you walk the dog" is other. "okay talk to you tomorrow" is other.
        If the words name something to do that the running task is not doing, they are after, never change.
        """;

    const string RewritePrompt = "You rewrite a task for a computer assistant after the user changed it. Reply with the whole new task as one short instruction, in the user's words, and nothing else. Keep every part the user didn't change. Never add anything the user didn't say.";

    /// "open Photos and search for beach" and "no, mountains" become "open Photos and search for mountains".
    public static async Task<string?> Rewrite(string goal, string words, OllamaModel model)
    {
        var body = new JsonObject
        {
            ["model"] = model.Name, ["stream"] = false, ["keep_alive"] = ActionEngine.KeepAlive(model),
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "system", ["content"] = RewritePrompt },
                new JsonObject { ["role"] = "user", ["content"] = $"Task: {goal}\nThe user said: \"{words}\"\nNew task:" }),
            ["options"] = new JsonObject { ["num_ctx"] = ActionEngine.ContextTokens, ["num_predict"] = 100, ["temperature"] = 0 },
        };
        if (model.Thinks) body["think"] = false;
        try
        {
            var reply = JsonNode.Parse(await OllamaClient.Post("api/chat", body, TimeSpan.FromSeconds(20)));
            var text = (reply?["message"]?["content"]?.GetValue<string>() ?? "").Trim().Trim('"', '“', '”');
            text = System.Text.RegularExpressions.Regex.Replace(text, @"(?i)^(?:new )?task:\s*", "");
            // "... and don't send it to anyone": what isn't wanted is left out, not kept as a step.
            text = System.Text.RegularExpressions.Regex.Replace(text, @"(?i)[,;]?\s+(?:(?:and|then|but)\s+)*(?:don't|don’t|do not)\s+(?:send|text|share|message)\b[^,;.]*", "");
            return text.Length == 0 || text.Contains('\n') || text.Length > goal.Length + words.Length + 40 ? null : text;
        }
        catch { return null; }
    }

    public static async Task<Kind> Sort(string words, string goal, string doing, List<string> waiting, OllamaModel model)
    {
        var question = $"Task running: {goal}\nRight now: {doing}" + (waiting.Count == 0 ? "" : "\nAlready waiting: " + string.Join("; ", waiting)) + $"\nHeard: \"{words}\"";
        var body = new JsonObject
        {
            ["model"] = model.Name, ["stream"] = false, ["keep_alive"] = ActionEngine.KeepAlive(model),
            ["messages"] = new JsonArray(new JsonObject { ["role"] = "system", ["content"] = Prompt }, new JsonObject { ["role"] = "user", ["content"] = question }),
            ["format"] = JsonNode.Parse("""{"type":"object","properties":{"kind":{"type":"string","enum":["change","after","other","unsure"]}},"required":["kind"]}"""),
            // The same context size as every other request, or Ollama loads the model again.
            ["options"] = new JsonObject { ["num_ctx"] = ActionEngine.ContextTokens, ["num_predict"] = 20, ["temperature"] = 0 },
        };
        if (model.Thinks) body["think"] = false;
        try
        {
            var text = await OllamaClient.Post("api/chat", body, TimeSpan.FromSeconds(20));
            var kind = JsonNode.Parse(JsonNode.Parse(text)?["message"]?["content"]?.GetValue<string>() ?? "")?["kind"]?.GetValue<string>();
            return Enum.TryParse<Kind>(kind, true, out var k) ? k : Kind.Unsure;
        }
        catch { return Kind.Unsure; }
    }

    /// The answer to "Now, or after this?"
    public static Kind? Answer(string words)
    {
        if (words.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length > 6) return null;
        if (Regex.IsMatch(words, @"(?i)\b(?:after|later|next|then|when (?:it's|you're) done|queue)\b")) return Kind.After;
        return Regex.IsMatch(words, @"(?i)\b(?:now|right away|change it|instead|this one)\b") ? Kind.Change : null;
    }

    /// "Then text Sam" waits as "text Sam".
    public static string Job(string words)
    {
        var trimmed = Regex.Replace(words, @"^(?i)\W*(?:(?:and|then|also|next|okay|ok|after (?:that|this)|when (?:you're|you are|that's|it's) (?:done|finished)(?: with (?:that|this))?)\b[\s,]*)+", "");
        return trimmed.Length == 0 ? words : trimmed;
    }
}
