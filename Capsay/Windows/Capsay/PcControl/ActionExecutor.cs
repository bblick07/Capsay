using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;

namespace Capsay;

/// Runs validated steps one at a time, checking each against what is on screen at that moment.
/// Lives on the UI thread; UI Automation work is sent to the thread pool.
sealed class ActionExecutor
{
    /// Shows the question in the panel; returns true only for Confirm or a spoken yes.
    public Func<string, SpokenAnswer.Topic, Task<bool>> Confirm = (_, _) => Task.FromResult(false);
    public Func<string, CancellationToken, Task<string>> Remind = (t, _) => Task.FromResult(t);
    /// Lets clicks pass through the panel while the pointer is being driven.
    public Action<bool> SetPanelClickThrough = _ => { };
    /// Set while a task runs: the job the person asked for. Only clicks that spend money, delete,
    /// sign out or send something not asked for then stop to ask.
    /// What was typed into a note or document last.
    string written = "";
    public string? TaskGoal;
    /// The running task's last look found the page asking whether a person is there.
    public bool HumanCheck;

    public static readonly Dictionary<string, string> Sites = new()
    {
        ["youtube"] = "https://www.youtube.com", ["gmail"] = "https://mail.google.com", ["google"] = "https://www.google.com",
        ["github"] = "https://github.com", ["netflix"] = "https://www.netflix.com", ["reddit"] = "https://www.reddit.com",
        ["twitter"] = "https://x.com", ["x"] = "https://x.com", ["instagram"] = "https://www.instagram.com", ["facebook"] = "https://www.facebook.com",
        ["amazon"] = "https://www.amazon.com", ["wikipedia"] = "https://www.wikipedia.org", ["linkedin"] = "https://www.linkedin.com",
        ["tiktok"] = "https://www.tiktok.com", ["twitch"] = "https://www.twitch.tv", ["googledrive"] = "https://drive.google.com",
        ["googledocs"] = "https://docs.google.com", ["googlemaps"] = "https://maps.google.com", ["chatgpt"] = "https://chatgpt.com",
        ["outlookcom"] = "https://outlook.live.com", ["hotmail"] = "https://outlook.live.com",
    };

    public async Task<string> Run(PcAction action, CancellationToken token)
    {
        switch (action)
        {
            case PcAction.OpenApp open: return await OpenApp(open.Name, token);
            case PcAction.Browse browse: return await Browse(browse.Url, browse.Label, token);
            case PcAction.Click click: return await Click(click.Label, token);
            case PcAction.TypeText type:
                await Approve(action, "", token);
                await Task.Run(() => { if (System.Windows.Automation.AutomationElement.FocusedElement is { } at) SparesNames(at); }, token);
                await InputInjector.Type(type.Text, token);
                // Typed into Desmos rather than graphed: still what "its derivative" is about.
                if (OnDesmos() && SpokenMath.Written(type.Text) is { } typed) LastFormula = typed;
                return $"Typed \"{Text.Brief(type.Text)}\"";
            case PcAction.Press press:
                await Approve(action, "", token);
                InputHold.Check(token);
                if (!InputInjector.Press(press.Shortcut)) throw new SayException($"I couldn't press {press.Shortcut.Label}.");
                return $"Pressed {press.Shortcut.Label}";
            case PcAction.Message:
                throw new SayException("Texting isn't available on Windows: there's no messages app I can check before sending. Open Phone Link to text.");
            case PcAction.System system:
                if (system.Command is SystemCommand.Reminder r) return await Remind(r.Text, token);
                var front = ForegroundApp.Current();
                if (ActionPolicy.Decide(action, new ActionContext()) is ActionPolicy.Verdict.Confirm ask)
                {
                    if (!await Confirm(ask.Question, action.TopicFor(""))) throw new SayException("Cancelled");
                    token.ThrowIfCancellationRequested();
                }
                return await SystemControl.Run(system.Command, front, token);
        }
        throw new SayException("I can't do that.");
    }

    /// The last thing graphed: what "that" means in the next graph.
    public string? LastFormula;

    public static bool OnDesmos() => AppWatcher.ForReading is { IsBrowser: true } last
        && Native.TitleOf(last.Window).Contains("Desmos | Graphing", StringComparison.OrdinalIgnoreCase);

    /// The shapes behind the formulas graphed, for changing one later: "make it radius 4".
    public readonly Dictionary<string, string> Shapes = [];
    /// The number of the calculator line it went in, and what else that line may still read as: Desmos
    /// reads a changed line out again only once the cursor has left it.
    (int Number, string? Was)? lastLine;

    /// Puts the cursor in the last line of the calculator, for after a click or a drag on the graph took it away.
    static async Task EnterList(CancellationToken token)
    {
        if (await Task.Run(UiaScanner.IsInPageField, token)) return;
        var end = (await Task.Run(UiaScanner.GraphLines, token)).LastOrDefault();
        if (end.Field == null || !await Arrive(end.Field, token)) throw new SayException("The cursor isn't in Desmos's list. Click a line there and ask again.");
    }

    /// Puts the cursor in the line Capsay wrote, and in no other: the rest are the person's own.
    async Task EnterLastLine(CancellationToken token)
    {
        var gone = new SayException("I can't find the graph I made any more, so I changed nothing. Say the whole new one and I'll add it.");
        if (lastLine is not { } mine) throw gone;
        bool IsIt(string held) => GraphChange.Reads(held, LastFormula ?? "") || mine.Was is { } was && GraphChange.Reads(held, was);
        if (await Task.Run(UiaScanner.GraphLine, token) is { } at && GraphChange.Line(at) is { } here && here.Number == mine.Number && (here.Held.Length == 0 || IsIt(here.Held))) return;
        // A line above it may have gone, and its number changed.
        var lines = (await Task.Run(UiaScanner.GraphLines, token)).Where(l => GraphChange.Line(l.Name) is { } x && IsIt(x.Held)).ToList();
        if (lines.Count == 0) throw gone;
        var line = lines.FirstOrDefault(l => GraphChange.Line(l.Name)!.Value.Number == mine.Number);
        if (!await Arrive(line.Field ?? lines[^1].Field, token)) throw gone;
    }

    static async Task<bool> Arrive(AutomationElement field, CancellationToken token)
    {
        await Task.Run(() => UiaScanner.SetFocus(field), token);
        for (int i = 0; i < 10; i++)
        {
            await Task.Delay(60, token);
            if (await Task.Run(UiaScanner.IsInPageField, token)) return true;
        }
        return false;
    }

    async Task NoteLine(string? was, CancellationToken token) =>
        lastLine = await Task.Run(UiaScanner.GraphLine, token) is { } name && GraphChange.Line(name) is { } line ? (line.Number, was) : null;

    /// Writes over the formula Capsay graphed last.
    public async Task<string> ChangeGraph(string formula, CancellationToken token)
    {
        if (!OnDesmos() || Shortcut.Parse(["ctrl", "a"]) is not { } all) throw new SayException("Desmos isn't in front, so I didn't change the graph.");
        await EnterLastLine(token);
        InputHold.Check(token);
        if (!InputInjector.Press(all)) throw new SayException($"I couldn't press {all.Label}.");
        await Task.Delay(120, token);
        InputHold.Check(token);
        var was = LastFormula;
        await new PasteManager().Paste(formula);
        LastFormula = formula;
        await Task.Delay(600, token);
        await NoteLine(was, token);
        return $"Changed the graph to {SpokenMath.Readable(formula)}";
    }

    /// Types a formula into Desmos by pasting it, so fractions and powers come out as maths.
    /// On the calculator already, it goes on a new line under the others.
    public async Task<string> Graph(string formula, CancellationToken token)
    {
        if (OnDesmos() && Shortcut.Parse(["enter"]) is { } enter)
        {
            // Return only starts a new line here, so there is nothing to ask about.
            await EnterList(token);
            InputHold.Check(token);
            if (!InputInjector.Press(enter)) throw new SayException($"I couldn't press {enter.Label}.");
        }
        else
        {
            await Run(PcAction.Browsing("https://www.desmos.com/calculator", null, null)!, token);
            await ScreenSettle.WaitForDesmos(3500, token); // the calculator loads and puts the cursor on line 1
        }
        token.ThrowIfCancellationRequested();
        InputHold.Check(token);
        await new PasteManager().Paste(formula);
        LastFormula = formula;
        await Task.Delay(600, token);
        await NoteLine(null, token);
        return $"Graphed {SpokenMath.Readable(formula)} in Desmos";
    }

    /// Saved in Pictures, under Screenshots, where the system puts its own.
    public async Task<string> Screenshot(Rect? area, CancellationToken token)
    {
        await Task.Delay(400, token); // let a page finish drawing
        var picture = await Task.Run(() => Convert.FromBase64String(ScreenGrab.Jpeg(area, null, int.MaxValue)), token);
        try
        {
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "Screenshots");
            Directory.CreateDirectory(folder);
            await using var file = new FileStream(Path.Combine(folder, $"Screenshot {DateTime.Now:yyyy-MM-dd HH.mm.ss}.jpg"), FileMode.CreateNew);
            await file.WriteAsync(picture, token);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw new SayException("I took the screenshot but couldn't save it to Pictures."); }
        return "Took a screenshot and saved it in Pictures, under Screenshots";
    }

    // Apps and pages

    /// "downloads folder" -> "Downloads". Null when the words aren't one of the person's folders.
    public static string? Folder(string name)
    {
        var word = System.Text.RegularExpressions.Regex.Replace(name.ToLowerInvariant(), @"\s*folder$", "");
        return word is "downloads" or "documents" or "desktop" or "pictures" ? char.ToUpperInvariant(word[0]) + word[1..] : null;
    }

    async Task<string> OpenApp(string name, CancellationToken token)
    {
        if (Folder(name) is { } folder)
        {
            var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), folder);
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            return $"Opened {folder}";
        }
        if (AppFinder.Running(name) is { } running && running.MainWindowHandle != IntPtr.Zero)
        {
            var hWnd = running.MainWindowHandle;
            var shown = AppFinder.DisplayName(running);
            BringToFront(hWnd);
            await ForegroundApp.WaitUntilInFront(f => f.Pid == running.Id, token);
            return $"Switched to {shown}";
        }
        var app = AppFinder.Installed(name);
        if (app == null)
        {
            // "Open YouTube": the model sometimes takes a site for an app.
            if (Sites.TryGetValue(Text.Key(name), out var site)) return await Browse(new Uri(site), name, token);
            throw new NoAppException(name);
        }
        var before = Native.GetForegroundWindow();
        AppFinder.Launch(app);
        await ForegroundApp.WaitUntilInFront(f => f.Window != before && !f.IsSelf && f.Process != "explorer" || Text.Key(f.Name).Contains(Text.Key(app.Name)), token);
        return $"Opened {app.Name}";
    }

    /// Windows lets an app bring another forward only right after input; a tap of Alt counts.
    public static void BringToFront(IntPtr hWnd)
    {
        if (Native.IsIconic(hWnd)) Native.ShowWindow(hWnd, Native.SW_RESTORE);
        InputInjector.Tap(Native.VK_MENU);
        Native.SetForegroundWindow(hWnd);
    }

    /// Opens in the default browser, so it works whichever browser a person uses.
    async Task<string> Browse(Uri url, string label, CancellationToken token, bool reuse = true)
    {
        // Already on that site in the browser the person was in: use that tab.
        if (reuse && AppWatcher.ForReading is { IsBrowser: true } open)
        {
            BringToFront(open.Window);
            await ForegroundApp.WaitUntilInFront(f => f.Window == open.Window, token);
            if (await Task.Run(() => TabReuse.Try(open.Window, url, label, ActionEngine.SturdyNow && TaskGoal != null), token)) return $"Opened {label} in {open.Name}";
        }
        var before = Native.GetForegroundWindow();
        // "Open Edge, then go to CNN" stays in Edge: the browser in front, else the default one.
        var started = false;
        if (ForegroundApp.Current() is { IsSelf: false } front ? front.IsBrowser : AppWatcher.ForReading is { IsBrowser: true })
            try
            {
                var inFront = ForegroundApp.Current() is { IsSelf: false } now ? now : AppWatcher.ForReading!;
                using var running = Process.GetProcessById((int)inFront.Pid);
                if (running.MainModule?.FileName is { } exe) started = Process.Start(new ProcessStartInfo(exe) { ArgumentList = { url.AbsoluteUri } }) != null;
            }
            catch { }
        try { if (!started) Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true }); }
        catch { throw new SayException("No web browser is set up on this PC."); }
        await ForegroundApp.WaitUntilInFront(f => f.IsBrowser && (f.Window != before || true), token);
        var browser = ForegroundApp.Current();
        return browser != null && browser.IsBrowser ? $"Opened {label} in {browser.Name}" : $"Opened {label}";
    }

    // Reading

    /// Text of the front window. Refuses system prompts, password managers and Capsay itself.
    public async Task<PageReader.Page> ReadFront(CancellationToken token, bool whole = false)
    {
        // The app the person was in, even if Capsay's panel has just taken focus.
        var app = AppWatcher.ForReading ?? throw new SayException("No app is in front.");
        if (app.IsSelf) throw new SayException("Click the window you want me to read first.");
        if (ActionPolicy.OffLimits.Contains(app.Process) || ActionPolicy.Sensitive.Contains(app.Process))
            throw new SayException($"I don't read {app.Name}.");
        PageReader.Page? page = null;
        for (int i = 0; i < (app.IsChromium ? 10 : 2); i++)
        {
            token.ThrowIfCancellationRequested();
            page = await Task.Run(() => PageReader.Read(app.Window, whole), token);
            if (page != null && (!app.IsBrowser || page.Text.Length > 200)) return page;
            await Task.Delay(300, token);
        }
        return page ?? throw new SayException($"I couldn't read any text in {app.Name}.");
    }

    /// Searches Google and waits for that search's own results page to be readable.
    public async Task<PageReader.Page> LookUp(string words, CancellationToken token)
    {
        if (PcAction.Browsing(null, words, "google") is not PcAction.Browse search) throw new SayException("No web browser is set up on this PC.");
        // Where the person was, to go back there once the answer is read.
        var before = AppWatcher.ForReading;
        await Browse(search.Url, search.Label, token, reuse: false); // closed again afterwards, so never the person's tab
        var app = Front();
        try
        {
            int last = 0;
            for (int i = 0; i < 26; i++)
            {
                token.ThrowIfCancellationRequested();
                await Task.Delay(350, token);
                var page = await Task.Run(() => PageReader.Read(app.Window), token);
                if (page == null || page.Text.Length <= 300) continue;
                // The address bar may not be readable; the page title then has to do.
                if (page.Url.Length > 0 && !IsResults(page.Url, words)) continue;
                if (page.Text.Length == last) return page; // stopped growing: it has loaded
                last = page.Text.Length;
            }
            throw new SayException("I opened a Google search but couldn't read the results.");
        }
        finally { _ = CloseSearch(words, app, before); } // the search tab is only for reading the answer
    }

    /// Closes the search tab Capsay opened, only if it is still the tab in front (the person may
    /// have clicked a result or switched tabs; then it is theirs), and goes back to the app they were in.
    static async Task CloseSearch(string words, ForegroundApp browser, ForegroundApp? before)
    {
        try
        {
            if (ForegroundApp.Current()?.Window != browser.Window) return;
            var page = await Task.Run(() => PageReader.Read(browser.Window));
            if (page == null || !IsResults(page.Url, words) || Shortcut.Parse(["ctrl", "w"]) is not { } close) return;
            InputHold.Check();
            InputInjector.Press(close);
            if (before != null && before.Pid != browser.Pid && Native.IsWindow(before.Window))
            {
                await Task.Delay(120);
                BringToFront(before.Window);
            }
        }
        catch (Exception e) { Log.Error("closing the search tab: " + e.Message); }
    }

    /// The tab in front is this search, not whatever was open before.
    public static bool IsResults(string url, string words)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u)) return false;
        if (!(u.Host == "google.com" || u.Host.EndsWith(".google.com")) || u.AbsolutePath != "/search") return false;
        var q = System.Web.HttpUtility.ParseQueryString(u.Query)["q"];
        return q != null && Text.Normalize(q) == Text.Normalize(words);
    }

    // Checking

    static ForegroundApp Front() => ForegroundApp.Current() ?? throw new SayException("No app is in front.");

    async Task<ActionContext> Context(ForegroundApp app, string elementText)
    {
        var focus = await Task.Run(UiaScanner.FocusNow);
        return new ActionContext
        {
            Process = app.Process, AppName = app.Name, IsBrowser = app.IsBrowser || app.IsChromium,
            FocusedRole = focus.Role, FocusedIsSearch = ActionEngine.SturdyNow && focus.IsSearch, FocusedIsSecure = focus.IsSecure, ElementText = elementText, TaskGoal = TaskGoal, FocusedText = focus.Name, HumanCheck = TaskGoal != null && HumanCheck, KeepsFiles = ActionEngine.Performing,
        };
    }

    bool approvalAsked; // the last Approve put a question up

    /// Applies the policy now, and makes sure nothing changed while the question was up.
    async Task<ActionContext> Approve(PcAction action, string elementText, CancellationToken token)
    {
        var app = Front();
        if (app.IsSelf) throw new SayException("Click the app you want first: Capsay's panel is in front.");
        approvalAsked = false;
        var before = await Context(app, elementText);
        switch (ActionPolicy.Decide(action, before))
        {
            case ActionPolicy.Verdict.Refuse refuse: throw new SayException(refuse.Why);
            case ActionPolicy.Verdict.Confirm confirm:
                approvalAsked = true;
                if (!await Confirm(confirm.Question, action.TopicFor(before.AppName))) throw new SayException("Cancelled");
                var after = await Context(Front(), elementText);
                if (after.Process != before.Process || after.FocusedIsSecure != before.FocusedIsSecure
                    || ActionPolicy.Decide(action, after) is ActionPolicy.Verdict.Refuse) throw new SayException("You switched apps, so I stopped.");
                break;
        }
        token.ThrowIfCancellationRequested();
        if (Front().Pid != app.Pid) throw new SayException("You switched apps, so I stopped.");
        return before;
    }

    // Clicking

    /// Brings that site's tab, or that browser, to the front before a click.
    async Task Show(string place, CancellationToken token)
    {
        var browser = ForegroundApp.Current() is { IsBrowser: true } now ? now : AppWatcher.ForReading is { IsBrowser: true } last ? last : null;
        if (Sites.TryGetValue(Text.Key(place), out var site))
        {
            if (browser != null)
            {
                BringToFront(browser.Window);
                await ForegroundApp.WaitUntilInFront(f => f.Window == browser.Window, token);
                if (await Task.Run(() => TabReuse.Show(browser.Window, new Uri(site), place), token)) return;
            }
            await Browse(new Uri(site), place, token);
            return;
        }
        if (!place.EndsWith("browser")) await OpenApp(place, token);
        else if (browser != null) BringToFront(browser.Window);
    }

    async Task<string> Click(string spoken, CancellationToken token)
    {
        var label = spoken;
        // "A Minecraft video on YouTube", "Sign in on Edge": where to look first, and what's left to click.
        var other = System.Text.RegularExpressions.Regex.Match(spoken,
            @"^(?i)(.+?)\s+(?:on|in)\s+(youtube|gmail|google|amazon|netflix|reddit|github|twitch|wikipedia|opera gx|opera|edge|firefox|google chrome|chrome|the browser|my browser)$");
        if (other.Success)
        {
            await Show(other.Groups[2].Value.ToLowerInvariant(), token);
            label = other.Groups[1].Value;
        }
        var app = Front();
        // Refuse off-limits apps before reading anything from them.
        if (ActionPolicy.Decide(new PcAction.Click(label), new ActionContext { Process = app.Process }) is ActionPolicy.Verdict.Refuse refuse) throw new SayException(refuse.Why);
        if (app.IsSelf) throw new SayException("Click the app you want first: Capsay's panel is in front.");

        UiaScanner.Match? match = null;
        var clock = Stopwatch.StartNew();
        var limit = TimeSpan.FromSeconds(app.IsChromium ? 5 : 1.5); // pages and web trees take a moment to appear
        int tries = 0;
        while (match == null && (tries == 0 || clock.Elapsed < limit))
        {
            token.ThrowIfCancellationRequested();
            var result = await Task.Run(() => UiaScanner.Find(label, app.Window), token);
            // Until the page has appeared, a match can only be one of the browser's own buttons.
            match = app.IsBrowser && !result.sawWeb && clock.Elapsed < limit ? null : result.match;
            tries++;
            if (match == null) await Task.Delay(250, token);
        }
        if (match == null) throw new NotFoundException(label, app.Name);

        await Approve(new PcAction.Click(label), match.IsVideo ? "" : match.Text, token);
        // The page may have shifted while a question was up: the element must still be there and still say the same.
        var target = match;
        if (approvalAsked)
        {
            var again = (await Task.Run(() => UiaScanner.Find(label, app.Window), token)).match;
            if (again == null || again.Text != match.Text) throw new SayException("That moved, so I stopped.");
            target = again;
        }
        else
        {
            // Nothing was asked, so no time has passed: only where it is now is read again.
            try { target = match with { Box = await Task.Run(() => match.Element.Current.BoundingRectangle, token) }; }
            catch (Exception e) when (e is not OperationCanceledException) { throw new SayException("That moved, so I stopped."); }
        }

        var done = $"Clicked \"{Text.Brief(target.Display)}\"";
        await ShowCursor(target.Box);
        InputHold.Check(token);
        if (!ActionPolicy.IsTextRole(target.Role) && await Task.Run(() => UiaScanner.Invoke(target.Element), token)) return done;
        await PointerClick(target, app, token);
        return done;
    }

    static Task ShowCursor(System.Windows.Rect box) =>
        box.Width >= 1 && box.Height >= 1 ? InputInjector.ShowCursorAt((int)(box.X + box.Width / 2), (int)(box.Y + box.Height / 2)) : Task.CompletedTask;

    // Task steps

    /// Clicks a control the task loop picked from the screen, under the same rules as a spoken click.
    public async Task<string> Press(UiaScanner.TaskNode node, ForegroundApp app, CancellationToken token)
    {
        var label = node.Labels.FirstOrDefault() ?? "";
        if (ActionPolicy.Decide(new PcAction.Click(label), new ActionContext { Process = app.Process }) is ActionPolicy.Verdict.Refuse refuse) throw new SayException(refuse.Why);
        await Approve(new PcAction.Click(label), string.Join(" | ", node.Labels), token);
        var done = $"Clicked \"{Text.Brief(label)}\"";
        // Pressed directly where that works (the real pointer never moves; Capsay's cursor shows where).
        // Chromium pages often ignore it, so they get a real click, and the pointer is put back.
        await ShowCursor(node.Box);
        InputHold.Check(token);
        if (node.Element != null && !app.IsChromium && !ActionPolicy.IsTextRole(node.Role) && await Task.Run(() => UiaScanner.Invoke(node.Element), token)) return done;
        await PointerClick(new UiaScanner.Match(node.Element!, node.Role, string.Join(" | ", node.Labels), label, 0, node.Box), app, token);
        return done;
    }

    /// Opens a link's own address, after the same question a click on it would get.
    public async Task<string> Follow(UiaScanner.TaskNode node, Uri url, CancellationToken token)
    {
        var label = node.Labels.FirstOrDefault() ?? "";
        await Approve(new PcAction.Click(label), string.Join(" | ", node.Labels), token);
        await Run(new PcAction.Browse(url, url.Host), token);
        return $"Opened \"{Text.Brief(label)}\"";
    }

    /// Puts text into a field the task loop picked: focused directly, a native field gets its value
    /// set in one go and checked, a web field is typed into (pages often ignore a value set from outside).
    void SparesNames(System.Windows.Automation.AutomationElement field)
    {
        var parents = new List<string>();
        var old = "";
        try
        {
            // A safety rule, for every model.
            if (field.Current.ControlType != System.Windows.Automation.ControlType.Edit) return;
            if (field.TryGetCurrentPattern(System.Windows.Automation.ValuePattern.Pattern, out var pattern)) old = ((System.Windows.Automation.ValuePattern)pattern).Current.Value ?? "";
            var at = System.Windows.Automation.TreeWalker.ControlViewWalker.GetParent(field);
            for (var i = 0; i < 6 && at != null; i++)
            {
                if (at.Current.ControlType == System.Windows.Automation.ControlType.Document) return; // a web page
                parents.Add(at.Current.ControlType.ProgrammaticName.Split('.')[^1].ToLowerInvariant());
                at = System.Windows.Automation.TreeWalker.ControlViewWalker.GetParent(at);
            }
        }
        catch { return; }
        if (ActionPolicy.IsSomeonesName(old, written, parents, TaskGoal ?? "")) throw new SayException("That box is the name of a folder or file in a list, not a place to write, so nothing was typed. Press the New button, then type in the big empty page.");
    }

    public async Task<string> Fill(UiaScanner.TaskNode node, string text, ForegroundApp app, CancellationToken token, Func<Task>? ready = null)
    {
        var name = Text.Brief(node.Labels.FirstOrDefault() ?? "the field");
        if (node.IsPassword) throw new SayException("I don't type into password fields.");
        if (!node.InWeb && node.Element != null) await Task.Run(() => SparesNames(node.Element), token);
        var focused = node.Element != null && await Task.Run(() =>
        {
            try { node.Element.SetFocus(); return node.Element.Current.HasKeyboardFocus; } catch { return false; }
        }, token);
        if (!focused) await Press(node, app, token);
        await Task.Delay(30, token);
        if (ready != null) await ready();
        await Approve(new PcAction.TypeText(text), "", token); // judged against the field now focused: never a password field
        if (ready != null && !node.InWeb && node.Role is "document" or "edit" && ActionPolicy.Documents.Contains(app.Process))
        {
            switch (ActionPolicy.FillingFor(text, node.Value ?? "", written, TaskGoal ?? ""))
            {
                case ActionPolicy.Filling.Already: throw new SayException("Those words are already written there, so nothing was typed. Do the next step, or reply done.");
                case ActionPolicy.Filling.NeedsNew: throw new SayException("This one already has words in it, so nothing was typed. Make a new one first, with its New button or the keys ctrl and n, then type.");
                case ActionPolicy.Filling.Append:
                    InputHold.Check(token);
                    if (Shortcut.Parse(["ctrl", "end"]) is { } end) InputInjector.Press(end);
                    await InputInjector.Type("\n" + text, token);
                    written = node.Value + text;
                    return $"Typed \"{Text.Brief(text)}\" at the end of what was there";
                default: written = text; break;
            }
        }
        if (node.Element != null && !node.InWeb && ActionPolicy.IsTextRole(node.Role) && await Task.Run(() =>
            {
                try
                {
                    if (!node.Element.TryGetCurrentPattern(ValuePattern.Pattern, out var p) || ((ValuePattern)p).Current.IsReadOnly) return false;
                    InputHold.Check(token);
                    ((ValuePattern)p).SetValue(text);
                    return ((ValuePattern)p).Current.Value == text;
                }
                catch { return false; }
            }, token))
            return $"Typed \"{Text.Brief(text)}\" into {name}";
        // Replace what the field held rather than adding to it.
        InputHold.Check(token);
        if (!string.IsNullOrEmpty(node.Value) && Shortcut.Parse(["ctrl", "a"]) is { } all) InputInjector.Press(all);
        await InputInjector.Type(text, token);
        return $"Typed \"{Text.Brief(text)}\" into {name}";
    }

    /// Clicks a spot: a word text recognition found, or a point the model picked in the screen
    /// picture. `label` is what is there, so a "Send" or "Delete" under the point still asks first.
    public async Task<string> ClickPoint(System.Windows.Point point, string label, ForegroundApp app, CancellationToken token)
    {
        await Approve(new PcAction.Click(label), label, token);
        var p = new Native.POINT { X = (int)point.X, Y = (int)point.Y };
        SetPanelClickThrough(true);
        try
        {
            await Task.Delay(30, token);
            await Uncover(p, app, token);
            await InputInjector.Click(p.X, p.Y);
            await Task.Delay(120, token);
        }
        finally { SetPanelClickThrough(false); }
        return label == "that spot" ? "Clicked there" : $"Clicked \"{Text.Brief(label)}\"";
    }

    public async Task<string> Scroll(bool down, ForegroundApp app, CancellationToken token)
    {
        var frame = Native.FrameOf(app.Window);
        if (frame.Width <= 0) throw new SayException("No app is in front.");
        SetPanelClickThrough(true);
        try { await InputInjector.Scroll(frame.Left + frame.Width / 2, frame.Top + frame.Height / 2, down); }
        finally { SetPanelClickThrough(false); }
        token.ThrowIfCancellationRequested();
        return down ? "Scrolled down" : "Scrolled up";
    }

    /// Something lies over the spot: Capsay brings the app's own window forward once, then looks again.
    static async Task Uncover(Native.POINT at, ForegroundApp app, CancellationToken token)
    {
        bool Clear() => Native.ProcessOf(Native.GetAncestor(Native.WindowFromPoint(at), Native.GA_ROOT)) == app.Pid;
        if (Clear()) return;
        if (ActionEngine.SturdyNow)
        {
            BringToFront(app.Window);
            for (int i = 0; i < 6; i++) { await Task.Delay(250, token); if (Clear()) return; }
        }
        throw new SayException("Another window is covering that.");
    }

    async Task PointerClick(UiaScanner.Match target, ForegroundApp app, CancellationToken token)
    {
        var box = target.Box;
        var frame = Native.FrameOf(app.Window);
        bool Visible(System.Windows.Rect r) => r.Width >= 1 && r.Height >= 1
            && r.X + r.Width / 2 >= frame.Left && r.X + r.Width / 2 <= frame.Right && r.Y + r.Height / 2 >= frame.Top && r.Y + r.Height / 2 <= frame.Bottom;
        if (!Visible(box) && target.Element != null)
        {
            await Task.Run(() =>
            {
                try { if (target.Element.TryGetCurrentPattern(ScrollItemPattern.Pattern, out var p)) ((ScrollItemPattern)p).ScrollIntoView(); } catch { }
            }, token);
            await Task.Delay(300, token);
            try { box = await Task.Run(() => target.Element.Current.BoundingRectangle, token); } catch { }
            // Still out of view (web pages often ignore that request): scroll toward it, a screenful at a time.
            for (int tries = 0; !Visible(box) && tries < 4 && box.Height >= 1; tries++)
            {
                SetPanelClickThrough(true);
                try { await InputInjector.Scroll(frame.Left + frame.Width / 2, frame.Top + frame.Height / 2, box.Y + box.Height / 2 > frame.Bottom); }
                finally { SetPanelClickThrough(false); }
                await Task.Delay(150, token);
                try { box = await Task.Run(() => target.Element.Current.BoundingRectangle, token); } catch { break; }
            }
        }
        if (!Visible(box)) throw new SayException("That's off screen.");
        var point = new Native.POINT { X = (int)(box.X + box.Width / 2), Y = (int)(box.Y + box.Height / 2) };
        // Capsay's own panel may sit on top; let the click through it, never onto it.
        SetPanelClickThrough(true);
        try
        {
            await Task.Delay(30, token);
            await Uncover(point, app, token);
            if (Front().Pid != app.Pid) throw new SayException("You switched apps, so I stopped.");
            await InputInjector.Click(point.X, point.Y);
            await Task.Delay(120, token);
        }
        finally { SetPanelClickThrough(false); }
    }
}

/// No installed app has that name.
sealed class NoAppException(string name) : SayException($"I couldn't find an app called {name}.")
{
    public string Name { get; } = name;
}

/// A control named in a step isn't on screen (often it hasn't loaded yet).
sealed class NotFoundException(string label, string app) : SayException($"I couldn't find \"{label}\" in {app}.");
