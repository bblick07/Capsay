using System.Diagnostics;

namespace Capsay;

/// Runs the small command-line tools a Linux desktop already has.
static class Sh
{
    static readonly Dictionary<string, string?> Found = [];

    /// The full path of a tool on PATH, or null.
    public static string? Which(string tool)
    {
        lock (Found)
        {
            if (Found.TryGetValue(tool, out var known)) return known;
            string? hit = null;
            foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "/usr/bin:/bin").Split(':'))
            {
                var path = Path.Combine(dir, tool);
                if (File.Exists(path)) { hit = path; break; }
            }
            return Found[tool] = hit;
        }
    }

    public static bool Has(string tool) => Which(tool) != null;

    public sealed record Result(int Code, string Out, string Error)
    {
        public bool Ok => Code == 0;
    }

    /// Runs a tool and waits for it, at most `timeoutMs`. Never throws.
    public static Result Run(string tool, IEnumerable<string> args, int timeoutMs = 4000, string? input = null, byte[]? inputBytes = null)
    {
        var path = tool.Contains('/') ? tool : Which(tool);
        if (path == null) return new Result(127, "", tool + " isn't installed");
        try
        {
            var start = new ProcessStartInfo(path) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = input != null || inputBytes != null };
            foreach (var a in args) start.ArgumentList.Add(a);
            using var p = Process.Start(start)!;
            if (input != null) { p.StandardInput.Write(input); p.StandardInput.Close(); }
            else if (inputBytes != null) { p.StandardInput.BaseStream.Write(inputBytes); p.StandardInput.Close(); }
            var output = p.StandardOutput.ReadToEndAsync();
            var error = p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(timeoutMs)) { try { p.Kill(true); } catch { } return new Result(124, "", tool + " took too long"); }
            return new Result(p.ExitCode, output.Result, error.Result);
        }
        catch (Exception e) { return new Result(126, "", e.Message); }
    }

    public static Result Run(string tool, params string[] args) => Run(tool, (IEnumerable<string>)args);

    /// Starts a tool and leaves it running.
    public static bool Launch(string tool, params string[] args)
    {
        var path = tool.Contains('/') ? tool : Which(tool);
        if (path == null) return false;
        try
        {
            var start = new ProcessStartInfo(path) { UseShellExecute = false };
            foreach (var a in args) start.ArgumentList.Add(a);
            Process.Start(start)?.Dispose();
            return true;
        }
        catch { return false; }
    }

    /// The session's display server.
    public static bool IsWayland => Environment.GetEnvironmentVariable("XDG_SESSION_TYPE") == "wayland" || Environment.GetEnvironmentVariable("WAYLAND_DISPLAY") is { Length: > 0 };
    public static string Desktop => (Environment.GetEnvironmentVariable("XDG_CURRENT_DESKTOP") ?? "").ToLowerInvariant();
}
