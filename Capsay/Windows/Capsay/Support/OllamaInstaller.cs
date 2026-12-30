using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;

namespace Capsay;

/// The AI chat's "Install Ollama" button. Nothing is downloaded until the person presses it. On
/// Windows it fetches Ollama's own installer from Ollama's GitHub releases, checks it against the
/// SHA-256 published there and its "Ollama Inc." signature, and opens it. On Linux, where installing
/// needs an administrator, it opens Ollama's download page.
static class OllamaInstaller
{
    const string Latest = "https://api.github.com/repos/ollama/ollama/releases/latest", Asset = "OllamaSetup.exe", Signer = "Ollama Inc.";
    public const string Page = "https://ollama.com/download";

    /// The chat needed Ollama and it isn't on this computer.
    public static volatile bool Wanted;
    public static bool Offer => (Wanted || Busy) && LocalServer.Base == null;
    public static bool Busy => stop != null;
    /// What is happening, or what went wrong.
    public static string Status { get; private set; } = "";
    /// Raised on the thread that pressed the button.
    public static event Action? Changed;
    public static event Action? Installed;
    static CancellationTokenSource? stop;

    static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Capsay", "Ollama");

    static void Say(string text) { Status = text; Changed?.Invoke(); }

    public static void Cancel() => stop?.Cancel();

    public static async void Start()
    {
        if (Busy) return;
        var mine = stop = new CancellationTokenSource();
        try
        {
#if LINUX
            Process.Start(new ProcessStartInfo("xdg-open", Page + "/linux") { UseShellExecute = false });
            Say("Follow the steps on Ollama's page. Capsay carries on once it's installed.");
            while (!await Answers()) await Task.Delay(3000, mine.Token);
#else
            Say("Finding the newest Ollama...");
            using var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("Capsay");
            string json;
            using (var limit = CancellationTokenSource.CreateLinkedTokenSource(mine.Token)) { limit.CancelAfter(30_000); json = await http.GetStringAsync(Latest, limit.Token); }
            var file = Find(json) ?? throw new SayException("Ollama's download wasn't where it usually is.");
            Directory.CreateDirectory(Folder);
            // Room for the download and for Ollama itself.
            var free = new DriveInfo(Path.GetPathRoot(Folder)!).AvailableFreeSpace;
            if (free < file.Size * 3) throw new SayException($"Ollama needs about {file.Size * 3 / 1_000_000_000 + 1} GB free, and this PC has {free / 1_000_000_000} GB.");
            var path = Path.Combine(Folder, Asset);
            // A checked download from a try that was closed halfway is used again.
            if (!await Matches(path, file, mine.Token))
            {
                try { await Download(http, file, path, percent => Say($"Downloading Ollama: {percent}% of {file.Size / 1e9:0.0} GB"), mine.Token); }
                catch { try { File.Delete(path); } catch { } throw; } // half a file is no use
                Say("Checking the download...");
                if (!await Matches(path, file, mine.Token)) { File.Delete(path); throw new SayException("The download didn't match what Ollama published, so it wasn't opened."); }
            }
            // Held open, so nothing can swap the file between the check and the start.
            using (new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                if (!await Task.Run(() => IsSigned(path))) throw new SayException("The download isn't signed by Ollama, so it wasn't opened.");
                Say("Ollama's installer is open. Press Install there.");
                using var setup = Process.Start(new ProcessStartInfo(path) { UseShellExecute = true }) ?? throw new SayException("Ollama's installer didn't open.");
                await setup.WaitForExitAsync(mine.Token);
            }
            if (OllamaClient.Executable == null) throw new SayException("Ollama wasn't installed. Press Install Ollama to open the installer again.");
            Say("Starting Ollama...");
            if (!await OllamaClient.EnsureRunning()) throw new SayException("Ollama is installed but hasn't started. Open Ollama once, then try again.");
            try { File.Delete(path); } catch { }
#endif
            Wanted = false;
            stop = null;
            Say("");
            Installed?.Invoke();
        }
        catch (Exception e)
        {
            stop = null;
            Log.Error("ollama install: " + e.Message);
            Say(mine.IsCancellationRequested ? "" : e is SayException ? e.Message : $"Couldn't install Ollama: {e.Message.TrimEnd('.')}. You can also get it from ollama.com.");
        }
        finally { mine.Dispose(); }
    }

    /// At startup: an installer left over from an earlier try, once Ollama is there.
    public static void Tidy()
    {
        try { if (OllamaClient.Executable != null && Directory.Exists(Folder)) Directory.Delete(Folder, true); } catch { }
    }

    static async Task<bool> Answers() { try { await OllamaClient.LocalModels(); return true; } catch { return false; } }

    public sealed record Setup(string Url, long Size, string Sha256);

    /// The Windows installer in Ollama's newest release, or null.
    public static Setup? Find(string json)
    {
        using var doc = JsonDocument.Parse(json);
        foreach (var a in doc.RootElement.GetProperty("assets").EnumerateArray())
        {
            if (a.GetProperty("name").GetString() != Asset) continue;
            var digest = a.TryGetProperty("digest", out var d) ? d.GetString() ?? "" : "";
            var url = a.GetProperty("browser_download_url").GetString() ?? "";
            if (digest.StartsWith("sha256:") && url.StartsWith("https://github.com/ollama/ollama/")) return new Setup(url, a.GetProperty("size").GetInt64(), digest["sha256:".Length..]);
        }
        return null;
    }

    public static async Task Download(HttpClient http, Setup file, string path, Action<int> progress, CancellationToken token)
    {
        using var response = await http.GetAsync(file.Url, HttpCompletionOption.ResponseHeadersRead, token);
        response.EnsureSuccessStatusCode();
        await using var from = await response.Content.ReadAsStreamAsync(token);
        await using var to = File.Create(path);
        var buffer = new byte[1 << 20];
        long done = 0;
        int shown = -1;
        while (true)
        {
            // A connection that goes quiet for a minute is given up on.
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
            limit.CancelAfter(60_000);
            int read;
            try { read = await from.ReadAsync(buffer, limit.Token); }
            catch (OperationCanceledException) when (!token.IsCancellationRequested) { throw new SayException("The download stopped. Check the internet connection and try again."); }
            if (read == 0) return;
            await to.WriteAsync(buffer.AsMemory(0, read), token);
            done += read;
            var percent = (int)(done * 100 / Math.Max(1, file.Size));
            if (percent != shown) progress(shown = percent);
        }
    }

    public static async Task<bool> Matches(string path, Setup file, CancellationToken token)
    {
        if (!File.Exists(path) || new FileInfo(path).Length != file.Size) return false;
        await using var stream = File.OpenRead(path);
        return Convert.ToHexString(await SHA256.HashDataAsync(stream, token)).Equals(file.Sha256, StringComparison.OrdinalIgnoreCase);
    }

#if !LINUX
    /// Windows trusts the signature, and it is Ollama's.
    static bool IsSigned(string path)
    {
        var name = Marshal.StringToCoTaskMemUni(path);
        var info = new FileInfoBlock { Size = (uint)Marshal.SizeOf<FileInfoBlock>(), Path = name };
        var block = Marshal.AllocCoTaskMem(Marshal.SizeOf<FileInfoBlock>());
        try
        {
            Marshal.StructureToPtr(info, block, false);
            // No window (2), a file (1), checked and closed in one go (0: no state kept).
            var data = new TrustData { Size = (uint)Marshal.SizeOf<TrustData>(), Ui = 2, Choice = 1, File = block };
            var action = new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE"); // WINTRUST_ACTION_GENERIC_VERIFY_V2
            if (WinVerifyTrust(new IntPtr(-1), ref action, ref data) != 0) return false;
#pragma warning disable SYSLIB0057 // the only built-in way to read who signed a file
            using var certificate = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
#pragma warning restore SYSLIB0057
            return certificate.GetNameInfo(X509NameType.SimpleName, false) == Signer;
        }
        catch (CryptographicException) { return false; }
        finally { Marshal.FreeCoTaskMem(block); Marshal.FreeCoTaskMem(name); }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct FileInfoBlock { public uint Size; public IntPtr Path, Handle, Subject; }

    [StructLayout(LayoutKind.Sequential)]
    struct TrustData
    {
        public uint Size;
        public IntPtr PolicyCallback, SipClient;
        public uint Ui, Revocation, Choice;
        public IntPtr File;
        public uint StateAction;
        public IntPtr StateData, UrlReference;
        public uint ProviderFlags, UiContext;
        public IntPtr SignatureSettings;
    }

    [DllImport("wintrust.dll", ExactSpelling = true)] static extern int WinVerifyTrust(IntPtr window, ref Guid action, ref TrustData data);
#endif
}
