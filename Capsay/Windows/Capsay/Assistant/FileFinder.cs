using System.Diagnostics;
using System.Text.Json.Nodes;

namespace Capsay;

/// Finds files by name, kind, folder and day, for the Performance model's find_file tool.
sealed record FileFinder
{
    public List<string> Words { get; init; } = [];
    public string Kind { get; init; } = "any";
    public string Folder { get; init; } = "anywhere";
    public string When { get; init; } = "any time";
    public bool Opens { get; init; }

    /// `Missed`: what had to be left out of the request to find anything, for an honest answer.
    /// `CutShort`: ran out of time before every folder was looked through.
    public sealed record Result(List<string> Files, string? Missed = null, bool CutShort = false);

    static readonly Dictionary<string, string[]> Kinds = new()
    {
        ["document"] = ["doc", "docx", "pages", "pdf", "txt", "md", "rtf", "odt", "tex"], ["pdf"] = ["pdf"],
        ["spreadsheet"] = ["xls", "xlsx", "numbers", "csv", "tsv", "ods"], ["presentation"] = ["ppt", "pptx", "key", "odp"],
        ["image"] = ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "svg", "psd"], ["screenshot"] = ["png", "jpg", "jpeg", "webp"],
        ["video"] = ["mp4", "mov", "m4v", "avi", "mkv", "webm", "wmv"], ["audio"] = ["mp3", "m4a", "wav", "aiff", "flac", "aac", "ogg", "wma"],
    };
    public static readonly string[] KindNames = ["any", "document", "pdf", "spreadsheet", "presentation", "image", "screenshot", "video", "audio", "folder"];
    public static readonly string[] Folders = ["anywhere", "Downloads", "Desktop", "Documents", "Pictures", "Videos", "Music"];
    public static readonly string[] Times = ["any time", "most recent", "today", "yesterday", "this week", "last week", "this month"];

    public static FileFinder From(JsonObject fields)
    {
        string Field(string key, string fallback, string[] allowed) =>
            allowed.FirstOrDefault(a => string.Equals(a, TaskAgent.Str(fields, key), StringComparison.OrdinalIgnoreCase)) ?? fallback;
        string kind = Field("kind", "any", KindNames), folder = Field("folder", "anywhere", Folders), when = Field("when", "any time", Times);
        var opens = Field("then", "list them", ["open the newest", "list them"]) == "open the newest";
        // "file" or "pdf" describes what it is; it is seldom part of the name.
        HashSet<string> empty = ["the", "my", "a", "an", "of", "file", "files", "document", "documents", "pdf", "folder", "latest", "newest", "last", "recent",
            "picture", "pictures", "photo", "photos", "slides", "doc", "docs", "word", "excel", "powerpoint", "thing", "download", "downloads"];
        var words = System.Text.RegularExpressions.Regex.Split((TaskAgent.Str(fields, "name") ?? "").ToLowerInvariant(), @"[^\p{L}\p{N}]+")
            .Where(w => w.Length > 0 && !empty.Contains(w) && w != kind && w != kind + "s").ToList();
        // "Open my downloads folder", with no file, kind or time: the folder itself.
        if (opens && words.Count == 0 && kind == "any" && when == "any time" && folder != "anywhere") kind = "folder";
        // The newest always comes first.
        return new FileFinder { Words = words, Kind = kind, Folder = folder, When = when == "most recent" ? "any time" : when, Opens = opens };
    }

    /// Could be about a file kept on this computer. Speed has no tool for that, so it is asked on its own.
    public static bool MayAsk(string text)
    {
        bool Has(string pattern) => System.Text.RegularExpressions.Regex.IsMatch(text, "(?i)" + pattern);
        return Has(@"\b(?:find|open|show|pull up|bring up|look for|locate|search|where|which|what|list|get me)\b")
            && Has(@"\b(?:files?|pdfs?|documents?|docs?|resum[eé]|cv|essays?|papers?|photo|picture|pic|images?|screenshots?|videos? (?:i|we|from my)|spreadsheets?|presentations?|slide ?shows?|zips?|downloads?|downloaded|recordings?|homework|reports?|invoices?|receipts?)\b")
            && !Has(@"\ba new\b|\bfolder\W*$|\b(?:google|youtube|amazon|online|internet|web(?:site| ?page)?|page|tab|link|button|app store|microsoft store|instagram|tiktok|settings|how (?:do|to|can))\b");
    }

    /// The same words Performance's tool is given, filled in by a question of its own.
    public static async Task<FileFinder?> Ask(string text, OllamaModel model)
    {
        static string List(string[] names) => new JsonArray([.. names.Select(n => (JsonNode)n)]).ToJsonString();
        var o = await PageSearch.Ask("""
            Someone talks to their computer. Decide if they want a file or folder that is saved on this computer, and fill in what to look for. Reply with ONE JSON object.
            "a_wants": "a saved file" or "something else". Searching the web, playing something, making something new or a question about how to do it is something else.
            "b_name": what they call it, such as essay, tax return or biology. Empty if they only gave a kind, a folder or a day.
            "c_kind": the kind of file, or "any".
            "d_folder": "Downloads" if they say download or downloaded, "anywhere" if they name no folder.
            "e_when": "most recent" for last, latest or newest, "any time" if they say nothing about when.
            "f_then": "open the newest" only if they ask to open it, else "list them".
            """, $"They said: \"{text}\"",
            """{"type":"object","properties":{"a_wants":{"type":"string","enum":["a saved file","something else"]},"b_name":{"type":"string"},"c_kind":{"type":"string","enum":KINDS},"d_folder":{"type":"string","enum":FOLDERS},"e_when":{"type":"string","enum":TIMES},"f_then":{"type":"string","enum":["open the newest","list them"]}},"required":["a_wants","b_name","c_kind","d_folder","e_when","f_then"]}"""
                .Replace("KINDS", List(KindNames)).Replace("FOLDERS", List(Folders)).Replace("TIMES", List(Times)), model, 160);
        return (string?)o["a_wants"] == "a saved file" ? Filled(o, text) : null;
    }

    /// A kind or a day it was told outright is sometimes left out.
    public static FileFinder Filled(JsonObject o, string text)
    {
        var lower = text.ToLowerInvariant();
        var kind = KindNames.Skip(1).FirstOrDefault(k => System.Text.RegularExpressions.Regex.IsMatch(lower, $@"\b{k}s?\b")) ?? TaskAgent.Str(o, "c_kind") ?? "any";
        var when = Times.Skip(1).FirstOrDefault(lower.Contains) ?? (System.Text.RegularExpressions.Regex.IsMatch(lower, @"\bthis (?:morning|afternoon|evening)\b|\btonight\b") ? "today" : TaskAgent.Str(o, "e_when") ?? "any time");
        var name = System.Text.RegularExpressions.Regex.Replace(TaskAgent.Str(o, "b_name") ?? "", $@"(?i)\b{kind}s?\b", "");
        return From(new JsonObject { ["name"] = name, ["kind"] = kind, ["folder"] = TaskAgent.Str(o, "d_folder") ?? "anywhere", ["when"] = when, ["then"] = TaskAgent.Str(o, "f_then") ?? "list them" });
    }

    /// Reads the JSON the model's call became; null when it is something else.
    public static FileFinder? Read(string reply)
    {
        if (!reply.Contains("\"find_file\"")) return null;
        try { return JsonNode.Parse(reply) is JsonObject o && TaskAgent.Str(o, "action") == "find_file" ? From(o) : null; } catch { return null; }
    }

    sealed record Found(string Path, string Name, DateTime Date, DateTime Changed, DateTime Added);

    /// Where a folder really is: Windows may keep Documents and Desktop inside OneDrive.
    static string Place(string folder, string? home)
    {
        if (home != null) return Path.Combine(home, folder);
        var profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var known = folder switch
        {
            "Desktop" => Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
#if LINUX
            "Documents" => LinuxPaths.Documents,
#else
            "Documents" => Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
#endif
            "Pictures" => Environment.GetFolderPath(Environment.SpecialFolder.MyPictures),
            "Music" => Environment.GetFolderPath(Environment.SpecialFolder.MyMusic),
            "Videos" => Environment.GetFolderPath(Environment.SpecialFolder.MyVideos),
            _ => "",
        };
        return known.Length > 0 ? known : Path.Combine(profile, folder);
    }

    /// `home` stands in for the person's own folders in tests.
    public Result Search(string? home = null, DateTime? at = null, double seconds = 4)
    {
        var now = at ?? DateTime.Now;
        // "My downloads folder" is that folder, not one inside it.
        if (Kind == "folder" && Words.Count == 0 && Folder != "anywhere") return new Result([Place(Folder, home)]);
        var clock = Stopwatch.StartNew();
        var all = Files(home, clock, seconds);
        List<string> Pick(bool words, bool when) => all
            .Where(f => (!words || Words.All(f.Name.Contains)) && (!when || InTime(f.Changed, now) || InTime(f.Added, now)))
            .OrderByDescending(f => f.Date).Take(5).Select(f => f.Path).ToList();
        if (Pick(true, true) is { Count: > 0 } exact) return new Result(exact);
        // Close, and said to be: the right name on another day, else that day's files.
        if (When != "any time" && Words.Count > 0)
        {
            if (Pick(true, false) is { Count: > 0 } named) return new Result(named, $"Nothing from {When}, but these match");
            if (Pick(false, true) is { Count: > 0 } dated) return new Result(dated, $"No file is called {string.Join(" ", Words)}, but these are from {When}");
        }
        if (When != "any time" && Words.Count == 0 && Pick(false, false) is { Count: > 0 } any) return new Result(any, $"Nothing from {When}. The newest are");
        // "Chemistry notes" may be called "Chem 101 notes".
        if (Words.Count > 1)
        {
            var part = all.Select(f => (f, hits: Words.Count(f.Name.Contains))).Where(x => x.hits > 0)
                .OrderByDescending(x => x.hits).ThenByDescending(x => x.f.Date).Take(5).Select(x => x.f.Path).ToList();
            if (part.Count > 0) return new Result(part, "Nothing has that whole name, but these are close");
        }
        // The folder can be a guess, so look in the others before giving up.
        if (Folder != "anywhere" && (this with { Folder = "anywhere" }).Search(home, at, seconds) is { Files.Count: > 0 } wider)
            return wider with { Missed = wider.Missed ?? $"Not in {Folder}, but I found" };
        return new Result([], CutShort: clock.Elapsed.TotalSeconds > seconds);
    }

    bool InTime(DateTime date, DateTime now)
    {
        DateTime Ago(int days) => now.Date.AddDays(-days);
        return When switch
        {
            "today" => date >= Ago(0),
            "yesterday" => date >= Ago(1) && date < Ago(0),
            "this week" => date >= Ago(6),
            "last week" => date >= Ago(13) && date < Ago(6),
            "this month" => date >= Ago(30),
            _ => true,
        };
    }

    List<Found> Files(string? home, Stopwatch clock, double seconds)
    {
        var profile = home ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        // The home folder comes last, for files kept outside the usual places.
        var start = Folder == "anywhere" ? [.. Folders.Skip(1).Select(f => Place(f, home)), Path.Combine(profile, "OneDrive"), profile] : new List<string> { Place(Folder, home) };
        var options = new EnumerationOptions { IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System | FileAttributes.ReparsePoint };
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var found = new List<Found>();
        foreach (var root in start.Where(Directory.Exists))
        {
            var folders = new Stack<string>([root]);
            while (folders.Count > 0)
            {
                var folder = folders.Pop();
                if (!seen.Add(folder)) continue; // also skips, from the home folder, what was already looked through
                try
                {
                    foreach (var item in new DirectoryInfo(folder).EnumerateFileSystemInfos("*", options))
                    {
                        if (clock.Elapsed.TotalSeconds > seconds) return found;
                        var isFolder = item is DirectoryInfo;
                        if (item.Name.StartsWith('.')) continue;
                        if (isFolder && item.Name is not ("node_modules" or "AppData")) folders.Push(item.FullName);
                        if (!Matches(item, isFolder)) continue;
                        // In Downloads, the last one is the last to arrive, whenever it was made.
                        DateTime changed = item.LastWriteTime, added = item.CreationTime;
                        found.Add(new Found(item.FullName, item.Name.ToLowerInvariant(), Folder == "Downloads" ? added : changed > added ? changed : added, changed, added));
                    }
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }
        return found;
    }

    bool Matches(FileSystemInfo item, bool isFolder)
    {
        if (Kind == "folder") return isFolder;
        if (isFolder) return false;
        var type = item.Extension.TrimStart('.').ToLowerInvariant();
        if (type is "crdownload" or "part" or "partial" or "tmp" or "download" or "opdownload" or "lnk" || item.Name == "desktop.ini") return false; // still arriving, or not a file of theirs
        return !Kinds.TryGetValue(Kind, out var allowed) || allowed.Contains(type) && (Kind != "screenshot" || item.Name.StartsWith("screen", StringComparison.OrdinalIgnoreCase));
    }
}
