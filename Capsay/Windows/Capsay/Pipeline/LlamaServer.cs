using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Capsay;

/// llama.cpp's server, shipped with Capsay, running one GGUF model on 127.0.0.1 only.
/// It is tied to Capsay with a job object, so it can never outlive it.
sealed class LlamaServer : IDisposable
{
#if LINUX
    static string Executable => Path.Combine(Paths.AppDir, "llama", "llama-server");
#else
    static string Executable => Path.Combine(Paths.AppDir, "llama", "llama-server.exe");
#endif

    readonly Process process;
    readonly HttpClient http;
    readonly string baseUrl;

    LlamaServer(Process process, int port)
    {
        this.process = process;
        baseUrl = $"http://127.0.0.1:{port}";
        http = new HttpClient { Timeout = TimeSpan.FromSeconds(60) };
    }

    public static async Task<LlamaServer> Start(string model, CancellationToken token)
    {
        if (!File.Exists(Executable)) throw new SayException($"{Path.GetFileName(Executable)} is missing from the Capsay folder. Reinstall Capsay.");
        if (!HasCppRuntime) throw new SayException("Cleanup needs Microsoft's Visual C++ runtime. Run vc_redist.x64.exe from the Capsay folder (or get it from aka.ms/vs/17/release/vc_redist.x64.exe), then restart Capsay.");
        // The GPU first; plain CPU if this PC has no working Vulkan driver.
        foreach (var gpu in new[] { true, false })
        {
            var port = FreePort();
            var start = new ProcessStartInfo(Executable)
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
                WorkingDirectory = Path.GetDirectoryName(Executable)!,
            };
#if LINUX
            start.Environment["LD_LIBRARY_PATH"] = Path.GetDirectoryName(Executable)!; // its own libraries, next to it
#endif
            foreach (var arg in new[] { "-m", model, "--host", "127.0.0.1", "--port", port.ToString(), "-c", "2048", "-np", "1",
                         "-ngl", gpu ? "99" : "0", "--no-webui", "--log-disable" })
                start.ArgumentList.Add(arg);
            if (!gpu) { start.ArgumentList.Add("--device"); start.ArgumentList.Add("none"); }
            var process = Process.Start(start) ?? throw new SayException("The cleanup model couldn't start.");
            Job.Add(process);
            process.OutputDataReceived += (_, _) => { };
            process.ErrorDataReceived += (_, _) => { };
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            var server = new LlamaServer(process, port);
            if (await server.WaitUntilHealthy(token)) return server;
            server.Dispose();
            Log.Error($"llama-server did not start (gpu: {gpu})");
        }
        throw new SayException("The cleanup model couldn't start on this PC.");
    }

    async Task<bool> WaitUntilHealthy(CancellationToken token)
    {
        for (int i = 0; i < 240; i++)
        {
            token.ThrowIfCancellationRequested();
            if (process.HasExited) return false;
            try
            {
                using var response = await http.GetAsync(baseUrl + "/health", token);
                if (response.StatusCode == HttpStatusCode.OK) return true;
            }
            catch (HttpRequestException) { }
            await Task.Delay(250, token);
        }
        return false;
    }

    /// Greedy completion of `prefix + body + suffix`. Special tokens in the prompt are parsed.
    public async Task<string> Complete(string prefix, string body, string suffix, int maxTokens, CancellationToken token = default)
    {
        var request = new JsonObject
        {
            ["prompt"] = prefix + body + suffix,
            ["n_predict"] = maxTokens,
            ["temperature"] = 0,
            ["top_k"] = 1,
            ["cache_prompt"] = true,
            ["stop"] = new JsonArray("<|im_end|>", "<|endoftext|>"),
        };
        using var content = new StringContent(request.ToJsonString(), Encoding.UTF8, "application/json");
        using var response = await http.PostAsync(baseUrl + "/completion", content, token);
        var text = await response.Content.ReadAsStringAsync(token);
        if (!response.IsSuccessStatusCode) throw new SayException($"The cleanup model returned HTTP {(int)response.StatusCode}.");
        return JsonNode.Parse(text)?["content"]?.GetValue<string>() ?? "";
    }

    /// llama.cpp is built with Visual C++; most PCs already have its runtime from games or Office.
    public static bool HasCppRuntime
    {
        get
        {
#if LINUX
            return true;
#else
            var system = Environment.GetFolderPath(Environment.SpecialFolder.System);
            return new[] { "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll" }
                .All(f => File.Exists(Path.Combine(system, f)) || File.Exists(Path.Combine(Path.GetDirectoryName(Executable)!, f)));
#endif
        }
    }

    static int FreePort()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }

    public void Dispose()
    {
        try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch { }
        process.Dispose();
        http.Dispose();
    }
}

#if LINUX
/// Closes every child process when Capsay exits. Each child also watches Capsay and stops if it vanishes.
static class Job
{
    static readonly List<Process> Children = [];

    static Job() => AppDomain.CurrentDomain.ProcessExit += (_, _) => { lock (Children) foreach (var p in Children) try { if (!p.HasExited) p.Kill(true); } catch { } };

    public static void Add(Process process)
    {
        lock (Children) Children.Add(process);
        // A watcher, so a crash (where ProcessExit never runs) doesn't leave the model running.
        Sh.Launch("sh", "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 2; done; kill \"$2\" 2>/dev/null", "sh", Environment.ProcessId.ToString(), process.Id.ToString());
    }
}
#else
/// A Windows job object that closes every child process when Capsay exits, even if it crashes.
static class Job
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr attributes, string? name);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr job, int infoClass, ref ExtendedLimits info, int length);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

    [StructLayout(LayoutKind.Sequential)]
    struct BasicLimits { public long PerProcessUserTimeLimit, PerJobUserTimeLimit; public uint LimitFlags; public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass, SchedulingClass; }
    [StructLayout(LayoutKind.Sequential)]
    struct IoCounters { public ulong a, b, c, d, e, f; }
    [StructLayout(LayoutKind.Sequential)]
    struct ExtendedLimits { public BasicLimits Basic; public IoCounters Io; public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed; }

    static readonly Lazy<IntPtr> Handle = new(() =>
    {
        var job = CreateJobObject(IntPtr.Zero, null);
        var info = new ExtendedLimits { Basic = new BasicLimits { LimitFlags = 0x2000 } }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        SetInformationJobObject(job, 9, ref info, Marshal.SizeOf<ExtendedLimits>());
        return job;
    });

    public static void Add(Process process)
    {
        try { AssignProcessToJobObject(Handle.Value, process.Handle); } catch { }
    }
}
#endif
