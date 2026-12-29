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

    /// The API's root (".../v1" or the provider's equivalent), else null. With no scheme typed, an
    /// internet address gets https; plain http is refused there, since the key would travel unencrypted.
    public static string? Url(string text)
    {
        text = text.Trim();
        if (text.Length > 0 && !text.Contains("://")) text = (IsLocal("http://" + text) ? "http://" : "https://") + text;
        text = text.TrimEnd('/');
        if (text.EndsWith("/chat/completions")) text = text[..^"/chat/completions".Length];
        if (!Uri.TryCreate(text, UriKind.Absolute, out var url) || url.Scheme is not ("http" or "https")
            || url.UserInfo.Length > 0 || url.Host.Length == 0 || (url.Scheme == "http" && !IsLocal(text))) return null;
        var path = url.AbsolutePath.TrimEnd('/');
        if (url.Host == "generativelanguage.googleapis.com" && path is "" or "/v1" or "/v1beta") path = "/v1beta/openai";
        else if (path.Length == 0 || path.EndsWith("/api")) path += "/v1";
        return url.GetLeftPart(UriPartial.Authority) + path;
    }

    public const string Warning = "This server is online: what you ask is sent over the internet to it. Screen contents (including calendar, reminder, mail and file answers) and memories stay here unless you allow them below.";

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

    public static string Account(string address) => new Uri(address).Authority.ToLowerInvariant();

    static string Key => Base is { } address ? ServerKey.Get(Account(address)) : "";

    static bool Remote => Base is { } address && !IsLocal(address);
    public static bool SharesScreen => !Remote || Settings.Shared.ServerShareScreen;
    public static bool SharesMemory => !Remote || Settings.Shared.ServerShareMemory;
    public static bool HidesScreen(string model) => model.StartsWith(Prefix) && !SharesScreen;

    public const string ScreenRefused = "Your online AI server isn't allowed to see the screen, which this needs. Allow it in Settings under Ask AI, or clear the server's address.";

    /// Answers read off a page, and task results, came from the screen: left out when it's private.
    public static List<ChatMessage> Shareable(List<ChatMessage> history, string model) =>
        HidesScreen(model) ? history.Where(m => !m.FromPage && m.Role != ChatMessage.Roles.Action).ToList() : history;

    /// Takes every remembered fact out of outgoing text.
    public static string Scrub(string text, IEnumerable<string> facts)
    {
        text = string.Join("\n", text.Split('\n').Where(l => !l.StartsWith("The user asked you to remember: ") && !l.StartsWith("Known about me: ")));
        foreach (var fact in facts.Where(f => f.Length > 2)) text = text.Replace(fact, "[private]", StringComparison.OrdinalIgnoreCase);
        return text;
    }

    static void Authorize(HttpRequestMessage request)
    {
        var key = Key;
        if (key.Length > 0) request.Headers.TryAddWithoutValidation("Authorization", "Bearer " + key);
    }
    /// The model picked in Settings, else the first the server lists.
    public static async Task<OllamaModel> Model(CancellationToken token = default)
    {
        var address = Base ?? throw BadAddress();
        var name = Settings.Shared.ServerModel.Trim();
        if (name.Length == 0)
        {
            // An online service lists hundreds of models at different prices: never pick one for the user.
            if (!IsLocal(address)) throw new SayException("Enter a model name for your online AI server in Settings.");
            int status; string said;
            try
            {
                using var cts = CancellationTokenSource.CreateLinkedTokenSource(token);
                cts.CancelAfter(5000);
                using var listing = new HttpRequestMessage(HttpMethod.Get, address + "/models");
                Authorize(listing);
                using var reply = await Http.SendAsync(listing, cts.Token);
                (status, said) = ((int)reply.StatusCode, await reply.Content.ReadAsStringAsync(cts.Token));
            }
            catch (Exception) when (!token.IsCancellationRequested) { throw new SayException("Your AI server isn't answering. Start it, or clear its address in Settings."); }
            if (status != 200) throw new SayException(Explain(status, said, Key));
            List<string> ids = [];
            try { ids = JsonNode.Parse(said)?["data"]?.AsArray().Select(m => m?["id"]?.GetValue<string>() ?? "").ToList() ?? []; } catch (Exception) { }
            name = Only(ids);
        }
        // Some servers (Ollama among them) also pass requests on to hosted models.
        if (IsLocal(address) && name.EndsWith("cloud")) throw OllamaClient.NotLocal(name);
        return new OllamaModel(Prefix + name, 0, Settings.Shared.ServerSees ? ["completion", "vision"] : ["completion"]);
    }

    /// The one chat model a local server lists. With several, the user picks: the first could be any of them.
    public static string Only(IEnumerable<string> ids)
    {
        string[] others = ["embed", "s1-mini", "whisper", "rerank"];
        var chat = ids.Where(id => id.Length > 0 && !id.EndsWith("cloud", StringComparison.OrdinalIgnoreCase)
            && !others.Any(o => id.Contains(o, StringComparison.OrdinalIgnoreCase))).ToList();
        if (chat.Count == 0) throw new SayException("Your AI server lists no chat models. Load one there, or enter a model name in Settings.");
        if (chat.Count > 1) throw new SayException($"Your AI server has {chat.Count} models. Enter the one to use in Settings, for example {chat[0]}.");
        return chat[0];
    }

    public static bool Handles(JsonObject body) => body["model"]?.GetValue<string>().StartsWith(Prefix) == true;

    /// Ollama's /api/chat body as an OpenAI chat request.
    public static HttpRequestMessage Request(JsonObject body)
    {
        var address = Base ?? throw BadAddress();
        var pictures = SharesScreen && Settings.Shared.ServerSees;
        var facts = SharesMemory ? null : MemoryStore.Facts();
        var messages = new JsonArray();
        foreach (var message in body["messages"]?.AsArray() ?? [])
        {
            var text = message!["content"]?.GetValue<string>() ?? "";
            if (facts != null) text = Scrub(text, facts);
            var copy = new JsonObject { ["role"] = message["role"]?.GetValue<string>() ?? "user", ["content"] = text };
            if (pictures && message["images"] is JsonArray { Count: > 0 } images)
            {
                var parts = new JsonArray { new JsonObject { ["type"] = "text", ["text"] = text } };
                foreach (var image in images)
                    parts.Add(new JsonObject { ["type"] = "image_url", ["image_url"] = new JsonObject { ["url"] = "data:image/jpeg;base64," + image!.GetValue<string>() } });
                copy["content"] = parts;
            }
            messages.Add(copy);
        }
        var result = new JsonObject
        {
            ["model"] = body["model"]!.GetValue<string>()[Prefix.Length..], ["messages"] = messages,
            ["stream"] = body["stream"]?.GetValue<bool>() ?? false,
        };
        if (body["options"]?["num_predict"] is { } limit) result["max_tokens"] = limit.DeepClone();
        if (body["options"]?["temperature"] is { } temperature) result["temperature"] = temperature.DeepClone();
        if (IsLocal(address)) result["chat_template_kwargs"] = new JsonObject { ["enable_thinking"] = false };
        var request = new HttpRequestMessage(HttpMethod.Post, address + "/chat/completions")
        { Content = new StringContent(result.ToJsonString(), System.Text.Encoding.UTF8, "application/json") };
        Authorize(request);
        return request;
    }

    /// One reply as it arrives, whole or in pieces: notices errors, and joins what is spread over lines.
    public sealed class Reply(string key)
    {
        bool thought, answered;
        readonly SortedDictionary<int, (string Name, string Arguments)> calls = [];

        /// The text in this piece, in Ollama's shape.
        public JsonObject? Take(string json)
        {
            JsonObject? node;
            try { node = JsonNode.Parse(json) as JsonObject; } catch (JsonException) { return null; }
            if (node?["error"] is { } error)
            {
                var said = Text((error as JsonObject)?["message"]) ?? Text(error) ?? "";
                if (key.Length > 0) said = said.Replace(key, "[key]");
                throw new SayException("Your AI server stopped with an error." + (said.Length == 0 ? "" : " " + (said.Length > 200 ? said[..200] : said)));
            }
            var choice = (node?["choices"] as JsonArray)?.FirstOrDefault() as JsonObject;
            if ((choice?["message"] ?? choice?["delta"]) is not JsonObject message) return null;
            if (!string.IsNullOrWhiteSpace(Text(message["content"]))) answered = true;
            if (Text(message["reasoning_content"]) is { Length: > 0 } || Text(message["reasoning"]) is { Length: > 0 }) thought = true;
            var i = 0;
            foreach (var call in message["tool_calls"] as JsonArray ?? [])
            {
                var index = call?["index"] is JsonValue v && v.TryGetValue<int>(out var n) ? n : i;
                var joined = calls.GetValueOrDefault(index, ("", ""));
                calls[index] = (joined.Item1 + Text(call?["function"]?["name"]), joined.Item2 + Text(call?["function"]?["arguments"]));
                i++;
            }
            return OllamaShape(json);
        }

        /// The tool calls in Ollama's shape once the reply is over, or what to say if there was no answer.
        public JsonArray Finish()
        {
            var whole = new JsonArray();
            foreach (var (name, arguments) in calls.Values)
            {
                // Arguments arrive as JSON text; a call cut off halfway doesn't parse and must not run.
                JsonObject? parsed = null;
                try { parsed = JsonNode.Parse(arguments.Length == 0 ? "{}" : arguments) as JsonObject; } catch (JsonException) { }
                if (name.Length == 0 || parsed == null) throw new SayException("Your AI server's reply was cut off. Try again.");
                whole.Add(new JsonObject { ["function"] = new JsonObject { ["name"] = name, ["arguments"] = parsed } });
            }
            if (thought && !answered && whole.Count == 0)
                throw new SayException("Your AI model used up its reply thinking and never answered. Turn off thinking on your server, or pick another model.");
            return whole;
        }

        static string? Text(JsonNode? node) => node is JsonValue v && v.TryGetValue<string>(out var text) ? text : null;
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

    /// The body with whatever the server's refusal names changed or dropped, else null.
    public static JsonObject? Adjusted(JsonObject body, string refusal)
    {
        var result = (JsonObject)body.DeepClone();
        bool Named(string name) => result.ContainsKey(name) && refusal.Contains(name);
        void Rename(string from, string to) { var v = result[from]!.DeepClone(); result.Remove(from); result[to] = v; }
        if (Named("max_tokens")) Rename("max_tokens", "max_completion_tokens");
        else if (Named("max_completion_tokens")) Rename("max_completion_tokens", "max_tokens");
        else if (Named("temperature")) result.Remove("temperature");
        else if (Named("chat_template_kwargs")) result.Remove("chat_template_kwargs");
        else return null;
        return result;
    }

    /// What to tell the user about a failed request. The server's own words can echo the key, so
    /// they are left out for a refused key and blanked otherwise.
    public static string Explain(int status, string body, string key)
    {
        if (status is 401 or 403) return $"Your AI server refused the API key (HTTP {status}). Check it in Settings.";
        if (status == 404) return "Your AI server didn't find that model or address (HTTP 404). Check both in Settings.";
        if (status == 429) return "Your AI server says too many requests, or no credit left (HTTP 429). Wait, or check your account.";
        if (status >= 500) return $"Your AI server had a problem (HTTP {status}). Try again shortly.";
        var said = "";
        try
        {
            var node = JsonNode.Parse(body);
            if (node is JsonArray { Count: > 0 } list) node = list[0]; // Gemini wraps errors in a list
            said = node?["error"]?["message"]?.GetValue<string>() ?? "";
        }
        catch (Exception) { }
        if (key.Length > 0) said = said.Replace(key, "[key]");
        return $"Your AI server returned HTTP {status}." + (said.Length == 0 ? "" : " " + (said.Length > 200 ? said[..200] : said));
    }

    /// Sends a request, retrying once per parameter the server refuses.
    static async Task<HttpResponseMessage> Open(JsonObject body, CancellationToken token)
    {
        using var first = Request(body);
        var address = first.RequestUri!;
        var sent = JsonNode.Parse(await first.Content!.ReadAsStringAsync(token))!.AsObject();
        for (var attempt = 0; ; attempt++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, address)
            { Content = new StringContent(sent.ToJsonString(), System.Text.Encoding.UTF8, "application/json") };
            Authorize(request);
            HttpResponseMessage response;
            try { response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token); }
            catch (HttpRequestException) { throw new SayException("Couldn't reach your AI server. Check the address and your connection."); }
            if (response.IsSuccessStatusCode) return response;
            using (response)
            {
                var said = await response.Content.ReadAsStringAsync(token);
                var status = (int)response.StatusCode;
                if (status is 400 or 422 && attempt < 3 && Adjusted(sent, said) is { } next) { sent = next; continue; }
                throw new SayException(Explain(status, said, Key));
            }
        }
    }

    public static async Task<string> Post(JsonObject body, CancellationToken token)
    {
        using var response = await Open(body, token);
        var whole = new Reply(Key);
        var shaped = whole.Take(await response.Content.ReadAsStringAsync(token)) ?? throw new SayException("Your AI server sent a reply Capsay can't read.");
        if (whole.Finish() is { Count: > 0 } calls) shaped["message"]!["tool_calls"] = calls;
        return shaped.ToJsonString();
    }

    public static async Task Stream(JsonObject body, Func<JsonNode, Task> onLine, CancellationToken token)
    {
        using var response = await Open(body, token);
        using var reader = new StreamReader(await response.Content.ReadAsStreamAsync(token));
        var whole = new Reply(Key);
        // Server-sent events: "data: {...}", then "data: [DONE]".
        while (await reader.ReadLineAsync(token) is { } line)
            if (line.StartsWith("data:") && whole.Take(line[5..].Trim()) is { } shaped) await onLine(shaped);
        if (whole.Finish() is { Count: > 0 } calls) await onLine(new JsonObject { ["message"] = new JsonObject { ["content"] = "", ["tool_calls"] = calls } });
    }

    /// A tiny text-only request: no screen, no memories.
    public static async Task<(bool Passed, string Message)> Test()
    {
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        try
        {
            var model = await Model(cts.Token);
            var body = new JsonObject
            {
                ["model"] = model.Name, ["options"] = new JsonObject { ["num_predict"] = 64 },
                ["messages"] = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = "Reply with OK." }),
            };
            var watch = System.Diagnostics.Stopwatch.StartNew();
            using var response = await Open(body, cts.Token);
            if (OllamaShape(await response.Content.ReadAsStringAsync(cts.Token)) == null) return (false, "That address answered, but not like an OpenAI-compatible server.");
            return (true, $"Connected to {model.Name[Prefix.Length..]} in {watch.ElapsedMilliseconds} ms.");
        }
        catch (OperationCanceledException) { return (false, "Your AI server took too long to answer."); }
        catch (Exception e) { return (false, e.Message); }
    }
}
