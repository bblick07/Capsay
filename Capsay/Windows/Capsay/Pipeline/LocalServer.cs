using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Capsay;

/// Another AI program with an OpenAI-compatible API (LM Studio, llama.cpp...), used in place of
/// Ollama for Ask AI, commands and tasks. An address outside this computer and home network
/// is allowed, with a warning in Settings, since requests then go over the internet.
static class LocalServer
{
    /// Marks a model name as the server's, so requests for it are sent there.
    public const string Prefix = "server:";

    /// No redirects and no proxy: either could carry a request (and key) somewhere else.
    public static readonly HttpClient Http = new(new HttpClientHandler { AllowAutoRedirect = false, UseProxy = false }) { Timeout = Timeout.InfiniteTimeSpan };

    /// The address cleaned up, else null. A trailing /v1 is fine either way; with no scheme typed,
    /// an internet address gets https.
    public static string? Url(string text)
    {
        text = text.Trim();
        if (text.Length > 0 && !text.Contains("://")) text = (IsLocal("http://" + text) ? "http://" : "https://") + text;
        text = text.TrimEnd('/');
        if (text.EndsWith("/v1")) text = text[..^3];
        if (!Uri.TryCreate(text, UriKind.Absolute, out var url) || url.Scheme is not ("http" or "https") || url.UserInfo.Length > 0) return null;
        return url.Host.Length > 0 ? text : null;
    }

    public const string Warning = "This server isn't on your computer or home network. What you ask, the text and pictures of your screen, and what Capsay remembers are sent over the internet to it.";

    public static bool IsLocal(string address)
    {
        if (!Uri.TryCreate(address, UriKind.Absolute, out var url)) return false;
        var host = url.Host.Trim('[', ']').ToLowerInvariant();
        if (host == "localhost" || host.EndsWith(".local")) return true;
        if (!IPAddress.TryParse(host, out var ip)) return false;
        if (IPAddress.IsLoopback(ip)) return true;
        if (ip.AddressFamily == AddressFamily.InterNetworkV6) return ip.IsIPv6LinkLocal || ip.IsIPv6UniqueLocal;
        var b = ip.GetAddressBytes();
        return b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 169 && b[1] == 254);
    }

    public static string? Base => Url(Settings.Shared.ServerAddress);

    static Exception BadAddress() => new SayException("That AI server address isn't valid.");

    static void Authorize(HttpRequestMessage request)
    {
        var key = Settings.Shared.ServerKey.Trim();
        if (key.Length > 0) request.Headers.TryAddWithoutValidation("Authorization", "Bearer " + key);
    }

    /// The model picked in Settings, else the first the server lists.
    public static async Task<OllamaModel> Model(CancellationToken token = default)
    {
        var address = Base ?? throw BadAddress();
        var name = Settings.Shared.ServerModel.Trim();
        if (name.Length == 0)
        {
            try
            {
                using var cts = CancellationTokenSource.CreateLinkedTokenSource(token);
                cts.CancelAfter(5000);
                using var listing = new HttpRequestMessage(HttpMethod.Get, address + "/v1/models");
                Authorize(listing);
                using var reply = await Http.SendAsync(listing, cts.Token);
                var list = JsonNode.Parse(await reply.Content.ReadAsStringAsync(cts.Token));
                name = list?["data"]?.AsArray().Select(m => m?["id"]?.GetValue<string>() ?? "")
                    .FirstOrDefault(id => id.Length > 0 && !id.EndsWith("cloud") && !id.Contains("embed") && !id.Contains("s1-mini", StringComparison.OrdinalIgnoreCase)) ?? "";
            }
            catch (Exception) when (!token.IsCancellationRequested) { }
            if (name.Length == 0) throw new SayException("Your AI server isn't answering. Start it, or clear its address in Settings.");
        }
        // Some servers (Ollama among them) also pass requests on to hosted models.
        if (IsLocal(address) && name.EndsWith("cloud")) throw OllamaClient.NotLocal(name);
        return new OllamaModel(Prefix + name, 0, Settings.Shared.ServerSees ? ["completion", "vision"] : ["completion"]);
    }

    public static bool Handles(JsonObject body) => body["model"]?.GetValue<string>().StartsWith(Prefix) == true;

    /// Ollama's /api/chat body as an OpenAI chat request.
    public static HttpRequestMessage Request(JsonObject body)
    {
        var address = Base ?? throw BadAddress();
        var messages = new JsonArray();
        foreach (var message in body["messages"]?.AsArray() ?? [])
        {
            var copy = (JsonObject)message!.DeepClone();
            if (copy["images"] is JsonArray images)
            {
                var parts = new JsonArray { new JsonObject { ["type"] = "text", ["text"] = copy["content"]?.GetValue<string>() ?? "" } };
                foreach (var image in images)
                    parts.Add(new JsonObject { ["type"] = "image_url", ["image_url"] = new JsonObject { ["url"] = "data:image/jpeg;base64," + image!.GetValue<string>() } });
                copy.Remove("images");
                copy["content"] = parts;
            }
            messages.Add(copy);
        }
        var result = new JsonObject
        {
            ["model"] = body["model"]!.GetValue<string>()[Prefix.Length..], ["messages"] = messages,
            ["stream"] = body["stream"]?.GetValue<bool>() ?? false,
        };
        if (body["options"]?["num_predict"] is { } limit) result[address.Contains("//api.openai.com") ? "max_completion_tokens" : "max_tokens"] = limit.DeepClone(); // OpenAI refuses the older name
        if (body["options"]?["temperature"] is { } temperature) result["temperature"] = temperature.DeepClone();
        if (body["think"]?.GetValue<bool>() == false && IsLocal(address)) result["chat_template_kwargs"] = new JsonObject { ["enable_thinking"] = false };
        var request = new HttpRequestMessage(HttpMethod.Post, address + "/v1/chat/completions")
        { Content = new StringContent(result.ToJsonString(), System.Text.Encoding.UTF8, "application/json") };
        Authorize(request);
        return request;
    }

    /// A reply or streamed line in Ollama's shape, {"message": {"content": ...}}.
    public static JsonObject? OllamaShape(string json)
    {
        try
        {
            var choice = JsonNode.Parse(json)?["choices"]?.AsArray().FirstOrDefault();
            if ((choice?["message"] ?? choice?["delta"]) is not JsonObject message) return null;
            return new JsonObject { ["message"] = new JsonObject { ["content"] = message["content"]?.GetValue<string>() ?? "" } };
        }
        catch (JsonException) { return null; }
    }

    static Exception NoAnswer() => new SayException("Your AI server isn't answering. Start it, or clear its address in Settings.");

    public static async Task<string> Post(JsonObject body, CancellationToken token)
    {
        using var request = Request(body);
        HttpResponseMessage response;
        try { response = await Http.SendAsync(request, token); }
        catch (HttpRequestException) { throw NoAnswer(); }
        using (response)
            return OllamaShape(await response.Content.ReadAsStringAsync(token))?.ToJsonString()
                ?? throw new SayException($"Your AI server returned HTTP {(int)response.StatusCode}.");
    }

    public static async Task Stream(JsonObject body, Func<JsonNode, Task> onLine, CancellationToken token)
    {
        using var request = Request(body);
        HttpResponseMessage response;
        try { response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token); }
        catch (HttpRequestException) { throw NoAnswer(); }
        using (response)
        {
            if (!response.IsSuccessStatusCode) throw new SayException($"Your AI server returned HTTP {(int)response.StatusCode}.");
            using var reader = new StreamReader(await response.Content.ReadAsStreamAsync(token));
            // Server-sent events: "data: {...}", then "data: [DONE]".
            while (await reader.ReadLineAsync(token) is { } line)
                if (line.StartsWith("data:") && OllamaShape(line[5..].Trim()) is { } shaped) await onLine(shaped);
        }
    }
}
