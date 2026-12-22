using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace Capsay;

/// Things said on their own while dictating, and which model fits this computer.
static class VoiceShortcuts
{
    /// "Scratch that": take back what was just pasted.
    public static bool IsScratch(string heard) =>
        Regex.IsMatch(heard, @"(?i)^\W*(?:(?:ok(?:ay)?|um|uh)[,. ]+)?(?:scratch|undo|delete) that\W*$");

    /// The saved text for "my email" or "type my address", when that is all that was said.
    /// `saved` is one "name = text" per line.
    public static string? Snippet(string heard, string saved)
    {
        static string Key(string s) => Regex.Replace(s.ToLowerInvariant(), @"[^\p{L}\p{N}]+", " ").Trim();
        var said = Regex.Replace(Key(heard), @"^(?:insert|type|paste) ", "");
        foreach (var line in saved.Split('\n'))
        {
            var parts = line.Split('=', 2);
            if (parts.Length == 2 && parts[1].Trim().Length > 0 && said.Length > 0 && Key(parts[0]) == said) return parts[1].Trim();
        }
        return null;
    }

    /// Sizes are in GiB; `video` is 0 without a graphics card worth using.
    public static string Advice(double memory, double video)
    {
        var have = video >= 3.5 ? $"This computer has a graphics card with {Math.Round(video)} GB of memory." : $"This computer has {Math.Round(memory)} GB of memory and no large graphics card.";
        if (video >= 10) return have + " For better answers you could try \"ollama pull gemma4:12b\" (about 8 GB).";
        if (video >= 7.5) return have + " For better answers you could try \"ollama pull qwen3-vl:8b-instruct\" (about 6 GB).";
        return have + " Stay on Automatic: larger models would be slow here.";
    }

    public static string ModelAdvice() => Advice(GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / 1073741824.0, VideoMemory() / 1073741824.0);

    /// The largest graphics card's own memory in bytes, or 0 if it can't be told.
    static long VideoMemory()
    {
        long most = 0;
        try
        {
#if LINUX
            if (Directory.Exists("/sys/class/drm"))
                foreach (var card in Directory.GetDirectories("/sys/class/drm", "card*"))
                {
                    var file = Path.Combine(card, "device", "mem_info_vram_total"); // AMD and Intel
                    if (File.Exists(file) && long.TryParse(File.ReadAllText(file).Trim(), out var bytes)) most = Math.Max(most, bytes);
                }
            var start = new System.Diagnostics.ProcessStartInfo("nvidia-smi", "--query-gpu=memory.total --format=csv,noheader,nounits") { RedirectStandardOutput = true, UseShellExecute = false };
            using var smi = System.Diagnostics.Process.Start(start);
            if (smi != null && smi.WaitForExit(3000))
                foreach (var line in smi.StandardOutput.ReadToEnd().Split('\n'))
                    if (long.TryParse(line.Trim(), out var mib)) most = Math.Max(most, mib * 1024 * 1024);
#else
            using var cards = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}");
            foreach (var name in cards?.GetSubKeyNames() ?? [])
            {
                if (!Regex.IsMatch(name, @"^\d{4}$")) continue;
                using var card = cards!.OpenSubKey(name);
                if (card?.GetValue("HardwareInformation.qwMemorySize") is long bytes) most = Math.Max(most, bytes);
            }
#endif
        }
        catch { } // no card, no tool or no permission: advise from memory alone
        return most;
    }
}
