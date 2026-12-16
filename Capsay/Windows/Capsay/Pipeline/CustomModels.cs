using System.Diagnostics;
using System.Text;

namespace Capsay;

/// Model files the user points Capsay at in Settings > Models, in place of the ones it downloads.
/// Every path is optional: an empty one means Capsay's own download.
static class CustomModels
{
    /// The name an imported AI model gets in Ollama.
    public const string ImportedName = "capsay-custom";

    // Speech

    public sealed record SpeechFiles(bool Parakeet, string Encoder, string Decoder, string? Joiner, string Tokens);

    /// Finds the ONNX files of a sherpa-onnx speech model in a folder. A joiner means
    /// Parakeet (a transducer); without one it is Whisper. 8-bit files are preferred.
    public static SpeechFiles Speech(string folder)
    {
        folder = Clean(folder);
        if (File.Exists(folder)) folder = Path.GetDirectoryName(folder)!;
        if (!Directory.Exists(folder)) throw new SayException($"The speech model folder doesn't exist: {folder}");
        var files = Directory.GetFiles(folder);
        string? Pick(string part, string extension)
        {
            var matches = files.Where(f => Path.GetFileName(f).Contains(part, StringComparison.OrdinalIgnoreCase)
                && f.EndsWith(extension, StringComparison.OrdinalIgnoreCase)).ToList();
            return matches.FirstOrDefault(f => f.Contains("int8", StringComparison.OrdinalIgnoreCase)) ?? matches.FirstOrDefault();
        }
        var encoder = Pick("encoder", ".onnx");
        var decoder = Pick("decoder", ".onnx");
        var joiner = Pick("joiner", ".onnx");
        var tokens = Pick("tokens", ".txt");
        var missing = new List<string>();
        if (encoder == null) missing.Add("an encoder .onnx");
        if (decoder == null) missing.Add("a decoder .onnx");
        if (tokens == null) missing.Add("a tokens .txt");
        if (missing.Count > 0)
            throw new SayException($"The speech model folder needs {string.Join(", ", missing)} file. It should hold a sherpa-onnx Parakeet or Whisper model: {folder}");
        return new SpeechFiles(joiner != null, encoder!, decoder!, joiner, tokens!);
    }

    // GGUF files (cleanup, AI, vision)

    /// Checks that a path names a real GGUF file and returns it without quotes.
    public static string Gguf(string path, string what)
    {
        path = Clean(path);
        if (!File.Exists(path)) throw new SayException($"The {what} file doesn't exist: {path}");
        using (var stream = File.OpenRead(path))
        {
            var magic = new byte[4];
            if (stream.Read(magic, 0, 4) != 4 || !magic.AsSpan().SequenceEqual("GGUF"u8))
                throw new SayException($"The {what} file isn't a GGUF model: {path}");
        }
        return path;
    }

    // AI model (Ask AI, PC Control, screen tasks)

    /// True when the AI model setting is a file to import rather than an Ollama name.
    static bool IsFile(string value) => value.EndsWith(".gguf", StringComparison.OrdinalIgnoreCase) || value.Contains('\\') || value.Contains('/');

    /// The Ollama name to use for every AI request, or null for Capsay's own choice.
    public static string? AiName
    {
        get
        {
            var value = Clean(Settings.Shared.AiModelPath);
            if (value.Length == 0) return null;
            return IsFile(value) ? ImportedName : value;
        }
    }

    static readonly SemaphoreSlim ImportGate = new(1, 1);

    /// Imports the AI model file into Ollama if it changed since the last import. Does nothing
    /// when the setting is empty or names a model already in Ollama.
    public static async Task Prepare(CancellationToken token)
    {
        var value = Clean(Settings.Shared.AiModelPath);
        if (value.Length == 0 || !IsFile(value)) return;
        var model = Gguf(value, "AI model");
        var visionSetting = Clean(Settings.Shared.VisionModelPath);
        var vision = visionSetting.Length > 0 ? Gguf(visionSetting, "vision") : null;

        await ImportGate.WaitAsync(token);
        try
        {
            var stamp = Stamp(model) + "|" + (vision != null ? Stamp(vision) : "");
            var stampFile = Path.Combine(Paths.Local, "custom-model.stamp");
            var installed = (await OllamaClient.LocalModels(token)).Any(m => m.Name.Split(':')[0] == ImportedName);
            if (installed && File.Exists(stampFile) && File.ReadAllText(stampFile) == stamp) return;

            var ollama = OllamaClient.Executable ?? throw new SayException("Using your own AI model file needs Ollama. Install it from ollama.com.");
            // Ollama reads the chat template from the GGUF itself. A second FROM adds the vision projector.
            var recipe = new StringBuilder($"FROM \"{model}\"\n");
            if (vision != null) recipe.Append($"FROM \"{vision}\"\n");
            var modelfile = Path.Combine(Paths.Local, "custom-model.Modelfile");
            File.WriteAllText(modelfile, recipe.ToString());
            Log.Info("importing AI model into Ollama: " + Path.GetFileName(model) + (vision != null ? " + " + Path.GetFileName(vision) : ""));

            var start = new ProcessStartInfo(ollama)
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
            };
            foreach (var arg in new[] { "create", ImportedName, "-f", modelfile }) start.ArgumentList.Add(arg);
            using var process = Process.Start(start) ?? throw new SayException("Couldn't run Ollama to import your AI model.");
            var errors = process.StandardError.ReadToEndAsync(token);
            _ = process.StandardOutput.ReadToEndAsync(token);
            using (token.Register(() => { try { process.Kill(true); } catch { } }))
                await process.WaitForExitAsync(token);
            if (process.ExitCode != 0)
            {
                var why = (await errors).Trim().Split('\n').LastOrDefault()?.Trim();
                throw new SayException("Ollama couldn't import your AI model" + (string.IsNullOrEmpty(why) ? "." : ": " + why));
            }
            File.WriteAllText(stampFile, stamp);
        }
        finally { ImportGate.Release(); }
    }

    static string Stamp(string path)
    {
        var info = new FileInfo(path);
        return $"{info.FullName}|{info.Length}|{info.LastWriteTimeUtc.Ticks}";
    }

    /// Paths pasted from Explorer's "Copy as path" come wrapped in quotes.
    public static string Clean(string path) => path.Trim().Trim('"').Trim();
}
