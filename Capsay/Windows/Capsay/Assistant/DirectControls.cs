using System.Diagnostics;
#if !LINUX
using System.Management;
using Windows.Devices.Radios;
#endif

namespace Capsay;

/// Carries out direct requests. Returns what to say; `Data` marks text that came from
/// calendars, files or mail, which is kept away from the model that can act.
sealed class DirectControls
{
    public sealed record Reply(string Text, bool IsAction = true, bool Data = false);
    public Func<string, SpokenAnswer.Topic, Task<bool>> Confirm = (_, _) => Task.FromResult(false);

    List<string> found = [];
    bool foundIsLatest;
    readonly Random random = new();

    /// Anything else happened since the file search, so "open it" no longer means a file.
    public void ForgetFound() => foundIsLatest = false;

    string Listed => string.Join("\n", found.Select((p, i) => $"{i + 1}. {Path.GetFileName(p)}, in {Path.GetFileName(Path.GetDirectoryName(p))}"));

    /// The Performance model's file search. Opens a file only when it fits all of what was asked.
    public async Task<Reply> Find(FileFinder search, CancellationToken token)
    {
        var result = await Task.Run(() => search.Search(), token);
        if (result.Files.Count == 0 && result.CutShort) return new Reply("I ran out of time before I'd looked through all your folders. Try naming the folder it's in.", IsAction: false);
        found = result.Files;
        foundIsLatest = found.Count > 0;
        if (found.Count == 0)
            return new Reply($"I couldn't find a file {(search.Words.Count == 0 ? "like that" : "called " + string.Join(" ", search.Words))}{(search.Folder == "anywhere" ? "." : $" in {search.Folder}.")}", IsAction: false);
        if (search.Opens && result.Missed == null)
        {
            if (search.Kind == "folder" && Directory.Exists(found[0]))
            {
#if LINUX
                Process.Start("xdg-open", [found[0]]);
#else
                Process.Start(new ProcessStartInfo(found[0]) { UseShellExecute = true });
#endif
                return new Reply($"Opened {Path.GetFileName(found[0])}");
            }
            if (await Run(new DirectRequest.OpenFound(0), token) is { } opened) return opened;
        }
        if (found.Count == 1 && result.Missed == null) return new Reply($"Found {Path.GetFileName(found[0])}. Say \"open it\".", IsAction: false, Data: true);
        return new Reply((result.Missed == null ? "" : result.Missed + ":\n") + Listed, IsAction: false, Data: true);
    }

    public async Task<Reply?> Run(DirectRequest request, CancellationToken token)
    {
        switch (request)
        {
            case DirectRequest.StartTimer t:
                if (t.Seconds is < 1 or > 86_400 * 7) throw new SayException("That timer is too long.");
                TimerCenter.Shared.Add(t.Label, DateTime.Now.AddSeconds(t.Seconds), false);
                return new Reply($"{(t.Label.Length == 0 ? "Timer" : Text.Capital(t.Label) + " timer")} set for {When.Spoken(t.Seconds)}");
            case DirectRequest.Alarm a:
                TimerCenter.Shared.Add("", a.When.Date, true);
                return new Reply($"Alarm set for {When.Stamp(a.When)}. Keep Capsay running so it can ring");
            case DirectRequest.CancelTimers:
                var n = TimerCenter.Shared.CancelAll();
                return new Reply(n == 0 ? "No timers or alarms are set" : $"Cancelled {n} timer{(n == 1 ? "" : "s")}");
            case DirectRequest.TimerStatus:
                var list = TimerCenter.Shared.Active().Where(e => !e.Reminder).ToList();
                return new Reply(list.Count == 0 ? "No timers or alarms are set." : string.Join(" ", list.Select(e => e.Alarm
                    ? $"Alarm at {Format.Time(e.End)}."
                    : $"{When.Spoken((int)Math.Ceiling((e.End - DateTime.Now).TotalSeconds))} left{(e.Label.Length == 0 ? "" : " on " + e.Label)}.")), IsAction: false);

            case DirectRequest.Reminder r:
            {
                if (r.Title.ToLowerInvariant() is "this" or "that" or "it") throw new SayException("Remind you about what? Say the whole thing.");
                // Windows has no reminders app Capsay can write to, so Capsay keeps them and notifies.
                var due = r.When == null ? DateTime.Today.AddDays(1).AddHours(9) : r.When.HasTime ? r.When.Date : r.When.Date.Date.AddHours(9);
                if (due <= DateTime.Now) due = DateTime.Now.AddMinutes(1);
                TimerCenter.Shared.Add(r.Title, due, false, reminder: true, every: r.When?.Every);
                return new Reply($"Reminder: {r.Title}, {When.Stamp(new When(due, true, ""))}" + (r.When?.Every is { } every ? $", then every {every}" : ""));
            }
            case DirectRequest.Reminders:
            {
                var end = DateTime.Today.AddDays(2);
                var due = TimerCenter.Shared.Active().Where(e => e.Reminder && e.End < end).ToList();
                return new Reply(due.Count == 0 ? "Nothing is due today or tomorrow." : $"{due.Count} due: " + string.Join(", ", due.Take(8).Select(e => $"{e.Label} at {Format.Time(e.End)}")) + ".", IsAction: false, Data: true);
            }

            case DirectRequest.Agenda a:
                return new Reply(await Task.Run(() => Outlook.Agenda(a.Range), token), IsAction: false, Data: true);
            case DirectRequest.AddEvent e:
                if (!await Confirm($"Add \"{e.Title}\" to your Outlook calendar?\n{When.Stamp(e.When)}, {When.Spoken(e.Minutes * 60)}", new(["add", "create"], e.Title)))
                    throw new SayException("Not added.");
                var added = await Task.Run(() => Outlook.AddEvent(e.Title, e.When.Date, e.Minutes), token);
                Made.Last = new(Made.Kind.Event, () => _ = Task.Run(() => { try { Outlook.Remove(added); } catch { } }));
                return new Reply($"Added {e.Title}, {When.Stamp(e.When)}");

            case DirectRequest.FindFile f:
                var words = Text.Normalize(f.Query).Split(' ', StringSplitOptions.RemoveEmptyEntries).Where(w => w is not ("the" or "my" or "a" or "file" or "document")).ToList();
                if (words.Count == 0) return null;
                if (ActionEngine.Performing) return await Find(new FileFinder { Words = words }, token);
                found = await Task.Run(() => FileSearch.Find(words), token);
                foundIsLatest = found.Count > 0;
                if (found.Count == 0) return new Reply($"I couldn't find a file called {f.Query}.", IsAction: false);
                return new Reply(found.Count == 1 ? $"Found {Path.GetFileName(found[0])}. Say \"open it\"." : Listed, IsAction: false, Data: true);
            case DirectRequest.OpenFound o:
            {
                if (!foundIsLatest) throw new SayException("Open what? Say its name."); // a model would guess
                if (o.Index >= found.Count) throw new SayException($"There are only {found.Count} files.");
                var path = found[o.Index];
                string[] safe = [".pdf", ".doc", ".docx", ".txt", ".md", ".rtf", ".xls", ".xlsx", ".csv", ".ppt", ".pptx", ".odt", ".ods", ".png", ".jpg", ".jpeg", ".heic", ".gif", ".webp", ".tiff", ".bmp", ".mp3", ".m4a", ".wav", ".mp4", ".mov", ".mkv", ".epub"];
                if (safe.Contains(Path.GetExtension(path).ToLowerInvariant()))
                {
                    Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
                    return new Reply($"Opened {Path.GetFileName(path)}");
                }
                // Anything that might run something is only shown.
#if LINUX
                LinuxDevices.ShowInFolder(path);
                return new Reply($"Showing {Path.GetFileName(path)} in Files");
#else
                Process.Start("explorer.exe", $"/select,\"{path}\"");
                return new Reply($"Showing {Path.GetFileName(path)} in File Explorer");
#endif
            }

            case DirectRequest.Mail m:
                return new Reply(await Task.Run(() => Outlook.Unread(m.From), token), IsAction: false, Data: true);

            case DirectRequest.Call c:
            {
#if LINUX
                await Task.CompletedTask;
                throw new SayException("Calling isn't available on Linux.");
#else
                var person = await Task.Run(() => Outlook.FindNumber(c.Name), token);
                if (!await Confirm($"Call {person.name} ({Tail(person.number)})?", new(["call", "dial"], c.Name))) throw new SayException("Not called.");
                try { Process.Start(new ProcessStartInfo("tel:" + person.number) { UseShellExecute = true }); }
                catch { throw new SayException("This PC can't place calls. Set up Phone Link first."); }
                return new Reply($"Calling {person.name}. Phone Link may ask you to click Call.");
#endif
            }
            case DirectRequest.Directions d:
                Process.Start(new ProcessStartInfo("https://www.google.com/maps/dir/?api=1&destination=" + Uri.EscapeDataString(d.Place)) { UseShellExecute = true });
                return new Reply($"Directions to {d.Place} in Google Maps");

            case DirectRequest.PlayMusic p:
                var done = await Spotify.Play(p.Name, p.Shuffled, p.Mine, token);
                return new Reply(p.Smart ? done + " (regular shuffle: Spotify doesn't let other apps turn on Smart Shuffle)" : done);
            case DirectRequest.Shuffle s:
                return new Reply(await Spotify.SetShuffle(s.On));
            case DirectRequest.SavePlaylist sp:
                return new Reply(Spotify.Save(sp.Name));
            case DirectRequest.NowPlaying:
                return new Reply(await Spotify.WhatsPlaying(), IsAction: false, Data: true);

            case DirectRequest.Battery:
                return new Reply(Battery(), IsAction: false);
            case DirectRequest.Storage:
            {
#if LINUX
                var drive = new DriveInfo(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
                return new Reply($"{drive.AvailableFreeSpace / 1_000_000_000} GB free of {drive.TotalSize / 1_000_000_000} GB on your home drive.", IsAction: false);
#else
                var drive = new DriveInfo(Path.GetPathRoot(Environment.SystemDirectory)!);
                return new Reply($"{drive.AvailableFreeSpace / 1_000_000_000} GB free of {drive.TotalSize / 1_000_000_000} GB on {drive.Name.TrimEnd('\\')}.", IsAction: false);
#endif
            }
            case DirectRequest.Wifi w:
                if (!w.On && !await Confirm("Turn off Wi-Fi? Calls and downloads will stop.", new(["turn it off", "turn off"], "wifi"))) throw new SayException("Wi-Fi is still on.");
                await SetRadio(RadioKind.WiFi, w.On, "Wi-Fi");
                return new Reply($"Wi-Fi {(w.On ? "on" : "off")}");
            case DirectRequest.Bluetooth b:
                if (!b.On && !await Confirm("Turn off Bluetooth? Wireless headphones and keyboards will disconnect.", new(["turn it off", "turn off"], "bluetooth"))) throw new SayException("Bluetooth is still on.");
                await SetRadio(RadioKind.Bluetooth, b.On, "Bluetooth");
                return new Reply($"Bluetooth {(b.On ? "on" : "off")}");
            case DirectRequest.Brightness br:
                return new Reply(await Task.Run(() => SetBrightness(br.Value, br.Step), token));
            case DirectRequest.Coin:
                return new Reply(random.Next(2) == 0 ? "Heads." : "Tails.", IsAction: false);
            case DirectRequest.Dice:
                return new Reply($"You rolled a {random.Next(1, 7)}.", IsAction: false);
        }
        return null;
    }

    static string Tail(string number) => number.Length > 4 ? "…" + number[^4..] : number;

#if LINUX
    static string Battery() => LinuxDevices.Battery();
    static Task SetRadio(RadioKind kind, bool on, string name) => LinuxDevices.SetRadio(kind == RadioKind.WiFi, on, name);
    static string SetBrightness(int? value, int step) => LinuxDevices.SetBrightness(value, step);
#else
    static string Battery()
    {
        var status = System.Windows.Forms.SystemInformation.PowerStatus;
        if (status.BatteryChargeStatus.HasFlag(System.Windows.Forms.BatteryChargeStatus.NoSystemBattery)) return "This PC has no battery.";
        var percent = (int)Math.Round(status.BatteryLifePercent * 100);
        var plugged = status.PowerLineStatus == System.Windows.Forms.PowerLineStatus.Online;
        var charging = status.BatteryChargeStatus.HasFlag(System.Windows.Forms.BatteryChargeStatus.Charging);
        var left = status.BatteryLifeRemaining;
        return $"{percent}%, {(plugged ? (charging ? "charging" : "plugged in") : left > 0 ? $"about {When.Spoken(left)} left" : "on battery")}.";
    }

    static async Task SetRadio(RadioKind kind, bool on, string name)
    {
        try
        {
            if (await Radio.RequestAccessAsync() != RadioAccessStatus.Allowed) throw new SayException($"Windows didn't let Capsay change {name}.");
            var radio = (await Radio.GetRadiosAsync()).FirstOrDefault(r => r.Kind == kind) ?? throw new SayException($"This PC has no {name}.");
            if (await radio.SetStateAsync(on ? RadioState.On : RadioState.Off) != RadioAccessStatus.Allowed) throw new SayException($"Windows didn't let Capsay change {name}.");
        }
        catch (SayException) { throw; }
        catch { throw new SayException($"Windows didn't let Capsay change {name}."); }
    }

    /// Laptop screens only; external monitors don't take brightness from Windows.
    static string SetBrightness(int? value, int step)
    {
        try
        {
            int current = 50;
            using (var query = new ManagementObjectSearcher(@"root\WMI", "SELECT CurrentBrightness FROM WmiMonitorBrightness"))
                foreach (ManagementObject o in query.Get()) { current = Convert.ToInt32(o["CurrentBrightness"]); break; }
            var target = Math.Clamp(value ?? current + step, 0, 100);
            using var methods = new ManagementObjectSearcher(@"root\WMI", "SELECT * FROM WmiMonitorBrightnessMethods");
            foreach (ManagementObject o in methods.Get())
            {
                o.InvokeMethod("WmiSetBrightness", [1, (byte)target]);
                return $"Brightness {target}%";
            }
        }
        catch { }
        throw new SayException("This screen's brightness can't be set from Windows. Use the monitor's own buttons.");
    }
#endif
}

/// Finds files by name in the user's own folders, most recently changed first.
static class FileSearch
{
    public static List<string> Find(List<string> words)
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string[] roots =
        [
            Environment.GetFolderPath(Environment.SpecialFolder.Desktop), Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
            Path.Combine(home, "Downloads"), Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), Environment.GetFolderPath(Environment.SpecialFolder.MyMusic),
            Environment.GetFolderPath(Environment.SpecialFolder.MyVideos), Path.Combine(home, "OneDrive"),
#if LINUX
            LinuxPaths.Documents,
#endif
        ];
        var options = new System.IO.EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System, MaxRecursionDepth = 6 };
        var clock = Stopwatch.StartNew();
        var hits = new List<(string path, DateTime used)>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var root in roots.Where(Directory.Exists).Distinct())
        {
            try
            {
                foreach (var path in Directory.EnumerateFileSystemEntries(root, "*", options))
                {
                    if (clock.Elapsed > TimeSpan.FromSeconds(6) || hits.Count > 400) break;
                    if (path.Contains("\\node_modules\\") || path.Contains("\\.") || path.Contains("/node_modules/") || path.Contains("/.") || path.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase)) continue;
                    var name = Text.Normalize(Path.GetFileName(path));
                    if (!words.All(w => name.Contains(w)) || !seen.Add(path)) continue;
                    DateTime used;
                    try { used = File.GetLastWriteTime(path); } catch { used = DateTime.MinValue; }
                    hits.Add((path, used));
                }
            }
            catch { }
        }
        return hits.OrderByDescending(h => h.used).Take(5).Select(h => h.path).ToList();
    }
}

#if LINUX
/// Calendar, mail and contacts have no one interface on Linux yet.
static class Outlook
{
    static SayException None => new("Calendar, mail and contacts aren't available on Linux yet.");
    public static string Agenda(DirectRequest.Span span) => throw None;
    public static string AddEvent(string title, DateTime start, int minutes) => throw None;
    public static void Remove(string id) => throw None;
    public static string Unread(string? from) => throw None;
    public static (string name, string number) FindNumber(string spoken) => throw None;
}
#else
/// Classic Outlook's calendar, mail and contacts, through its COM interface. New Outlook and
/// Windows Mail have no interface other apps can use.
static class Outlook
{
    static dynamic App()
    {
        var type = Type.GetTypeFromProgID("Outlook.Application")
            ?? throw new SayException("Calendar, mail and contacts need classic Outlook installed. New Outlook doesn't let other apps read them.");
        try { return Activator.CreateInstance(type)!; }
        catch { throw new SayException("Outlook didn't answer. Open it once and try again."); }
    }

    static dynamic Folder(int id) => App().GetNamespace("MAPI").GetDefaultFolder(id); // 6 inbox, 9 calendar, 10 contacts

    static List<(DateTime start, string subject, bool allDay, string location)> Events(DateTime from, DateTime to, int most = 40)
    {
        dynamic items = Folder(9).Items;
        items.IncludeRecurrences = true;
        items.Sort("[Start]");
        var filter = $"[Start] < '{to:g}' AND [End] > '{from:g}'";
        dynamic restricted = items.Restrict(filter);
        var list = new List<(DateTime, string, bool, string)>();
        foreach (dynamic item in restricted)
        {
            if (list.Count > most) break;
            try { list.Add(((DateTime)item.Start, (string)item.Subject, (bool)item.AllDayEvent, (string)(item.Location ?? ""))); } catch { }
        }
        return list.OrderBy(e => e.Item1).ToList();
    }

    public static string Agenda(DirectRequest.Span span)
    {
        var now = DateTime.Now;
        string Line((DateTime start, string subject, bool allDay, string location) e) =>
            (e.allDay ? "all day, " : $"{Format.Time(e.start)}, ") + e.subject + (e.location.Length is > 0 and <= 40 ? $" at {e.location}" : "");
        switch (span)
        {
            case DirectRequest.Span.Next:
                var next = Events(now, now.AddDays(14)).FirstOrDefault(e => !e.allDay && e.start > now);
                if (next.subject == null) return "Nothing is coming up in the next two weeks.";
                var day = next.start.Date == DateTime.Today ? "today" : next.start.Date == DateTime.Today.AddDays(1) ? "tomorrow" : Format.Day(next.start);
                return $"Next is {next.subject}, {day} at {Format.Time(next.start)}.";
            case DirectRequest.Span.Day d:
                var list = Events(d.Date, d.Date.AddDays(1));
                var name = d.Date == DateTime.Today ? "today" : d.Date == DateTime.Today.AddDays(1) ? "tomorrow" : Format.Day(d.Date);
                return list.Count == 0 ? $"Nothing on your calendar {name}." : $"{list.Count} {name}: " + string.Join("; ", list.Take(10).Select(Line)) + ".";
            case DirectRequest.Span.Days s:
                var some = Events(s.First, s.First.AddDays(s.Count));
                var start = s.First.ToString("MMMM d", System.Globalization.CultureInfo.GetCultureInfo("en-US"));
                return some.Count == 0 ? $"Nothing on your calendar for the {(s.Count == 2 ? "weekend" : "week")} of {start}." : string.Join("; ", some.Take(12).Select(e => $"{e.start:ddd} {Line(e)}")) + ".";
            case DirectRequest.Span.Find f:
                var words = f.What.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                var key = words.Where(w => w is not ("appointment" or "meeting" or "class" or "event")).ToArray();
                var hit = Events(now, now.AddDays(120), 400).FirstOrDefault(e => (key.Length == 0 ? words : key).All(w => e.subject.Contains(w, StringComparison.OrdinalIgnoreCase)));
                if (hit.subject == null) return $"I don't see {f.What} on your calendar in the next four months.";
                return $"{hit.subject} is {(hit.start.Date == DateTime.Today ? "today" : hit.start.Date == DateTime.Today.AddDays(1) ? "tomorrow" : Format.Day(hit.start))}" + (hit.allDay ? "." : $" at {Format.Time(hit.start)}.");
            default:
                var week = Events(now, DateTime.Today.AddDays(7));
                return week.Count == 0 ? "Nothing in the next 7 days." : string.Join("; ", week.Take(12).Select(e => $"{e.start:ddd} {Line(e)}")) + ".";
        }
    }

    public static void Remove(string id) => App().GetNamespace("MAPI").GetItemFromID(id).Delete();

    public static string AddEvent(string title, DateTime start, int minutes)
    {
        dynamic item = App().CreateItem(1); // olAppointmentItem
        item.Subject = title;
        item.Start = start;
        item.Duration = minutes;
        item.ReminderSet = true;
        item.ReminderMinutesBeforeStart = 10;
        item.Save();
        return (string)item.EntryID;
    }

    public static string Unread(string? from)
    {
        dynamic inbox = Folder(6);
        int total = inbox.UnReadItemCount;
        dynamic items = inbox.Items.Restrict("[UnRead] = True");
        items.Sort("[ReceivedTime]", true);
        var list = new List<(string sender, string subject)>();
        foreach (dynamic m in items)
        {
            if (list.Count >= 40) break;
            try { list.Add(((string)m.SenderName, (string)m.Subject)); } catch { }
        }
        if (from != null)
        {
            var want = Text.Normalize(System.Text.RegularExpressions.Regex.Replace(from, @"(?i)^my\s+", "")).Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var mine = list.Where(i => want.Any(w => Text.Normalize(i.sender).Contains(w))).ToList();
            return mine.Count == 0 ? $"No unread mail from {from} in your recent messages." : $"{mine.Count} from {from}: " + string.Join("; ", mine.Take(4).Select(i => i.subject)) + ".";
        }
        return total == 0 ? "No unread mail." : $"{total} unread. " + string.Join("; ", list.Take(5).Select(i => $"{i.sender}: {i.subject}")) + ".";
    }

    public static (string name, string number) FindNumber(string spoken)
    {
        // A number said aloud needs no lookup.
        var digits = new string(spoken.Where(c => char.IsDigit(c) || c == '+').ToArray());
        if (digits.Count(char.IsDigit) >= 7) return (spoken, digits);
        dynamic contacts = Folder(10).Items;
        var want = Text.Normalize(spoken);
        var matches = new List<(string name, string number)>();
        foreach (dynamic c in contacts)
        {
            try
            {
                string full = c.FullName ?? "", first = c.FirstName ?? "", nick = c.NickName ?? "";
                if (!new[] { full, first, nick }.Any(n => n.Length > 0 && Text.Normalize(n) == want)) continue;
                string number = c.MobileTelephoneNumber ?? c.HomeTelephoneNumber ?? c.BusinessTelephoneNumber ?? "";
                matches.Add((full.Length > 0 ? full : spoken, number));
            }
            catch { }
        }
        if (matches.Count == 0) throw new SayException($"I couldn't find {spoken} in your Outlook contacts.");
        if (matches.Count > 1) throw new SayException($"{matches.Count} contacts match {spoken}. Say the full name.");
        var clean = new string(matches[0].number.Where(c => char.IsDigit(c) || c == '+').ToArray());
        if (clean.Count(char.IsDigit) < 5) throw new SayException($"{matches[0].name} has no phone number in Outlook.");
        return (matches[0].name, clean);
    }
}
#endif
