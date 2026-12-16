using System.Text.Json.Nodes;

namespace Capsay;

/// Stage 2. Takes the raw transcript, returns cleaned text.
interface ICleanupEngine : IDisposable
{
    Task<string> Clean(string raw, CancellationToken token = default);
}

static class CleanupEngines
{
    /// For general-purpose small models. S1-mini needs its own trained prompt instead.
    public const string SystemPrompt =
        "You are a transcription formatter. Clean up the raw dictated text: fix punctuation and capitalization, " +
        "remove filler words (um, uh, like, you know), and resolve self-corrections (e.g., 'meet at 3 actually make it 4' " +
        "-> 'Meet at 4'). Preserve the speaker's exact wording, tone, and intent. Do NOT answer questions, add commentary, " +
        "or wrap output in quotes. Output ONLY the cleaned text.";

    public static async Task<ICleanupEngine?> Load(CleanupModel model, S1Styling styling, string ollamaModel, Action<double> progress, CancellationToken token)
    {
        ICleanupEngine engine;
        // The user's own GGUF replaces the download; it gets the prompt of the model picked.
        var custom = CustomModels.Clean(Settings.Shared.CleanupModelPath);
        async Task<string> Weights(ModelFile download) =>
            custom.Length > 0 ? CustomModels.Gguf(custom, "cleanup model") : await ModelStore.Ensure(download, progress, token);
        switch (model)
        {
            case CleanupModel.None: return null;
            case CleanupModel.S1Mini:
                var s1 = await Weights(ModelStore.S1Mini);
                engine = new S1MiniEngine(await LlamaServer.Start(s1, token), styling);
                break;
            case CleanupModel.Qwen08:
                var qwen = await Weights(ModelStore.Qwen08);
                engine = new QwenEngine(await LlamaServer.Start(qwen, token));
                break;
            default:
                engine = await OllamaEngine.Create(ollamaModel);
                break;
        }
        try { await engine.Clean("um this is a warm up", token); } // loads the weights, caches the prompt
        catch (OperationCanceledException) { engine.Dispose(); throw; }
        catch { }
        return engine;
    }

    public static int TokenBudget(string raw) => System.Text.Encoding.UTF8.GetByteCount(raw) / 2 + 48;
}

/// S1-mini was trained on one fixed system prompt plus a control line, with an
/// empty think block and greedy decoding. Any other prompt degrades it.
sealed class S1MiniEngine(LlamaServer server, S1Styling styling) : ICleanupEngine
{
    readonly string prefix =
        "<|im_start|>system\nYou are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the " +
        "styling, structure, and context settings; clean the transcript to match those settings and output only the " +
        "cleaned text.<|im_end|>\n<|im_start|>user\n" +
        $"[Styling: {S1Stylings.Raw(styling)}] [Structure: prose] [Context: general]\n\n";

    public Task<string> Clean(string raw, CancellationToken token = default) =>
        server.Complete(prefix, raw, "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", CleanupEngines.TokenBudget(raw), token);

    public void Dispose() => server.Dispose();
}

sealed class QwenEngine(LlamaServer server) : ICleanupEngine
{
    public Task<string> Clean(string raw, CancellationToken token = default) =>
        server.Complete($"<|im_start|>system\n{CleanupEngines.SystemPrompt}<|im_end|>\n<|im_start|>user\n", raw,
            "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", CleanupEngines.TokenBudget(raw), token);

    public void Dispose() => server.Dispose();
}

sealed class OllamaEngine : ICleanupEngine
{
    readonly string model;
    OllamaEngine(string model) { this.model = model; }

    public static async Task<OllamaEngine> Create(string model)
    {
        if (model.Length == 0) throw new SayException("Pick an Ollama model in Settings.");
        if (!(await OllamaClient.LocalModels()).Any(m => m.Name == model)) throw OllamaClient.NotLocal(model);
        return new OllamaEngine(model);
    }

    public async Task<string> Clean(string raw, CancellationToken token = default)
    {
        var reply = await OllamaClient.Post("api/chat", new JsonObject
        {
            ["model"] = model, ["stream"] = false, ["think"] = false, ["keep_alive"] = "30m",
            ["messages"] = new JsonArray(
                new JsonObject { ["role"] = "system", ["content"] = CleanupEngines.SystemPrompt },
                new JsonObject { ["role"] = "user", ["content"] = raw }),
            ["options"] = new JsonObject { ["temperature"] = 0, ["num_ctx"] = 4096, ["num_predict"] = CleanupEngines.TokenBudget(raw) },
        }, TimeSpan.FromSeconds(60), token);
        return JsonNode.Parse(reply)?["message"]?["content"]?.GetValue<string>() ?? "";
    }

    public void Dispose() { }
}
