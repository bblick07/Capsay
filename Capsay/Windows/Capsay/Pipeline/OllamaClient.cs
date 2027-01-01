using System.Diagnostics;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Capsay;

sealed record OllamaModel(string Name, long Size, string[] Capabilities)
{
    public string SizeLabel => Size >= 1_000_000_000 ? $"{Size / 1e9:0.0} GB" : $"{Size / 1_000_000} MB";
    /// Qwen and other reasoning models must be told not to think out loud.
    public bool Thinks => Capabilities.Contains("thinking") || Name.Contains("qwen", StringComparison.OrdinalIgnoreCase);
    /// Takes pictures (Qwen3-VL and other vision models).
    public bool CanSee => Capabilities.Contains("vision") || !Name.StartsWith(LocalServer.Prefix) && (Name.Contains("-vl", StringComparison.OrdinalIgnoreCase) || Name.StartsWith("llava", StringComparison.OrdinalIgnoreCase));
    /// S1-mini only normalizes transcripts; embedding models cannot chat.
    public bool CanChat => !Name.Contains("s1-mini", StringComparison.OrdinalIgnoreCase) && (Capabilities.Length == 0 || Capabilities.Contains("completion"));
}

/// Ollama on this PC, or the local server picked in Settings (LocalServer). Nothing else.
static class OllamaClient
{
    public static readonly string Base = "http://localhost:" + (Environment.GetEnvironmentVariable("CAPSAY_OLLAMA_PORT") ?? "11434");
    static readonly HttpClient Http = new() { Timeout = Timeout.InfiniteTimeSpan };

    public static string? Executable
    {
        get
        {
#if LINUX
            return Sh.Which("ollama") ?? (File.Exists("/usr/local/bin/ollama") ? "/usr/local/bin/ollama" : null);
#else
            var local = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Ollama");
            foreach (var path in new[] { Path.Combine(local, "ollama.exe"), @"C:\Program Files\Ollama\ollama.exe" })
                if (File.Exists(path)) return path;
            return null;
#endif
        }
    }

    static string? App
    {
        get
        {
#if LINUX
            return null; // the installer runs Ollama as a service
#else
            var local = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Ollama", "ollama app.exe");
            return File.Exists(local) ? local : null;
#endif
        }
    }

    public static Exception NotRunning()
    {
        OllamaInstaller.Wanted = Executable == null;
        return new SayException(OllamaInstaller.Wanted
            ? "Ask AI needs Ollama, a free app that runs the AI on this computer. Press Install Ollama, or get it from ollama.com."
            : "Ollama is not running. Open Ollama and try again.");
    }

    public static Exception NotLocal(string name) => new SayException($"{name} is not installed as a local model.");

    /// Installed models that actually run on this PC. Ollama can also proxy to hosted models;
    /// those are left out so speech never leaves the machine.
    public static async Task<List<OllamaModel>> LocalModels(CancellationToken token = default)
    {
        string text;
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(token);
            cts.CancelAfter(3000);
            text = await Http.GetStringAsync(Base + "/api/tags", cts.Token);
        }
        catch (Exception) when (!token.IsCancellationRequested) { throw NotRunning(); }
        OllamaInstaller.Wanted = false; // it answers, wherever it is installed
        var list = new List<OllamaModel>();
        foreach (var m in JsonNode.Parse(text)?["models"]?.AsArray() ?? [])
        {
            if (m == null) continue;
            var name = m["name"]?.GetValue<string>() ?? "";
            var size = m["size"]?.GetValue<long>() ?? 0;
            if (m["remote_host"] != null || name.EndsWith("cloud") || size <= 10_000_000) continue;
            var caps = m["capabilities"]?.AsArray().Select(c => c?.GetValue<string>() ?? "").ToArray() ?? [];
            list.Add(new OllamaModel(name, size, caps));
        }
        return list;
    }

    /// Opens Ollama in the background if it is installed but not running. True once it answers.
    public static async Task<bool> EnsureRunning()
    {
        try { await LocalModels(); return true; } catch { }
        var app = App ?? Executable;
        if (app == null) return false;
        try
        {
            var start = new ProcessStartInfo(app) { UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden };
            if (app == Executable) start.ArgumentList.Add("serve");
            Process.Start(start);
        }
        catch { return false; }
        for (int i = 0; i < 40; i++)
        {
            await Task.Delay(500);
            try { await LocalModels(); return true; } catch { }
        }
        return false;
    }

    /// The recipe `ollama show --modelfile` prints, including the path of the weights file.
    public static async Task<string> Modelfile(string model)
    {
        var reply = await Post("api/show", new JsonObject { ["model"] = model }, TimeSpan.FromSeconds(30));
        return JsonNode.Parse(reply)?["modelfile"]?.GetValue<string>() ?? throw new SayException($"Couldn't read {model} from Ollama.");
    }

    const string Broken = "The AI stopped answering. Quit Ollama, open it again, and try once more.";

    /// After a graphics error, Ollama answers every request with nothing until the model is loaded again.
    /// A real reply, even an empty one, ends with how much was read and written.
    public static bool IsBroken(JsonNode? last)
    {
        if (last?["message"] is JsonNode m && (m["tool_calls"] != null || (string?)m["content"] is { Length: > 0 })) return false;
        double Count(string key) { try { return last?[key]?.GetValue<double>() ?? 0; } catch { return 0; } }
        return Count("eval_count") < 1 && Count("prompt_eval_count") < 1 && (string?)last?["done_reason"] != "load";
    }

    static bool Crashed(string message) => System.Text.RegularExpressions.Regex.IsMatch(message, @"(?i)compute error|runner|ggml|metal|cuda|vulkan|exit status");

    /// Only chat requests are tried again, once, with the model loaded afresh.
    public static async Task<string> Post(string path, JsonObject body, TimeSpan timeout, CancellationToken token = default)
    {
        if (path != "api/chat" || LocalServer.Handles(body) || (string?)body["model"] is not { } model) return await PostOnce(path, body, timeout, token);
        try
        {
            var text = await PostOnce(path, body, timeout, token);
            JsonNode? reply = null;
            try { reply = JsonNode.Parse(text); } catch (JsonException) { }
            if (!IsBroken(reply)) return text;
        }
        catch (SayException e) when (Crashed(e.Message)) { }
        await Unload(model);
        return await PostOnce(path, body, timeout, token);
    }

    static async Task<string> PostOnce(string path, JsonObject body, TimeSpan timeout, CancellationToken token)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(token);
        cts.CancelAfter(timeout);
        if (LocalServer.Handles(body)) return await LocalServer.Post(body, cts.Token);
        using var content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        HttpResponseMessage response;
        try { response = await Http.PostAsync($"{Base}/{path}", content, cts.Token); }
        catch (HttpRequestException) { throw NotRunning(); }
        using (response)
        {
            var text = await response.Content.ReadAsStringAsync(cts.Token);
            if (!response.IsSuccessStatusCode)
            {
                var message = TryError(text);
                throw new SayException(message ?? $"Ollama returned HTTP {(int)response.StatusCode}.");
            }
            return text;
        }
    }

    static string? TryError(string text)
    {
        try { return JsonNode.Parse(text)?["error"]?.GetValue<string>(); } catch { return null; }
    }

    /// Calls `onLine` for each JSON object of a streaming reply.
    public static async Task Stream(string path, JsonObject body, TimeSpan timeout, Func<JsonNode, Task> onLine, CancellationToken token = default)
    {
        if (path != "api/chat" || LocalServer.Handles(body) || (string?)body["model"] is not { } model) { await StreamOnce(path, body, timeout, onLine, token); return; }
        for (int go = 0; ; go++)
        {
            var began = false;
            JsonNode? last = null;
            try
            {
                await StreamOnce(path, body, timeout, line =>
                {
                    if (line["message"] is JsonNode said && (said["tool_calls"] != null || (string?)said["content"] is { Length: > 0 })) began = true;
                    last = line;
                    return onLine(line);
                }, token);
                if (began || !IsBroken(last)) return;
            }
            catch (SayException e) when (Crashed(e.Message))
            {
                await Unload(model);
                if (began || go > 0) throw;
                continue;
            }
            await Unload(model);
            if (go > 0) throw new SayException(Broken);
        }
    }

    static async Task StreamOnce(string path, JsonObject body, TimeSpan timeout, Func<JsonNode, Task> onLine, CancellationToken token)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(token);
        cts.CancelAfter(timeout);
        if (LocalServer.Handles(body)) { await LocalServer.Stream(body, onLine, cts.Token); return; }
        using var request = new HttpRequestMessage(HttpMethod.Post, $"{Base}/{path}") { Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json") };
        HttpResponseMessage response;
        try { response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cts.Token); }
        catch (HttpRequestException) { throw NotRunning(); }
        using (response)
        {
            await using var stream = await response.Content.ReadAsStreamAsync(cts.Token);
            using var reader = new StreamReader(stream);
            string? line;
            while ((line = await reader.ReadLineAsync(cts.Token)) != null)
            {
                if (string.IsNullOrWhiteSpace(line)) continue;
                JsonNode? node;
                try { node = JsonNode.Parse(line); } catch (JsonException) { continue; }
                if (node == null) continue;
                if (node["error"]?.GetValue<string>() is string message) throw new SayException(message);
                if (!response.IsSuccessStatusCode) throw new SayException($"Ollama returned HTTP {(int)response.StatusCode}.");
                await onLine(node);
            }
            if (!response.IsSuccessStatusCode) throw new SayException($"Ollama returned HTTP {(int)response.StatusCode}.");
        }
    }

    /// Names of the models currently in memory.
    public static async Task<List<string>> Running()
    {
        if (LocalServer.Base != null) return []; // another server is in use: Ollama isn't asked
        try
        {
            using var cts = new CancellationTokenSource(3000);
            var text = await Http.GetStringAsync(Base + "/api/ps", cts.Token);
            return JsonNode.Parse(text)?["models"]?.AsArray().Select(m => m?["name"]?.GetValue<string>() ?? "").ToList() ?? [];
        }
        catch { return []; }
    }

    /// Frees a model now instead of after its idle time.
    public static async Task Unload(string model)
    {
        if (model.StartsWith(LocalServer.Prefix)) return;
        try { await Post("api/generate", new JsonObject { ["model"] = model, ["keep_alive"] = 0 }, TimeSpan.FromSeconds(10)); } catch { }
    }

    public static Task Pull(string model, Action<double> progress, CancellationToken token = default) =>
        Stream("api/pull", new JsonObject { ["model"] = model }, TimeSpan.FromMinutes(60), line =>
        {
            var total = line["total"]?.GetValue<double>() ?? 0;
            var done = line["completed"]?.GetValue<double>();
            if (total > 10_000_000 && done is double d) progress(d / total);
            return Task.CompletedTask;
        }, token);
}
