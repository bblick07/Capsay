using System.IO;
using System.Formats.Tar;
using System.IO.Compression;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;

namespace Capsay;

/// "Check for updates" in the tray menu. Only runs when the person asks: nothing is checked in the
/// background, and nothing about them is sent. The new archive comes from Capsay's GitHub releases, is
/// checked against GitHub's SHA-256 for it, and replaces the app's files. Settings, memory and
/// models live elsewhere, so they stay.
static class Updater
{
    const string Releases = "https://api.github.com/repos/bblick07/Capsay/releases";
    const string Asset = "Capsay-Linux.tar.gz", TagPrefix = "linux-v", Old = ".capsay-old";
    static bool busy;
    static Version? declined;

    /// Looks at startup and once a day; only speaks up when there's a newer version.
    public static async void Watch(Action<string> status)
    {
        while (true)
        {
            await Check(status, quiet: true);
            await Task.Delay(TimeSpan.FromDays(1));
        }
    }

    public static Version Current => typeof(Updater).Assembly.GetName().Version is { } v ? new Version(v.Major, v.Minor, Math.Max(0, v.Build)) : new Version(0, 0, 0);

    public sealed record Release(Version Version, string Url, long Size, string Sha256);

    /// The newest published Windows release in GitHub's list, or null.
    public static Release? Newest(string json)
    {
        Release? best = null;
        using var doc = JsonDocument.Parse(json);
        foreach (var r in doc.RootElement.EnumerateArray())
        {
            var tag = r.GetProperty("tag_name").GetString() ?? "";
            if (r.GetProperty("draft").GetBoolean() || r.GetProperty("prerelease").GetBoolean()) continue;
            if (!tag.StartsWith(TagPrefix) || !Version.TryParse(tag[TagPrefix.Length..], out var version)) continue;
            foreach (var a in r.GetProperty("assets").EnumerateArray())
            {
                if (a.GetProperty("name").GetString() != Asset) continue;
                var digest = a.TryGetProperty("digest", out var d) ? d.GetString() ?? "" : "";
                var url = a.GetProperty("browser_download_url").GetString() ?? "";
                if (digest.StartsWith("sha256:") && url.StartsWith("https://github.com/bblick07/Capsay/") && (best == null || version > best.Version))
                    best = new Release(version, url, a.GetProperty("size").GetInt64(), digest["sha256:".Length..]);
            }
        }
        return best;
    }

    public static async Task Check(Action<string> status, bool quiet = false)
    {
        if (busy) return;
        busy = true;
        var work = Path.Combine(Path.GetTempPath(), "Capsay-update-" + Guid.NewGuid().ToString("N"));
        try
        {
            using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(20) };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("Capsay");
            var newest = Newest(await http.GetStringAsync(Releases));
            if (newest == null || newest.Version <= Current) { if (!quiet) Say($"You have the newest version ({Current})."); return; }
            var megabytes = newest.Size / 1_000_000;
            if (quiet && newest.Version == declined) return;
            if (!await Dialog.Ask($"A new update is available: Capsay {newest.Version} (you have {Current}).\n\nDownload {megabytes} MB and restart now? Your settings and models stay.", "Update", "Not Now")) { declined = newest.Version; return; }

            status("Downloading the update...");
            Directory.CreateDirectory(work);
            var zip = Path.Combine(work, Asset);
            await using (var from = await http.GetStreamAsync(newest.Url))
            await using (var to = File.Create(zip))
                await from.CopyToAsync(to);
            await using (var check = File.OpenRead(zip))
                if (!Convert.ToHexString(await SHA256.HashDataAsync(check)).Equals(newest.Sha256, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("The download didn't match what GitHub published, so nothing was changed.");

            status("Installing the update...");
            var unpacked = Path.Combine(work, "unpacked");
            await Task.Run(() =>
            {
                Directory.CreateDirectory(unpacked);
                using var file = File.OpenRead(zip);
                using var gz = new GZipStream(file, CompressionMode.Decompress);
                TarFile.ExtractToDirectory(gz, unpacked, overwriteFiles: true); // keeps each file's permissions
            });
            var source = Path.Combine(unpacked, "Capsay");
            if (!File.Exists(Path.Combine(source, "capsay"))) throw new IOException("The download didn't contain Capsay, so nothing was changed.");
            var home = AppContext.BaseDirectory;
            await Task.Run(() => Swap(source, home));

            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Path.Combine(home, "capsay"), "--updated") { UseShellExecute = false });
            LinuxApp.Quit();
        }
        catch (Exception e)
        {
            Log.Error("update: " + e);
            if (!quiet) Say("Capsay couldn't update: " + e.Message);
        }
        finally
        {
            busy = false;
            status("");
            try { if (Directory.Exists(work)) Directory.Delete(work, true); } catch { }
        }

        static void Say(string text) => _ = Dialog.Say(text);
    }

    /// Windows lets a running file be renamed but not overwritten: each old file is set aside and
    /// the new one moved into its place. If anything fails, the old files go back.
    public static void Swap(string source, string home)
    {
        var done = new List<(string Target, string? Aside)>();
        try
        {
            foreach (var file in Directory.GetFiles(source, "*", SearchOption.AllDirectories))
            {
                var target = Path.Combine(home, Path.GetRelativePath(source, file));
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                string? aside = null;
                if (File.Exists(target))
                {
                    aside = target + Old;
                    File.Move(target, aside, overwrite: true);
                }
                done.Add((target, aside));
                File.Copy(file, target);
            }
        }
        catch
        {
            foreach (var (target, aside) in Enumerable.Reverse(done))
                try
                {
                    if (aside != null) File.Move(aside, target, overwrite: true);
                    else File.Delete(target);
                }
                catch (Exception e) { Log.Error("update rollback: " + e.Message); }
            throw;
        }
    }

    /// Removes the files an update set aside, once the old Capsay has closed.
    public static void CleanUp()
    {
        try
        {
            foreach (var file in Directory.GetFiles(AppContext.BaseDirectory, "*" + Old, SearchOption.AllDirectories))
                try { File.Delete(file); } catch { }
        }
        catch { }
    }
}
