using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Capsay;

/// An element in the accessibility tree, as the helper numbered it.
sealed record AutomationElement(int Id);

/// Talks to capsay-atspi.py, which reads the accessibility tree (AT-SPI) for Capsay. One request
/// at a time; a request that hangs (a frozen app) restarts the helper rather than Capsay.
static class AtSpi
{
    static readonly object Gate = new();
    static Process? helper;
    static int nextId;
    static string? problem;

    public static string Script => Path.Combine(Paths.AppDir, "helper", "capsay-atspi.py");

    /// Why the tree can't be read, or null when it can.
    public static string? Problem { get { Ensure(); return problem; } }

    static bool Ensure()
    {
        if (helper is { HasExited: false }) return true;
        if (!File.Exists(Script)) { problem = "The accessibility helper is missing from the Capsay folder. Reinstall Capsay."; return false; }
        try
        {
            var start = new ProcessStartInfo("python3") { UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
            start.ArgumentList.Add("-I");
            start.ArgumentList.Add(Script);
            var p = Process.Start(start)!;
            p.ErrorDataReceived += (_, e) => { if (e.Data is { Length: > 0 } line) Log.Error("atspi: " + line); };
            p.BeginErrorReadLine();
            var first = ReadLine(p, 6000);
            if (first == null || !first.Contains("ready"))
            {
                try { p.Kill(); } catch { }
                problem = "Capsay can't read apps' controls. Run install.sh again (it installs python3-gi and the AT-SPI bindings).";
                return false;
            }
            helper = p;
            problem = null;
            return true;
        }
        catch (Exception e)
        {
            problem = "Capsay can't read apps' controls: " + e.Message;
            return false;
        }
    }

    static string? ReadLine(Process p, int timeoutMs)
    {
        var read = p.StandardOutput.ReadLineAsync();
        return read.Wait(timeoutMs) ? read.Result : null;
    }

    /// One request; null when it failed or took longer than `timeoutMs`.
    public static JsonNode? Call(string method, object? args = null, int timeoutMs = 6000)
    {
        lock (Gate)
        {
            if (!Ensure()) return null;
            var id = ++nextId;
            var request = new JsonObject { ["id"] = id, ["m"] = method, ["a"] = args == null ? new JsonObject() : JsonSerializer.SerializeToNode(args) };
            try
            {
                helper!.StandardInput.WriteLine(request.ToJsonString());
                helper.StandardInput.Flush();
                while (true)
                {
                    var line = ReadLine(helper, timeoutMs);
                    if (line == null) { Restart($"{method} took too long"); return null; }
                    var reply = JsonNode.Parse(line);
                    if (reply?["id"]?.GetValue<int>() != id) continue; // an answer to a request that timed out
                    if (reply["e"] is { } error) { if (error.ToString() != "gone") Log.Error($"atspi {method}: {error}"); return null; }
                    return reply["r"];
                }
            }
            catch (Exception e) { Restart(e.Message); return null; }
        }
    }

    static void Restart(string why)
    {
        Log.Error("atspi helper restarted: " + why);
        try { helper?.Kill(); } catch { }
        helper = null;
    }

    public sealed record App(uint Pid, string Title, string Name, Native.RECT Frame, int Id);

    static Native.RECT Box(JsonNode? b) => b is JsonArray a && a.Count == 4
        ? new Native.RECT { Left = (int)a[0]!, Top = (int)a[1]!, Right = (int)a[0]! + (int)a[2]!, Bottom = (int)a[1]! + (int)a[3]! }
        : default;

    public static System.Windows.Rect Rect(JsonNode? b) => b is JsonArray a && a.Count == 4
        ? new System.Windows.Rect((double)a[0]!, (double)a[1]!, (double)a[2]!, (double)a[3]!)
        : System.Windows.Rect.Empty;

    static App? AppFrom(JsonNode? n) => n == null ? null
        : new App((uint)(int)n["pid"]!, (string?)n["title"] ?? "", (string?)n["app"] ?? "", Box(n["box"]), (int)n["id"]!);

    /// The window in front, as AT-SPI sees it (any app with accessibility, on X11 or Wayland).
    public static App? ActiveApp() => AppFrom(Call("active", timeoutMs: 1500));

    /// The accessibility frame of a window: the app's process and, when known, its title.
    public static App? Frame(uint pid, string title) => AppFrom(Call("frame", new { pid, title }, 2000));
}
