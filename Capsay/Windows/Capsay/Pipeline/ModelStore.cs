using System.Net.Http;
using System.Security.Cryptography;

namespace Capsay;

/// One file of a model, pinned to a revision so its bytes can never change under us.
sealed record ModelFile(string Repo, string Revision, string File, long Size, string? Sha256)
{
    public string Url => $"https://huggingface.co/{Repo}/resolve/{Revision}/{File}";
    public string Local => Path.Combine(Paths.Models, Repo.Replace('/', '_'), File);
}

/// Downloads weights once into %LOCALAPPDATA%\Capsay\Models; everything after that is offline.
static class ModelStore
{
    public static readonly ModelFile S1Mini = new("superwhisper/s1-mini-GGUF", "34add00a48a2e5d24e5a4ee5405a99620a3a240c",
        "s1-mini-q4_k_m.gguf", 484_219_808, "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634");
    public static readonly ModelFile Qwen08 = new("unsloth/Qwen3.5-0.8B-GGUF", "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0",
        "Qwen3.5-0.8B-Q4_K_M.gguf", 532_517_120, "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517");

    const string ParakeetRepo = "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8", ParakeetRev = "ed5d745623472f97cfc2e6c2916ee248798fc5a8";
    public static readonly ModelFile[] Parakeet =
    [
        new(ParakeetRepo, ParakeetRev, "encoder.int8.onnx", 652_282_294, "1afbe69c1ffdabee94755f42e4daf1d93549131a3da11356bda84fcef0f2c479"),
        new(ParakeetRepo, ParakeetRev, "decoder.int8.onnx", 11_845_274, "0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5"),
        new(ParakeetRepo, ParakeetRev, "joiner.int8.onnx", 6_355_277, "cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98"),
        new(ParakeetRepo, ParakeetRev, "tokens.txt", 93_939, null),
    ];

    const string BaseRepo = "csukuangfj/sherpa-onnx-whisper-base.en", BaseRev = "59eea950fc76df2453efb57e6c0fd334548e8ffe";
    public static readonly ModelFile[] WhisperBase =
    [
        new(BaseRepo, BaseRev, "base.en-encoder.int8.onnx", 29_120_534, "ef6b936f4c9b1d90a3b68634b60c4ed8576b26172b33c2535ec0e933c9edb823"),
        new(BaseRepo, BaseRev, "base.en-decoder.int8.onnx", 130_669_978, "f7162ad6db2dbef16cfaeaa7f945b9d7dd9c1b8d472f6aca82f2273d185e4d41"),
        new(BaseRepo, BaseRev, "base.en-tokens.txt", 835_554, null),
    ];

    const string SmallRepo = "csukuangfj/sherpa-onnx-whisper-small.en", SmallRev = "d9533f69affd85061aee349af7fea5cb2996dbbe";
    public static readonly ModelFile[] WhisperSmall =
    [
        new(SmallRepo, SmallRev, "small.en-encoder.int8.onnx", 112_442_483, "8bdac288f369aa94ee2194059238c465ed82ea9d47ee8fa4a8c0a891873e462f"),
        new(SmallRepo, SmallRev, "small.en-decoder.int8.onnx", 262_223_042, "710ccf890e10f3faa15f51ec346081a2723c9f3adb6e4da81c6573a5a6f877fb"),
        new(SmallRepo, SmallRev, "small.en-tokens.txt", 835_554, null),
    ];

    static readonly HttpClient Http = new(new SocketsHttpHandler { AutomaticDecompression = System.Net.DecompressionMethods.None })
    {
        Timeout = Timeout.InfiniteTimeSpan,
        DefaultRequestHeaders = { { "User-Agent", "Capsay" } },
    };

    /// Downloads whatever is missing of a set of files, reporting progress over all of them.
    public static async Task<string[]> Ensure(ModelFile[] files, Action<double> progress, CancellationToken token = default)
    {
        long total = files.Sum(f => f.Size), done = 0;
        var paths = new List<string>();
        foreach (var file in files)
        {
            var before = done;
            paths.Add(await Ensure(file, f => progress((before + f * file.Size) / total), token));
            done += file.Size;
        }
        return [.. paths];
    }

    public static async Task<string> Ensure(ModelFile model, Action<double> progress, CancellationToken token = default)
    {
        var info = new FileInfo(model.Local);
        if (info.Exists && info.Length == model.Size) return model.Local;
        Directory.CreateDirectory(Path.GetDirectoryName(model.Local)!);
        var part = model.Local + ".part";
        await Download(model.Url, part, model.File, progress, token);
        if (new FileInfo(part).Length != model.Size || (model.Sha256 != null && await Sha256(part, token) != model.Sha256))
        {
            File.Delete(part);
            throw new SayException($"{model.File} did not match its expected checksum and was discarded.");
        }
        File.Move(part, model.Local, overwrite: true);
        return model.Local;
    }

    static async Task Download(string url, string destination, string name, Action<double> progress, CancellationToken token)
    {
        using var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token);
        if (!response.IsSuccessStatusCode) throw new SayException($"Downloading {name} failed (HTTP {(int)response.StatusCode}).");
        var length = response.Content.Headers.ContentLength ?? 0;
        await using var input = await response.Content.ReadAsStreamAsync(token);
        await using var output = File.Create(destination);
        var buffer = new byte[1 << 20];
        long written = 0;
        var lastReport = DateTime.MinValue;
        int read;
        while ((read = await input.ReadAsync(buffer, token)) > 0)
        {
            await output.WriteAsync(buffer.AsMemory(0, read), token);
            written += read;
            if (length > 0 && DateTime.UtcNow - lastReport > TimeSpan.FromMilliseconds(200))
            {
                lastReport = DateTime.UtcNow;
                progress((double)written / length);
            }
        }
        progress(1);
    }

    static async Task<string> Sha256(string path, CancellationToken token)
    {
        await using var stream = File.OpenRead(path);
        var hash = await SHA256.HashDataAsync(stream, token);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }
}
