using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Windows;

namespace Capsay;

/// Works toward a goal one step at a time, like a person at the PC: look at the screen, do one
/// thing, look again. Runs on the local model; the screen picture and text go only to Ollama.
/// Lives on the UI thread; UI Automation work goes to the thread pool.
sealed class TaskAgent(ActionExecutor executor, OllamaModel model, bool sees)
{
    sealed record Step(string Text, bool Failed);

    /// What the overlay should show before a step runs: where (physical pixels), and in words.
    public Action<string, Rect?> OnStep = (_, _) => { };
    /// Each finished step, for the chat.
    public Action<string, bool> OnDone = (_, _) => { };
    /// The task needs the person (a bot check): pause and tell them.
    public Action<string> OnNeedsPerson = _ => { };
    /// Which part of the job this is, of how many, and which step since it began. How many steps are left isn't known.
    public Action<int, int, int> OnProgress = (_, _, _) => { };
    int stepNumber;

    /// Performance has its own instructions and checks; every other model keeps the ones it was tested with.
    readonly bool tuned = ActionEngine.UsesTools(model);
    /// Checks in code that both of Capsay's models get.
    readonly bool sturdy = ActionEngine.Sturdy(model);
    string BaseText => tuned ? TunedPrompt : sturdy ? Prompt + Sums : Prompt;
    string SystemText => (Extras?.AddedTo(BaseText) ?? BaseText) + (sees ? Seeing : "");
    /// Steps offered only to the jobs that need them, so every other job reads the same instructions as before.
    /// In a job of several parts, only the part being done: told of them all, the model did the whole job in part one, then again.
    TaskExtras? Extras => sturdy && whole.Length > 0 ? Offered() : null;
    TaskExtras Offered()
    {
        var extras = new TaskExtras(parts.Count > 1 ? parts[partIndex] : whole, whole);
        return derivativeLeft && extras.Derivative ? new TaskExtras(parts.Count > 1 ? parts[partIndex] : whole, whole) { OnlyDerivative = true } : extras;
    }
    /// The model graphed the formula and then asked for it again: only its derivative is left.
    bool derivativeLeft;
    bool tookScreenshot;
    /// The kinds of step tried in this part and in the whole job, those that failed last time, and those already chosen: the other formulas.
    readonly HashSet<string> tried = [], everTried = [], failedKinds = [];
    readonly Queue<JsonObject> queue = new();
    bool Derived => ownDone.Any(d => d.Contains("{dx}"));
    /// The next stage of a job made only of graphs and a screenshot; "" when none is left, null when it isn't such a job.
    string? Stage => Extras?.Stages is { } stages ? stages.FirstOrDefault(s => (!tried.Contains(s) || failedKinds.Contains(s)) && !(s == "derivative" && Derived)) ?? "" : null;
    /// The next step, when Capsay can tell without asking a model.
    string? Known()
    {
        if (failedKinds.Count > 0) return null;
        if (queue.TryDequeue(out var next)) return next.ToJsonString();
        var extras = Extras!;
        switch (Stage)
        {
            case "graph" when extras.Formulas is { } all:
                foreach (var f in all.Skip(1)) queue.Enqueue(new JsonObject { ["do"] = "graph", ["formula"] = f });
                return new JsonObject { ["do"] = "graph", ["formula"] = all[0] }.ToJsonString();
            case "derivative" when (extras.OfLast || extras.OfSame) && executor.LastFormula is { } last && !last.Contains("{dx}") && (extras.OfLast || !last.Replace("y=", "").Contains('=')):
                return new JsonObject { ["do"] = "derivative", ["of"] = last }.ToJsonString();
            case "screenshot": return new JsonObject { ["do"] = "screenshot" }.ToJsonString();
        }
        return null;
    }
    /// Steps of this job that a change to it leaves as they are, for the part that starts over.
    readonly HashSet<string> stands = [];
    /// The one graph made so far was of the wrong formula: the right one takes its line.
    bool overwrites;

    /// "Skip the screenshot" keeps the graph; another formula makes the derivative and the picture out of date.
    void KeepWhatStands(string old, string now)
    {
        static HashSet<string>? Wanted(string goal) => new TaskExtras(goal).Formulas is { } all
            ? all.Select(f => TaskExtras.OwnStep(new JsonObject { ["do"] = "graph", ["formula"] = f })).OfType<string>().ToHashSet() : null;
        var graphs = ownDone.Where(d => d != "screenshot" && !d.Contains("{dx}")).ToHashSet();
        var before = Wanted(old);
        var after = Wanted(now);
        stands.Clear();
        var same = after != null ? before != null && before.SetEquals(after) : before == null && SpokenMath.Numbers(old).SetEquals(SpokenMath.Numbers(now));
        if (same || !new TaskExtras(now).Graph)
        {
            if (graphs.Count > 0 && after?.IsSubsetOf(graphs) != false) stands.Add("graph");
            if (tookScreenshot) stands.Add("screenshot");
            return;
        }
        overwrites = graphs.Count == 1 && !Derived && after?.Count == 1;
        ownDone.RemoveWhere(d => !(graphs.Contains(d) && after?.Contains(d) == true));
        if (ownDone.Count > 0 && after!.IsSubsetOf(ownDone)) stands.Add("graph");
        tookScreenshot = false;
    }

    /// Graphs and screenshots made in this job.
    readonly HashSet<string> ownDone = [];
    /// Clicking a sum in digit by digit, Speed lost its place; after a search it kept clicking around.
    const string Sums = "\n\nIn Calculator, never click the digits: type the whole sum at once, without id, using * and / and ending with an equals sign, then read the result on the next screen.\nA search is done once its results show, whatever they are. Open one only if the goal asks.";
    /// Everything the screens have shown in this job, to check typed details against.
    string seen = "";
    /// Any part of this job has done something beyond opening an app.
    bool didEver;

    readonly List<Step> steps = [];
    const int MaxSteps = 25;
    /// One step may not hold the task up longer than this.
    static readonly TimeSpan StepLimit = TimeSpan.FromSeconds(3);

    /// Whether this task has actually put something in the cart.
    bool addedToCart;
    bool wantsLook, lastFailed;
    int failStreak;

    bool LastFailed
    {
        get => lastFailed;
        set { lastFailed = value; failStreak = value ? failStreak + 1 : 0; }
    }

    string whole = "";
    List<string> parts = [];
    int partIndex, stepsTaken;

    abstract record Outcome
    {
        public sealed record Done(string Say) : Outcome;
        public sealed record Stopped(string Why) : Outcome;
        public sealed record Turned(string Goal) : Outcome;
    }

    sealed class StepTookTooLong : Exception;

    /// Returns what to tell the person at the end.
    public async Task<string> Run(string goal, CancellationToken token)
    {
        whole = goal;
        if (tuned && ActionPolicy.AsksToDeleteFiles(goal)) return ActionPolicy.KeepsFiles;
        // A task that names a site starts on that site, opened directly: left to the model, it
        // clicked around the browser's start page instead.
        if (Site(goal) is { } url)
        {
            var app = AppWatcher.ForReading;
            var here = app != null && app.IsBrowser ? await Task.Run(() => UiaScanner.BrowserUrl(UiaScanner.Window(app.Window)!), token) : "";
            // A shopping job goes straight to the item's search results: clicking the search box drops
            // down recent searches and ads, and one of those put a headset in the cart.
            var search = SearchPage(goal);
            if (search != null || !here.Contains(url.Host))
            {
                var name = search != null ? $"search results for “{search.Value.Item}”" : url.Host;
                OnStep($"Opening {name}", null);
                var done = await executor.Run(new PcAction.Browse(search?.Url ?? url, name), token);
                steps.Add(new Step(done + (search == null ? ". The site is open now." : ". The results are showing: don't search again, click Add to cart under the right item."), false));
                OnDone(done, false);
                await ScreenSettle.Wait("open_url", ScreenSettle.Area(Native.GetForegroundWindow()), token);
            }
            // "Go to Amazon and add batteries to my cart": Capsay opened Amazon itself, so the model
            // gets only the rest. Given the whole sentence, it took "go to Amazon" as the job and stopped.
            whole = AfterOpening(goal);
        }
        parts = sturdy && new TaskExtras(whole).Stages != null ? [whole] : await Plan(whole, token);
        var last = "Done.";
        for (int i = 0; i < parts.Count; i++)
        {
            partIndex = i;
            var part = parts[i];
            if (sturdy && parts.Count > 1 && new TaskExtras(whole) is { } job)
            {
                // "Open Desmos" as a part of its own: graphing opens it. Sending the screenshot is said at the end, not tried.
                if (i < parts.Count - 1 && job.OnlyOpens(part)) continue;
                if (job.WantsSending && tookScreenshot && new TaskExtras(part, whole).OnlySends) continue;
            }
            if (parts.Count > 1) { OnProgress(i + 1, parts.Count, stepNumber); OnStep(part, null); }
            // "In Outlook, email Mom ...": start the part in that app rather than leave it to the model.
            if (parts.Count > 1 && PartApp(part) is { } partApp) { if (Extras?.Covers(partApp) != true) await StartIn(partApp, token); }
            // "Open Notepad and ...": left to the model, it clicked around the app that happened to be in front.
            else if (sturdy && FirstApp(part) is { } first && IsApp(first)) await SwitchTo(first, token);
            switch (await RunPart(part, token))
            {
                case Outcome.Done d:
                    last = d.Say;
                    if (parts.Count > 1) steps.Add(new Step($"Finished part {i + 1} ({part}): {d.Say}", false));
                    break;
                case Outcome.Stopped s:
                    return s.Why;
                case Outcome.Turned t:
                    if (sturdy) KeepWhatStands(whole, t.Goal);
                    whole = t.Goal;
                    addedToCart = false;
                    stepsTaken = 0;
                    parts = sturdy && new TaskExtras(whole).Stages != null ? [whole] : await Plan(whole, token);
                    i = -1;
                    break;
            }
        }
        if (sturdy && tookScreenshot && new TaskExtras(whole).WantsSending)
            last = last.TrimEnd('.', ' ') + ". I can't send pictures from this computer, so the screenshot is in Pictures, under Screenshots, for you to send.";
        return last;
    }

    async Task<Outcome> RunPart(string goal, CancellationToken token)
    {
        int failuresInARow = 0, repeats = 0, earlyDones = 0, blocked = 0, emptyDones = 0, falseClaims = 0, emptyCartDones = 0, missedSteps = 0;
        derivativeLeft = false;
        tried.Clear();
        tried.UnionWith(stands);
        everTried.UnionWith(stands);
        stands.Clear();
        failedKinds.Clear();
        queue.Clear();
        var lastAction = "";
        var failed = new Dictionary<string, int>();
        var didSomething = false; // beyond opening an app or waiting, in this part
        var lastError = "";
        var triedReady = false;
        int unseenNumbers = 0;
        var before = "";
        var idle = new Dictionary<string, int>(); // steps that changed nothing on this screen
        for (int round = 0; round < 15; round++)
        {
            if (++stepsTaken > MaxSteps) return new Outcome.Stopped("That was taking too many steps, so I stopped. Tell me what to do next.");
            await WaitIfPaused(token);
            if (turned is { } goalNow) { turned = null; return new Outcome.Turned(goalNow); }
            var clock = Stopwatch.StartNew();
            var screen = await Look(true, token);
            var readMs = clock.ElapsedMilliseconds;
            // A bot check is for a person: never clicked by Capsay. Hold the task until they've done it.
            int checks = 0;
            while (IsHumanCheck(screen))
            {
                if (++checks > 3) return new Outcome.Stopped("The “I am human” check is still there, so I stopped.");
                OnNeedsPerson("This site wants to know you're a person. Tick the box, then press Resume.");
                await WaitIfPaused(token);
                screen = await Look(true, token);
            }
            if (screen.SaysAddedToCart) addedToCart = true;
            var listed = string.Join("\n", screen.Controls.Select(c => c.Labels[0] + " " + (c.Value ?? "")));
            var now = $"{screen.Name}|{screen.Url}|{screen.Text}|{screen.Window}|{listed}";
            if (now != before) idle.Clear(); else if (lastAction.Length > 0 && !LastFailed) idle[lastAction] = idle.GetValueOrDefault(lastAction) + 1;
            before = now;
            seen += "\n" + screen.Text + "\n" + listed;
            if (seen.Length > 20_000) seen = seen[^20_000..];
            OnStep(screen.Picture == null ? "Thinking" : "Looking at the screen", null);
            var asked = Stopwatch.StartNew();
            // The right button already on screen needs no model. Tried once; if it fails, the model takes over.
            var button = !triedReady && !addedToCart && partIndex == parts.Count - 1
                ? ReadyCartButton(whole, screen.Controls, screen.Title, screen.Url) : null;
            triedReady |= button != null;
            // Nothing it asks for is left.
            if (button == null && Stage == "" && queue.Count == 0) return new Outcome.Done(steps.LastOrDefault(s => !s.Failed)?.Text ?? "Done.");
            // It can't stop, or say a step couldn't be done, before trying it.
            var mayStop = (didSomething || failuresInARow > 0) && Extras?.Untried(tried, Derived) != true;
            var known = button == null && Extras != null ? Known() : null;
            var reply = known ?? (button != null ? $"{{\"do\":\"click\",\"id\":{screen.Controls.IndexOf(button) + 1}}}" : Extras is { Alone: true } && failuresInARow < 2 ? await AskAlone(goal, mayStop, token) : await Ask(goal, screen, token));
            Log.Info($"task step read={readMs}ms model={asked.ElapsedMilliseconds}ms{(screen.Picture != null ? " picture" : "")}{(screen.Recognized ? " text_recognition" : "")}");
            await WaitIfPaused(token);
            if (turned != null) continue; // chosen for the job as it was
            if (((tuned ? Several(reply) : null) ?? Parse(reply)) is not { } step)
            {
                failuresInARow++;
                steps.Add(new Step("Replied with something that wasn't a step; reply with one JSON object", true));
                if (failuresInARow >= 3) return new Outcome.Stopped("I got stuck and stopped.");
                continue;
            }
            var kind = Str(step, "do") ?? "";
            if (step["items"] is JsonArray items)
            {
                foreach (var shape in items.OfType<JsonObject>().Where(s => s["a"] != null))
                    if (GraphShape.Equation(shape) is { } eq && SpokenMath.Written(eq) is { } key) executor.Shapes[key] = shape.ToJsonString();
                // Beyond the first, a formula has only numbers that were said.
                var all = items.OfType<JsonObject>().Where((item, i) => i == 0 || item["a"] != null || SpokenMath.Numbers(Str(item, "formula") ?? "").IsSubsetOf(SpokenMath.Numbers(whole)))
                    .Select(GraphShape.Equation).OfType<string>().ToList();
                foreach (var f in all.Skip(1)) queue.Enqueue(new JsonObject { ["do"] = "graph", ["formula"] = f });
                step = new JsonObject { ["do"] = "graph", ["formula"] = all.FirstOrDefault() ?? "" };
            }
            if (step["formula"] is JsonArray list)
            {
                // Beyond the first, a formula has only numbers that were said.
                var all = list.Select(f => f?.ToString() ?? "").Where((f, i) => i == 0 || SpokenMath.Written(f) != null && SpokenMath.Numbers(f).IsSubsetOf(SpokenMath.Numbers(whole))).ToList();
                foreach (var f in all.Skip(1)) queue.Enqueue(new JsonObject { ["do"] = "graph", ["formula"] = f });
                step["formula"] = all.FirstOrDefault() ?? "";
            }
            // "Its derivative" is of the formula Capsay graphed last, not of one the model came up with.
            if (kind is "derivative" or "graph" && (Extras?.OfLast == true || sturdy && new TaskExtras(whole).OfLast))
            {
                if (executor.LastFormula is not { } about) return new Outcome.Stopped("I'm not sure which formula you mean. Say it with the request, like “graph the derivative of x squared”.");
                if (about.Replace("y=", "").IndexOfAny(['=', '<', '>']) >= 0) return new Outcome.Stopped("The last graph isn't a y = function, so I can't graph its derivative.");
                if (!about.Contains("{dx}")) { step = new JsonObject { ["do"] = "derivative", ["of"] = about }; kind = "derivative"; }
            }
            if (kind == "done")
            {
                var say = Str(step, "say") is { Length: > 0 } s ? s : "Done.";
                // It typed "48*12", never pressed equals, and reported 576 from its own head.
                if (sturdy && UnseenNumber(say, whole + "\n" + seen) is { } number)
                {
                    if (++unseenNumbers <= 2)
                    {
                        steps.Add(new Step($"You said {number}, but that is not on the screen. Finish the job so the screen shows the result, then report what it shows.", true));
                        continue;
                    }
                    say += $" I couldn't see {number} on the screen to check it.";
                }
                // Small models use "done" to report progress ("Next, I'll add the event"). That isn't the end.
                if (partIndex == parts.Count - 1 && earlyDones < 2 && SoundsUnfinished(say))
                {
                    earlyDones++;
                    steps.Add(new Step($"You replied done, but said more is left (“{Cut(say, 140)}”). Done ends the whole task. Reply the next step instead.", true));
                    continue;
                }
                // Right after a failed step, "it worked" isn't something the screen showed.
                if (ClaimsSuccessAfterFailure(LastFailed, say))
                {
                    if (++falseClaims > 3) return new Outcome.Stopped($"I couldn't confirm that worked. The last step failed{(lastError.Length == 0 ? "" : ": " + lastError)}.");
                    steps.Add(new Step("Your last step failed, so nothing on screen shows the goal was reached yet. Try it again or another way; reply done only to say it couldn't be done.", true));
                    continue;
                }
                // "I took it", with nothing taken: what was asked for has to have been done, or said not to be.
                if (sturdy && (partIndex == parts.Count - 1 ? new TaskExtras(whole) : Extras)?.Missing(ownDone, tookScreenshot) is { } left
                    // "It wasn't available", said without trying: only a step that was tried can have failed.
                    && (!everTried.Contains(left.Kind) || ClaimsSuccessAfterFailure(true, say)))
                {
                    if (++missedSteps > 2) return new Outcome.Stopped(left.Spoken + ".");
                    steps.Add(new Step(left.Hint, true));
                    continue;
                }
                // A part (not the last) that only opened an app hasn't been done yet. Also for one-part
                // jobs that ask for more than opening something ("add ... to my cart").
                var onlyOpening = Regex.IsMatch(goal, @"(?i)\b(?:open|find|read|look|check|see|go to|switch to|launch)\b") && !TaskHint.AsksForMoreThanOpening(goal);
                // "Add 19.99 and 24.50": part one typed the whole sum, so the next parts have nothing left to do.
                if (!didSomething && emptyDones < (sturdy && didEver ? 1 : 2) && (parts.Count > 1 || TaskHint.AsksForMoreThanOpening(goal)) && !onlyOpening)
                {
                    emptyDones++;
                    steps.Add(new Step($"You replied done, but nothing has been done for this part yet besides opening or waiting. {(sturdy && didEver ? "If the screen shows an earlier part already did it, reply done again; if not, do" : "Do")} it now: {goal}", true));
                    continue;
                }
                // "Add ... to my cart" is done only once Add to Cart was really pressed, whatever the model says.
                if (partIndex == parts.Count - 1 && WantsCart(whole) && !addedToCart)
                {
                    if (++emptyCartDones > 2) return new Outcome.Stopped("I didn't add anything to your cart: I never got to press Add to Cart.");
                    steps.Add(new Step("Nothing has been added to the cart yet. Find an “Add to cart” button for the right item (scroll down if none is listed) and click it.", true));
                    continue;
                }
                return new Outcome.Done(say);
            }
            if (kind == "look")
            {
                // Asking twice in a row means the picture didn't help; carry on without it.
                if (wantsLook || screen.Picture != null) steps.Add(new Step("Looked at the screen", false));
                wantsLook = screen.Picture == null;
                continue;
            }
            // Opening the cart before anything is in it leads away from the item.
            if (WantsCart(whole) && !addedToCart && IsOpenCart(ClickedLabel(step, screen)))
            {
                if (++blocked >= 3) return new Outcome.Stopped("I didn't add anything to your cart: I couldn't find the Add to Cart button.");
                steps.Add(new Step("Don't open the cart: nothing has been added yet. Click “Add to cart” on the item (scroll down if needed).", true));
                continue;
            }
            // Never go further than asked: a task to fill a cart stops before the checkout.
            if (Overreach(step, screen, whole) is { } stop) return new Outcome.Stopped(stop);
            // A step that already failed isn't tried again as is: the model is asked for another way.
            var signature = Signature(step);
            if (failed.GetValueOrDefault(signature) >= 3) // a button that loads late gets two more tries
            {
                if (++blocked >= 3) return new Outcome.Stopped("I tried every way I could think of and couldn't get past that, so I stopped.");
                steps.Add(new Step($"You already tried {Describe(step)} and it failed, so it wasn't done again. Choose a different way: another control, a keyboard shortcut (ctrl+s saves, ctrl+w closes, enter submits), or reply done and explain the problem.", true));
                continue;
            }
            // Its own step again, already done: what this part asked for is there.
            if (TaskExtras.OwnStep(step) is { } own && ownDone.Contains(own))
            {
                if (kind == "graph" && !derivativeLeft && Extras is { Derivative: true } && !ownDone.Any(d => d.Contains("{dx}")))
                {
                    derivativeLeft = true;
                    steps.Add(new Step("That formula is graphed already. Now graph its derivative with derivative.", true));
                    continue;
                }
                if (didSomething && Extras?.Untried(tried, Derived) != true) return new Outcome.Done(steps.LastOrDefault(s => !s.Failed)?.Text ?? "Done.");
                if (kind != "screenshot")
                {
                    if (++blocked >= 4) return new Outcome.Stopped("I kept trying the same thing without getting further, so I stopped.");
                    steps.Add(new Step($"{Describe(step)} was already done in an earlier part, so it wasn't done again. Do what this part asks for.", true));
                    continue;
                }
            }
            // Click, wait, click, wait: each worked, and nothing came of it.
            if (sturdy && idle.GetValueOrDefault(signature) >= (kind == "wait" ? 2 : 1))
            {
                if (++blocked >= 4) return new Outcome.Stopped("I kept trying, but nothing changed on the screen, so I stopped.");
                steps.Add(new Step($"{Describe(step)} changed nothing on the screen, so it wasn't done again. That is not the way: use a different control or a keyboard shortcut, or reply done and say what you couldn't do.", true));
                continue;
            }
            // Equals again after a sum that ended with one works out the next: 576 turned into 6,912.
            if (sturdy && screen.App is { } calc && ActionPolicy.Calculators.Contains(calc.Process) && steps.LastOrDefault() is { Failed: false } sum
                && Regex.IsMatch(sum.Text, @"^Typed "".*=""") && IsEquals(step, screen))
            {
                if (++blocked >= 4) return new Outcome.Stopped("I kept trying, but nothing changed on the screen, so I stopped.");
                steps.Add(new Step("The sum is already worked out, so equals wasn't pressed again. The result is on the screen: reply done and say it.", true));
                continue;
            }
            // Nothing made up goes into a field: an email, time or number has to come from the goal or a screen.
            if (sturdy && InventedDetail(step, whole + "\n" + seen + "\n" + string.Join("\n", steps.Select(s => s.Text))) is { } invented)
            {
                if (++blocked >= 4) return new Outcome.Stopped($"I needed a detail I don't have, so I stopped before typing “{Text.Brief(invented)}”. Tell me what to put there.");
                steps.Add(new Step($"Not typed: “{invented}” is not in the goal or on any screen so far. Use the real one, or reply done and say what is missing.", true));
                continue;
            }
            // The same successful step twice in a row: its result is already on screen.
            repeats = signature == lastAction ? repeats + 1 : 0;
            if (repeats >= 2) return new Outcome.Stopped("I kept trying the same thing without getting further, so I stopped.");
            if (repeats == 1)
            {
                steps.Add(new Step($"You asked for {Describe(step)} again, but it was just done. Read the screen and do the next part of the goal.", true));
                continue;
            }

            if (kind == "batch")
            {
                try
                {
                    var batch = TaskBatch.Parse(step);
                    var (done, problem) = await RunBatch(batch, screen, token);
                    steps.Add(new Step(done + (problem != null ? ". Then: " + problem : ""), problem != null));
                    OnDone(problem ?? done, problem != null);
                    if (problem == null) { failuresInARow = 0; LastFailed = false; didSomething = didEver = true; lastAction = signature; }
                    else
                    {
                        if (problem.Contains(ActionPolicy.KeepsFiles)) return new Outcome.Stopped(ActionPolicy.KeepsFiles);
                        lastAction = "";
                        failuresInARow++;
                        LastFailed = true;
                        if (failuresInARow >= 3) return new Outcome.Stopped("I couldn't get past that, so I stopped. " + problem);
                    }
                }
                catch (HeldException)
                {
                    steps.Add(new Step("Nothing was done: the user paused first. Look at the screen again.", false));
                }
                catch (TaskBatch.Failure e)
                {
                    failuresInARow++;
                    LastFailed = true;
                    steps.Add(new Step("The batch was rejected: " + e.Message, true));
                    if (failuresInARow >= 3) return new Outcome.Stopped("I got stuck and stopped.");
                }
                catch (SayException e) when (e.Message == "Cancelled") { return new Outcome.Stopped("Okay, I stopped there."); }
                continue;
            }

            try
            {
                var ticket = InputHold.Holds;
                tried.Add(kind);
                everTried.Add(kind);
                failedKinds.Add(kind);
                var done = await Limited(() => InputHold.Under(ticket, () => Perform(step, screen, token)), token, TaskExtras.Kinds.Contains(kind) ? TimeSpan.FromSeconds(30) : null);
                lastAction = signature;
                failedKinds.Clear();
                if (IsAddToCart(ClickedLabel(step, screen))) addedToCart = true;
                if (kind is not ("open_app" or "wait" or "look" or "scroll")) didSomething = didEver = true;
                if (kind == "screenshot") tookScreenshot = true;
                if (TaskExtras.OwnStep(step) is { } made) ownDone.Add(made);
                steps.Add(new Step(done, false));
                OnDone(done, false);
                failuresInARow = 0;
                LastFailed = false;
                if (parts.Count > 1 && Extras is { Single: true } && queue.Count == 0) return new Outcome.Done(done + ".");
                await ScreenSettle.Wait(kind, ScreenSettle.Area(screen.App?.Window ?? IntPtr.Zero), token);
            }
            catch (HeldException)
            {
                // The person paused between choosing the step and doing it: it is chosen again from a fresh look.
                steps.Add(new Step($"{Describe(step)} wasn't done: the user paused first. Look at the screen again.", false));
            }
            catch (StepTookTooLong)
            {
                // Slow is not known to have failed, nor to have worked: the model checks the screen
                // (a cart count, a message) and repeats it only if it didn't happen.
                LastFailed = false;
                steps.Add(new Step($"{Describe(step)} took over 3 seconds; it may or may not have happened. Check the screen before repeating it.", false));
                OnDone("That step was slow; checking whether it went through", false);
            }
            catch (SayException e)
            {
                // Declined questions and moved windows end the task; the rest is worth another try.
                if (e.Message == "Cancelled") return new Outcome.Stopped("Okay, I stopped there.");
                if (e.Message.StartsWith("You switched apps")) throw;
                if (e.Message == ActionPolicy.KeepsFiles) return new Outcome.Stopped(ActionPolicy.KeepsFiles);
                failuresInARow++;
                LastFailed = true;
                failed[signature] = failed.GetValueOrDefault(signature) + 1;
                lastError = e.Message;
                // A missing button has usually not loaded yet: say so, or the model gives up.
                var hint = e is NotFoundException ? "It may still be loading: wait, then try it again (or press Enter in the last field)." : "Try a different way.";
                steps.Add(new Step(sturdy && e is NoAppException missing ? NotAnApp(missing.Name) : $"{Describe(step)} failed: {e.Message} {hint}", true));
                OnDone(e.Message, true);
                if (failuresInARow >= 3) return new Outcome.Stopped("I couldn't get past that, so I stopped. " + e.Message);
            }
        }
        return new Outcome.Stopped("That part was taking too many steps, so I stopped. Tell me what to do next.");
    }

    // Pausing and steering

    public bool IsPaused { get; private set; }
    TaskCompletionSource? resumed;

    /// Holds the task before its next step (the mouse moved, or the person is talking to it).
    public void Pause()
    {
        if (IsPaused) return;
        IsPaused = true;
        InputHold.Holds++;
        resumed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    public void Resume()
    {
        IsPaused = false;
        resumed?.TrySetResult();
        resumed = null;
    }

    /// What the person said mid-task. It goes into the history the model reads, so the task
    /// keeps everything done so far and changes course from here.
    public void Steer(string words) => steps.Add(new Step($"The user said: “{words}”. Follow this from now on.", false));

    /// The job as it is now, after a change. The task picks it up before its next step, wherever it is.
    string? turned;
    public void Turn(string goal, string words)
    {
        Steer(words);
        turned = goal;
    }

    async Task WaitIfPaused(CancellationToken token)
    {
        while (IsPaused && resumed is { } waiting)
        {
            using (token.Register(() => waiting.TrySetCanceled()))
                await waiting.Task;
        }
        token.ThrowIfCancellationRequested();
    }

    // Looking

    sealed class Screen
    {
        public ForegroundApp? App;
        public string? Name => App?.Name;
        public Rect Window;
        public List<UiaScanner.TaskNode> Controls = [];
        public string Text = "", Url = "", Title = "";
        public string? Picture;
        public Rect? PictureArea;
        /// Words came from text recognition, not UI Automation.
        public bool Recognized;
        /// Judged on the whole page, before it is trimmed to what matches the goal.
        public bool HumanCheck, SaysAddedToCart;
        /// Every visible control, before trimming: where an Add to Cart button's item is looked up.
        public List<UiaScanner.TaskNode> EveryControl = [];
        public bool MoreBelow, MoreAbove;
    }

    async Task<Screen> Look(bool pictureAllowed, CancellationToken token)
    {
        var screen = new Screen();
        var app = AppWatcher.ForReading;
        screen.App = app;
        if (app == null || app.IsSelf) return screen;
        var shot = await Task.Run(() => UiaScanner.Snap(app.Window, app.IsBrowser), token);
        // A page that has just opened isn't in the tree yet: wait for it (up to 2 s) rather than
        // show the model only the browser's toolbar. Chromium also builds its tree only once asked.
        if (app.IsBrowser || app.IsChromium)
            for (int i = 0; i < 13 && (app.IsBrowser ? shot.Url.Length == 0 : shot.Controls.Count == 0); i++)
            {
                await Task.Delay(150, token);
                shot = await Task.Run(() => UiaScanner.Snap(app.Window, app.IsBrowser), token);
            }
        screen.Window = shot.Window;
        // What the model sees is chosen by relevance to the goal, not by position: on Amazon the
        // header and menu alone filled the first 30 slots, so the products never made the list.
        var focus = parts.Count == 0 ? whole : parts[Math.Min(partIndex, parts.Count - 1)] + " " + whole;
        // Every step's screen is read by the model in full, so it is kept to what matters:
        // 20 controls and 300 characters of the most relevant text.
        // An app's window has fewer controls than a web page, and any of them may be the one: all ten
        // of Calculator's digits, or every page in Settings.
        screen.Controls = Relevant(shot.Controls, focus, sturdy && !app.IsBrowser ? 40 : 20);
        screen.Text = RelevantText(shot.Pieces, focus, 300);
        screen.Url = shot.Url;
        screen.Title = shot.Title;
        screen.EveryControl = shot.Controls;
        var page = string.Join(" ", shot.Pieces);
        screen.HumanCheck = IsHumanCheck(page, shot.Controls.SelectMany(c => c.Labels), shot.Url);
        screen.SaysAddedToCart = Regex.IsMatch(page, @"(?i)\badded to (?:your )?(?:cart|basket|bag)\b");
        screen.MoreBelow = shot.MoreBelow;
        screen.MoreAbove = shot.MoreAbove;
        // Little to read through UI Automation (a game, a canvas), or two failures in a row: read
        // the words off the screen with Windows' text recognition. Not a picture for the model.
        if ((screen.Controls.Count < 3 || failStreak >= 2) && shot.Window.Width > 0)
        {
            var words = await ScreenGrab.RecognizeText(shot.Window);
            var start = screen.Controls.Count;
            foreach (var (word, i) in words.Take(Math.Max(0, 50 - start)).Select((w, i) => (w, i)))
                screen.Controls.Add(new UiaScanner.TaskNode(null, "ocrtext", [word.Text], word.Box, null, false, start + i));
            if (screen.Text.Length < 200) screen.Text = Cut(string.Join(" ", words.Select(w => w.Text)), 1200);
            screen.Recognized = words.Count > 0;
        }
        // A picture costs the model several seconds, past the budget for a step, so it goes only
        // when the model asks to look. Thin windows and repeated failures get text recognition instead.
        if (sees && pictureAllowed && wantsLook)
        {
            var marks = screen.Controls.Select((c, i) => (i + 1, c.Box)).ToList();
            Rect? area = shot.Window.Width > 0 ? shot.Window : null;
            try { screen.Picture = await Task.Run(() => ScreenGrab.Jpeg(area, marks, 1024), token); } catch (Exception e) when (e is not OperationCanceledException) { Log.Error("task picture: " + e.Message); }
            screen.PictureArea = ScreenGrab.Display(area);
            wantsLook = false;
        }
        return screen;
    }

    // Asking the model

    /// The task's running conversation with the model, which part it belongs to, and how many
    /// steps it has already been told about.
    JsonArray conversation = [];
    int conversationPart = -1, reported;
    string lastScreenKey = "", lastScreenText = "";

    async Task<string> Ask(string goal, Screen screen, CancellationToken token)
    {
        // An ongoing conversation: each step only adds what happened and the new screen at the end.
        // Ollama reuses its saved copy of a prompt only when the new one extends it.
        var system = SystemText;
        var tooLong = conversation.Sum(m => m?["content"]?.GetValue<string>().Length ?? 0) > 15_000; // about 4,000 tokens
        var lines = new List<string>();
        if (conversation.Count == 0 || conversationPart != partIndex || tooLong || conversation[0]?["content"]?.GetValue<string>() != system)
        {
            conversation = [new JsonObject { ["role"] = "system", ["content"] = system }];
            conversationPart = partIndex;
            lastScreenKey = lastScreenText = "";
            if (parts.Count > 1)
            {
                lines.Add($"Whole goal: {whole}");
                lines.Add($"It has {parts.Count} parts: " + string.Join(" ", parts.Select((p, i) => $"{i + 1}. {p}")));
                lines.Add($"Now do only part {partIndex + 1}: {goal}");
                lines.Add(partIndex < parts.Count - 1 ? "When this part is finished, reply done and put in \"say\" anything a later part needs (a time, a name, a number)." : "");
                lines.Add("");
            }
            else lines.AddRange([$"Goal: {goal}", ""]);
            if (steps.Count > 0)
            {
                lines.Add("Steps so far:");
                foreach (var (step, i) in steps.TakeLast(6).Select((s, i) => (s, i))) lines.Add($"{i + 1}. {Cut(step.Text, sturdy ? 400 : 120)}");
                lines.Add("");
            }
        }
        else
        {
            // What happened since the last reply: the step's result, and any notes from the guards.
            var news = steps.Skip(Math.Min(reported, steps.Count)).Select(s => Cut(s.Text, sturdy ? 400 : 160)).ToList();
            lines.AddRange(news.Count == 0 ? ["Nothing was done."] : news);
            lines.Add("");
        }
        reported = steps.Count;
        // Nothing moved since the last step: say so instead of listing it all again.
        var key = screen.Url + "|" + string.Join("|", screen.Controls.Select(c => c.Labels[0] + (c.Value ?? ""))) + "|" + screen.Text;
        // After a failure the full list goes again: with only "unchanged", the model forgot the button was there.
        if (conversation.Count > 1 && key == lastScreenKey && screen.Picture == null && !LastFailed)
        {
            lines.AddRange(["Screen unchanged since the last step (same controls and numbers).", "", "Next step, or done if the goal is reached?"]);
            conversation.Add(new JsonObject { ["role"] = "user", ["content"] = string.Join("\n", lines) });
            return await Send(screen, token);
        }
        lastScreenKey = key;
        var title = screen.Window.Width > 0 ? "" : " (no window)";
        lines.Add($"Screen now. In front: {screen.Name ?? "nothing"}{title}{(screen.Url.Length == 0 ? "" : " at " + ShortUrl(screen.Url))}");
#if !LINUX
        if (sturdy && screen.App is { } shown && Native.IsZoomed(shown.Window)) lines.Add("(This window is already maximized.)");
#endif
        if (screen.MoreBelow || screen.MoreAbove)
            lines.Add($"(There is more of the page {(screen.MoreBelow && screen.MoreAbove ? "above and below" : screen.MoreBelow ? "below" : "above")}: scroll to see it.)");
        if (screen.Controls.Count == 0)
            lines.Add(screen.Picture != null
                ? "Controls: none listed for this window, so there are no ids. To click something, use click_at with its position in the picture."
                : "Controls: none found");
        else
        {
            lines.Add("Controls:");
            foreach (var (node, i) in screen.Controls.Select((n, i) => (n, i)))
            {
                var line = $"[{i + 1}] {KindName(node.Role)} \"{Cut(node.Labels[0], 40, "")}\"";
                if (!string.IsNullOrEmpty(node.Value)) line += $" = \"{Cut(node.Value, 30, "")}\"";
                if (node.Focused) line += " (focused)";
                lines.Add(line);
            }
        }
        if (screen.Text.Length > 0 && screen.Text != lastScreenText) lines.AddRange(["", "Text:", screen.Text]);
        lastScreenText = screen.Text;
        if (screen.Picture != null) lines.AddRange(["", "The picture shows the screen now, with each control's number in a yellow box."]);
        lines.AddRange(["", "Next step, or done if the goal is reached?"]);
        var user = new JsonObject { ["role"] = "user", ["content"] = string.Join("\n", lines) };
        if (screen.Picture != null) user["images"] = new JsonArray(screen.Picture);
        conversation.Add(user);
        return await Send(screen, token);
    }

    /// A page address without its tracking and session parts, which cost tokens and mean nothing to the model.
    public static string ShortUrl(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u)) return url;
        var keep = System.Web.HttpUtility.ParseQueryString(u.Query);
        var query = string.Join("&", keep.AllKeys.Where(k => k is "k" or "q" or "query" or "search" or "_nkw" or "searchTerm").Select(k => $"{k}={Uri.EscapeDataString(keep[k]!)}"));
        var shortUrl = $"{u.Scheme}://{u.Host}{u.AbsolutePath}" + (query.Length > 0 ? "?" + query : "");
        return shortUrl.Length > 90 ? shortUrl[..90] : shortUrl;
    }

    /// A part that is only graphs or a screenshot needs no list of what is on the screen.
    async Task<string> AskAlone(string goal, bool mayStop, CancellationToken token)
    {
        var extras = Extras!;
        var lines = new List<string> { $"Whole goal: {whole}" };
        if (parts.Count > 1)
        {
            lines.Add("Its parts: " + string.Join(" ", parts.Select((p, i) => $"{i + 1}. {p}")));
            lines.Add($"Now do only part {partIndex + 1}: {goal}");
        }
        lines.Add(steps.Count == 0 ? "\nNo steps so far." : "\nSteps so far:\n" + string.Join("\n", steps.TakeLast(8).Select(s => "- " + (s.Failed ? "FAILED: " : "") + Cut(s.Text, 300))));
        lines.Add($"\nNext step, or done if this {(parts.Count > 1 ? "part" : "goal")} is finished?");
        conversation = [new JsonObject { ["role"] = "system", ["content"] = extras.AlonePrompt(mayStop) }, new JsonObject { ["role"] = "user", ["content"] = string.Join("\n", lines) }];
        var reply = await Send(new Screen(), token, extras.AloneFormat(mayStop));
        conversation = [];
        return reply;
    }

    async Task<string> Send(Screen screen, CancellationToken token, JsonObject? format = null)
    {
        if (LocalServer.HidesScreen(model.Name)) throw new SayException(LocalServer.ScreenRefused);
        var body = new JsonObject
        {
            ["model"] = model.Name, ["messages"] = conversation.DeepClone(), ["stream"] = false, ["keep_alive"] = "30m", // never unloads mid-task
            ["options"] = new JsonObject { ["num_ctx"] = ActionEngine.ContextTokens, ["num_predict"] = 256, ["temperature"] = 0 }, // a step or a batch of up to 6
        };
        if (format != null) body["format"] = format;
        if (model.Thinks) body["think"] = false;
        var text = await OllamaClient.Post("api/chat", body, TimeSpan.FromSeconds(120), token);
        var message = JsonNode.Parse(text)?["message"] ?? throw OllamaClient.NotRunning();
        var reply = message["content"]?.GetValue<string>() ?? "";
        // Some models hand JSON back as a native tool call; put it back in the shape Parse() reads.
        if (message["tool_calls"] is JsonArray { Count: > 0 } calls && calls[0]?["function"] is JsonObject function && Str(function, "name") is { } name)
        {
            var step = function["arguments"] is JsonObject args ? (JsonObject)args.DeepClone() : [];
            step["do"] ??= name;
            reply = step.ToJsonString();
        }
        conversation.Add(new JsonObject { ["role"] = "assistant", ["content"] = reply });
        // A picture in the history would be sent again with every step: start over next time instead.
        if (screen.Picture != null) conversation = [];
        return reply;
    }

    public static JsonObject? Parse(string reply)
    {
        int start = reply.IndexOf('{'), end = reply.LastIndexOf('}');
        if (start < 0 || end <= start) return null;
        JsonObject? o;
        try { o = JsonNode.Parse(reply[start..(end + 1)]) as JsonObject; } catch (JsonException) { return null; }
        if (o == null) return null;
        if (o["do"] == null && o["action"] is JsonNode action) o["do"] = action.DeepClone();
        return Str(o, "do") != null ? o : null;
    }

    // Sites and parts

    /// For "add X to my cart" on a shop: the address of X's search results.
    public static (string Item, Uri Url)? SearchPage(string goal)
    {
        var pages = new Dictionary<string, string>
        {
            ["www.amazon.com"] = "https://www.amazon.com/s?k=", ["www.ebay.com"] = "https://www.ebay.com/sch/i.html?_nkw=",
            ["www.walmart.com"] = "https://www.walmart.com/search?q=", ["www.target.com"] = "https://www.target.com/s?searchTerm=",
        };
        if (Site(goal)?.Host is not { } host || !pages.TryGetValue(host, out var basis)) return null;
        var m = Regex.Match(goal, @"(?i)\b(?:add|put|place|get|throw)\s+(?:(?:a|an|some|the|me)\s+)?(?:(?:pack|box|set) of\s+)?(?:(?:cheapest|best)\s+)?(.+?)\s+(?:to|in|into)\s+(?:my |the )?(?:[\w.]+ )?(?:shopping )?(?:cart|card|basket|bag)\b");
        if (!m.Success) return null;
        var item = Regex.Replace(Regex.Replace(m.Groups[1].Value, @"(?i)\bdouble[ -]a\b", "AA"), @"(?i)\btriple[ -]a\b", "AAA");
        if (item.ToLowerInvariant() is "it" or "this" or "that" or "them" or "these" or "those" or "one") return null;
        return (item, new Uri(basis + Uri.EscapeDataString(item)));
    }

    /// The goal without its opening clause: "go to Amazon and add AA batteries to my cart" →
    /// "add AA batteries to my cart (on Amazon)". Unchanged when there is no such clause.
    public static string AfterOpening(string goal)
    {
        var m = Regex.Match(goal, @"(?i)^\s*(?:please\s+|can you\s+|could you\s+)*(?:go to|open|visit|head to|go on|get on|use)\s+(?:the\s+)?([\w.' -]{2,30}?)(?:\s+(?:website|site|app))?\s*(?:,\s*)?(?:and|then|,)\s+(?:then\s+)?");
        if (!m.Success) return goal;
        var site = m.Groups[1].Value.Trim();
        var rest = goal[m.Length..].Trim();
        if (rest.Length <= 3) return goal;
        return rest.Contains(site, StringComparison.OrdinalIgnoreCase) ? rest : $"{rest} (on {site})";
    }

    /// The website a goal names: "on Amazon", "go to youtube", "ebay.com".
    public static Uri? Site(string goal)
    {
        var known = new (string Name, string Host)[]
        {
            ("amazon", "www.amazon.com"), ("youtube", "www.youtube.com"), ("ebay", "www.ebay.com"), ("walmart", "www.walmart.com"),
            ("target", "www.target.com"), ("best buy", "www.bestbuy.com"), ("etsy", "www.etsy.com"), ("reddit", "www.reddit.com"),
            ("netflix", "www.netflix.com"), ("wikipedia", "www.wikipedia.org"), ("github", "github.com"), ("gmail", "mail.google.com"),
            ("google flights", "www.google.com/travel/flights"), ("doordash", "www.doordash.com"), ("instacart", "www.instacart.com"),
        };
        var lower = goal.ToLowerInvariant();
        var domain = Regex.Match(lower, @"\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|edu|io|co|gov|dev|app)\b");
        if (domain.Success) return new Uri("https://" + domain.Value);
        foreach (var (name, host) in known)
            if (Regex.IsMatch(lower, $@"\b{Regex.Escape(name)}\b")) return new Uri("https://" + host);
        return null;
    }

    /// The app a part names at its start: "In Outlook, email Mom" → Outlook.
    public static string? PartApp(string part)
    {
        var m = Regex.Match(part, @"^(?:In|Open|Using|On) (?:the )?([A-Z][\w.]*(?: [A-Z][\w.]*){0,2})(?: app)?(?:,| and| to)");
        if (!m.Success) return null;
        var words = m.Groups[1].Value.Split(' ').Where(w => w.ToLowerInvariant() is not ("the" or "app" or "and" or "to"));
        var name = string.Join(" ", words).Trim('.', ',', ' ');
        // Websites are opened by Site(), not as apps.
        return name.Length == 0 || name.Contains('.') || Site(name) != null ? null : name;
    }

    /// The app a job starts by opening: "open Calculator and work out ..." is Calculator.
    public static string? FirstApp(string part)
    {
        var m = Regex.Match(part, @"^(?i)(?:please )?(?:open|launch|start|go to|switch to)(?: up)? (?:the |my )?(.{2,30}?)(?: app)?(?:,|,? and|,? then|$)(?:\s|$)");
        return m.Success ? m.Groups[1].Value : null;
    }

    /// An installed app of just that name, give or take its maker's: "the file" isn't File Explorer.
    static bool IsApp(string name) =>
        Site(name) == null && AppFinder.Installed(name) is { } app && Text.Key(Regex.Replace(app.Name, @"(?i)^(?:microsoft|google|windows|gnome)\s+", "")) == Text.Key(Regex.Replace(name, @"(?i)^(?:microsoft|google|windows|gnome)\s+", ""));

    /// "Open Calculator and add 19.99 and 24.50" came back as five parts, one per key. Parts are for jobs
    /// that move between apps or sites; inside one app the steps are enough.
    public static bool StaysInOneApp(List<string> parts, string goal)
    {
        if (parts.Count < 2 || FirstApp(goal)?.ToLowerInvariant() is not { } first) return false;
        return !parts.Any(p => Site(p) != null || (PartApp(p) ?? FirstApp(p))?.ToLowerInvariant() is { } other && other != first && other != first + " app");
    }

    /// The part's first words only look like an app: "In Desmos, graph ..." names a website, and the
    /// whole job once ended there. What can't be opened is one failed step, and the model goes on from it.
    async Task StartIn(string app, CancellationToken token)
    {
        try { await SwitchTo(app, token); }
        catch (Exception e) when (sturdy && e is not OperationCanceledException && e.Message != "Cancelled" && e.Message != ActionPolicy.KeepsFiles && !e.Message.StartsWith("You switched apps"))
        {
            steps.Add(new Step(e is NoAppException ? NotAnApp(app) : $"Opening {app} failed: {e.Message} Try a different way.", true));
        }
    }

    public static string NotAnApp(string name) =>
        $"There is no app called {name} on this PC. If it is a website, go to it with open_url; if you don't know the address, use search.";

    async Task SwitchTo(string app, CancellationToken token)
    {
        if (ForegroundApp.Current() is { } front && string.Equals(front.Name, app, StringComparison.OrdinalIgnoreCase)) return;
        var done = await executor.Run(new PcAction.OpenApp(app), token);
        // Typing before the app's window is in front goes nowhere.
        for (int i = 0; i < 12 && !(ForegroundApp.Current() is { } now && Text.Key(now.Name) is { Length: > 0 } name
            && (name.Contains(Text.Key(app)) || Text.Key(app).Contains(name))); i++) await Task.Delay(250, token);
        await ScreenSettle.Wait("open_app", ScreenSettle.Area(Native.GetForegroundWindow()), token);
        steps.Add(new Step(done, false));
        OnDone(done, false);
    }

    // Relevance

    public static HashSet<string> Keywords(string text)
    {
        HashSet<string> stop = ["the", "a", "an", "to", "my", "in", "on", "of", "for", "and", "or", "it", "this", "that", "me", "i", "with",
            "at", "by", "from", "is", "be", "do", "go", "please", "can", "you", "your", "then", "add", "find", "get"];
        var lower = text.ToLowerInvariant();
        var words = Regex.Split(lower, @"[^\p{L}\p{N}]+").Where(w => w.Length > 0);
        var set = words.Where(w => !stop.Contains(w) && (w.Length > 1 || char.IsDigit(w[0]))).ToHashSet();
        // "double A" is how people say AA.
        if (lower.Contains("double a")) set.Add("aa");
        if (lower.Contains("triple a")) set.Add("aaa");
        return set;
    }

    /// The controls most worth showing: those that share words with the goal, then fields and the
    /// buttons a task tends to need, then the rest in screen order. Shown in screen order.
    static List<UiaScanner.TaskNode> Relevant(List<UiaScanner.TaskNode> controls, string goal, int limit)
    {
        if (controls.Count <= limit) return controls;
        var want = Keywords(goal);
        string[] usual = ["add to cart", "add to basket", "search", "go", "submit", "continue", "next", "sign in", "save", "send", "done", "ok", "sort"];
        int Score(UiaScanner.TaskNode n)
        {
            var label = string.Join(" ", n.Labels).ToLowerInvariant();
            var s = Keywords(label).Intersect(want).Count() * 3;
            if (n.Role is "edit" or "combo box") s += 2;
            if (usual.Any(u => label == u || label.StartsWith(u + " "))) s += 2;
            if (n.Focused) s += 2;
            return s;
        }
        return controls.Select((n, i) => (n, i, s: Score(n))).OrderByDescending(x => x.s).ThenBy(x => x.i).Take(limit).OrderBy(x => x.i).Select(x => x.n).ToList();
    }

    /// The window's text, keeping first the pieces that mention the goal's words or a price.
    static string RelevantText(List<string> pieces, string goal, int limit)
    {
        var all = string.Join(" ", pieces);
        if (all.Length <= limit) return all;
        var want = Keywords(goal);
        var marked = pieces.Select((t, i) => (i, t, hit: Keywords(t).Overlaps(want) || t.Contains('$'))).ToList();
        var chosen = new List<(int i, string t)>();
        int used = 0;
        foreach (var piece in marked.Where(p => p.hit).Concat(marked.Where(p => !p.hit)))
        {
            if (used + piece.t.Length + 1 > limit) continue;
            chosen.Add((piece.i, piece.t));
            used += piece.t.Length + 1;
        }
        return string.Join(" ", chosen.OrderBy(c => c.i).Select(c => c.t));
    }

    // Planning

    /// A job that spans apps or pages is split into parts first: a small model does one part well
    /// and loses the thread across many. One quick call; a simple goal stays one part.
    async Task<List<string>> Plan(string goal, CancellationToken token)
    {
        if (!MayNeedParts(goal)) return [goal];
        OnStep("Planning", null);
        var body = new JsonObject
        {
            ["model"] = model.Name, ["stream"] = false, ["keep_alive"] = tuned ? "15m" : "5m",
            // The same system prompt as the steps, so Ollama's saved copy of it carries into the first step.
            ["messages"] = new JsonArray(
                new JsonObject { ["role"] = "system", ["content"] = BaseText + (sees ? Seeing : "") },
                new JsonObject { ["role"] = "user", ["content"] = PlanPrompt + "\n\nGoal: " + goal }),
            ["options"] = new JsonObject { ["num_ctx"] = ActionEngine.ContextTokens, ["num_predict"] = 200, ["temperature"] = 0 },
        };
        if (model.Thinks) body["think"] = false;
        try
        {
            var text = await OllamaClient.Post("api/chat", body, TimeSpan.FromSeconds(60), token);
            var split = Parts(JsonNode.Parse(text)?["message"]?["content"]?.GetValue<string>() ?? "", goal);
            // "Open the Maps app" for "open Maps and find coffee near me": a part that drops jobs gives way to the person's own words.
            var dropped = split.Count == 1 && ActionEngine.Jobs(split[0]) < ActionEngine.Jobs(goal);
            return sturdy && (dropped || StaysInOneApp(split, goal)) ? [goal] : split;
        }
        catch (OperationCanceledException) { throw; }
        catch { return [goal]; }
    }

    /// More than one clause: "..., then ...", "... and email Mom ...".
    public static bool MayNeedParts(string goal) =>
        Regex.IsMatch(goal, @"(?i)(,|;|\band then\b|\bthen\b|\band\b.*\b(?:open|text|send|email|add|make|create|put|copy|save|go|search|find|write)\b)");

    public static List<string> Parts(string reply, string goal)
    {
        int start = reply.IndexOf('{'), end = reply.LastIndexOf('}');
        if (start < 0 || end <= start) return [goal];
        try
        {
            if (JsonNode.Parse(reply[start..(end + 1)])?["parts"] is not JsonArray list) return [goal];
            var clean = list.Select(p => p?.GetValue<string>().Trim() ?? "").Where(p => p.Length > 0).ToList();
            return clean.Count == 0 || clean.Count > 6 ? [goal] : clean;
        }
        catch { return [goal]; }
    }

    const string PlanPrompt = """
        Split the user's goal for operating their PC into parts, in order. A part is what gets done in one app or on one website. Keep exact names, times, numbers and text from the goal in each part, and say in a part when it needs something found in an earlier part. A goal that stays in one app or page is a single part. At most 6 parts.
        Reply with ONLY JSON: {"parts":["...","..."]}
        Example: find the dentist time in my notes file Plans, add it to Outlook calendar as Dentist, then email Mom the time -> {"parts":["In Notepad, open the file Plans and find the dentist appointment time","In Outlook, add a calendar event called Dentist at the time found in part 1","In Outlook, email Mom the dentist time found in part 1"]}
        Example: sign me up for the newsletter on this page as Alex Kim -> {"parts":["Sign up for the newsletter on this page as Alex Kim"]}
        """;

    /// Qwen 3.5 often writes the steps of a batch one after another instead of inside one. They are
    /// the same steps, so they run as a batch. Null when the reply is one step, or anything else.
    public static JsonObject? Several(string reply)
    {
        var found = new List<JsonObject>();
        int start = -1, depth = 0;
        bool quoted = false, escaped = false;
        for (int i = 0; i < reply.Length; i++)
        {
            var c = reply[i];
            if (quoted) { if (escaped) escaped = false; else if (c == '\\') escaped = true; else if (c == '"') quoted = false; }
            else if (c == '"' && depth > 0) quoted = true;
            else if (c == '{') { if (depth++ == 0) start = i; }
            else if (c == '}' && depth > 0 && --depth == 0)
            {
                if (Parse(reply[start..(i + 1)]) is not { } step) return null;
                found.Add(step);
            }
        }
        if (depth != 0 || found.Count < 2) return null;
        // Steps up to the first that needs a look at the screen (done, look, another batch) go now.
        var run = found.TakeWhile(s => TaskBatch.Allowed.Contains(Str(s, "do") ?? "")).Take(TaskBatch.MaxSteps).ToList();
        return run.Count == 0 ? found[0] : run.Count == 1 ? run[0] : new JsonObject { ["do"] = "batch", ["steps"] = new JsonArray([.. run.Select(s => s.DeepClone())]) };
    }

    // Guards

    /// A number in the final answer that no screen showed. Single digits are left alone ("opened 1 note").
    public static string? UnseenNumber(string say, string seen)
    {
        static string Plain(string text) => Regex.Replace(text, @"(?<=\d)[,\s\u200E\u202F](?=\d{3})", "");
        var known = Plain(seen);
        foreach (Match m in Regex.Matches(Plain(say), @"\d+(?:\.\d+)?"))
            // 533.34 for 533.3372 on screen: compared without the last, rounded, decimal.
            if (m.Length > 1 && !known.Contains(m.Value.Contains('.') ? m.Value[..^1] : m.Value)) return m.Value;
        return null;
    }

    /// An email address, a time or a long number about to be typed that nobody gave: small models fill
    /// a gap with one from an example or thin air. Dates are left alone, since "Friday" may become one.
    public static string? InventedDetail(JsonObject step, string seen)
    {
        var typed = new[] { step }.Concat((step["steps"] as JsonArray ?? []).OfType<JsonObject>()).Where(s => Str(s, "do") == "type").Select(s => Str(s, "text")).OfType<string>();
        string known = seen.ToLowerInvariant(), digits = new([.. known.Where(char.IsDigit)]);
        foreach (var text in typed.Select(t => t.ToLowerInvariant()))
        {
            // A placeholder copied from the instructions.
            if (Regex.IsMatch(text, @"^\s*(?:\.{3}|…|<[^<>]*>|\[[^\[\]]*\])\s*$") && (!known.Contains(text) || text.Contains("..."))) return text;
            foreach (Match email in Regex.Matches(text, @"[^\s@,;:]+@[^\s@,;]+")) if (!known.Contains(email.Value)) return email.Value;
            foreach (Match time in Regex.Matches(text, @"\b(\d{1,2}):(\d{2})\b"))
            {
                int hour = int.Parse(time.Groups[1].Value);
                var minutes = time.Groups[2].Value;
                if (!new[] { hour, hour > 12 ? hour - 12 : hour + 12 }.Any(h => Regex.IsMatch(known, $@"\b0?{h}:{minutes}\b") || minutes == "00" && Regex.IsMatch(known, $@"\b0?{h}\b"))) return time.Value;
            }
            foreach (Match m in Regex.Matches(text, @"\d[\d\-() ]{1,}\d"))
                if (new string([.. m.Value.Where(char.IsDigit)]) is { Length: > 4 } number && !digits.Contains(number)) return number;
        }
        return null;
    }

    public static bool WantsCart(string goal) => Regex.IsMatch(goal, @"(?i)\b(?:add|put|place|get|throw)\b.+\b(?:cart|card|basket|bag)\b");

    static string ClickedLabel(JsonObject step, Screen screen)
    {
        if (Str(step, "do") != "click") return "";
        if (Str(step, "label") is { } label) return label;
        if (Int(step["id"]) is int id && id >= 1 && id <= screen.Controls.Count) return screen.Controls[id - 1].Labels[0];
        return "";
    }

    public static bool IsAddToCart(string label) => Regex.IsMatch(label, @"(?i)\badd\b.{0,20}\b(?:cart|basket|bag)\b");

    public static bool IsOpenCart(string label) => Regex.IsMatch(label, @"(?i)^(?:go to (?:the )?cart|view (?:the )?cart|cart|\d+ items? in cart|proceed to checkout.*)$");

    /// A page can hold many "Add to cart" buttons (ads, "buy it again", related items). One is
    /// pressed only if its item is the one asked for: a headset once went in the cart for batteries.
    void CheckCartItem(UiaScanner.TaskNode node, Screen screen)
    {
        var label = node.Labels.FirstOrDefault() ?? "";
        if (!WantsCart(whole) || !IsAddToCart(label)) return;
        var all = screen.EveryControl.Count == 0 ? screen.Controls : screen.EveryControl;
        var item = CartItem(node, all, screen.Title, screen.Url);
        if (!ItemMatches(item, whole))
            throw new SayException($"That Add to cart is for a different item (“{Cut(item, 60, "")}”). Search for the item asked for and use the button beside it.");
    }

    /// On a search results page, the first Add to cart button for exactly the item asked for. Left
    /// to the model, it clicked a "Recent searches" link with the item's name over and over.
    /// Null when the choice needs judging (cheapest, best, under a price) or nothing fits.
    static UiaScanner.TaskNode? ReadyCartButton(string goal, List<UiaScanner.TaskNode> controls, string title, string url)
    {
        if (!WantsCart(goal) || !Regex.IsMatch(url, @"/(?:s\?|sch/|search)")
            || Regex.IsMatch(goal, @"(?i)\b(?:cheap\w*|best|top|lowest|highest|under|below|less than|rated|reviews?|and)\b|\$")) return null;
        HashSet<string> ignore = ["cart", "card", "basket", "bag", "amazon", "ebay", "walmart", "target", "website", "site", "shopping",
            "some", "pack", "one", "more", "put", "place", "throw", "double", "triple", "com"];
        var wanted = Keywords(goal).Where(w => !ignore.Contains(w)).ToList();
        if (wanted.Count == 0) return null;
        return controls.FirstOrDefault(n =>
        {
            if (!IsAddToCart(n.Labels.FirstOrDefault() ?? "")) return false;
            var item = Keywords(CartItem(n, controls, title, url));
            return wanted.All(w => item.Contains(w) || (w.Length > 4 && item.Any(t => t.StartsWith(w[..^3]))));
        });
    }

    /// What an Add to Cart button would add, as far as the page shows: its own name, else the
    /// product link just above it, else the page's title.
    static string CartItem(UiaScanner.TaskNode button, List<UiaScanner.TaskNode> controls, string title, string url)
    {
        var label = string.Join(" ", button.Labels);
        HashSet<string> filler = ["add", "to", "cart", "basket", "bag", "the", "your"];
        if (Regex.Split(label.ToLowerInvariant(), @"[^\p{L}\p{N}]+").Count(w => w.Length > 0 && !filler.Contains(w)) >= 3) return label;
        var box = button.Box;
        var above = controls.Where(n => n.Role == "link" && n.Labels[0].Length > 15 && !IsAddToCart(n.Labels[0])
                && n.Box.Top < box.Top && box.Top - n.Box.Top < 420 && n.Box.Left < box.Right && n.Box.Right > box.Left)
            .MaxBy(n => n.Box.Top)?.Labels[0];
        // On a product page the buy box sits under short links (delivery, sizes), not the item's name.
        if (Regex.IsMatch(url, @"/(?:dp|gp/product)/") && (above?.Length ?? 0) <= 40) return title;
        return above ?? title;
    }

    /// Whether an item's name is what the goal asked to add. Short specifics ("AA", "24") must all
    /// appear; otherwise at least half of the goal's words.
    public static bool ItemMatches(string item, string goal)
    {
        HashSet<string> ignore = ["cart", "card", "basket", "bag", "amazon", "ebay", "walmart", "target", "website", "site", "shopping", "cheap",
            "cheapest", "best", "new", "some", "pack", "one", "more", "put", "place", "throw", "double", "triple", "com"];
        var words = Keywords(goal).Where(w => !ignore.Contains(w)).ToList();
        if (words.Count == 0) return true;
        var tokens = Regex.Split(item.ToLowerInvariant(), @"[^\p{L}\p{N}]+").Where(w => w.Length > 0).ToHashSet();
        bool Has(string w) => tokens.Contains(w) || (w.Length > 4 && tokens.Any(t => t.StartsWith(w[..^3])));
        var specific = words.Where(w => w.Length <= 3 || w.Any(char.IsDigit)).ToList();
        if (specific.Count > 0) return specific.All(Has);
        return words.Count(Has) * 2 >= words.Count;
    }

    static bool IsHumanCheck(Screen screen) =>
        screen.HumanCheck || IsHumanCheck(screen.Text, screen.Controls.SelectMany(c => c.Labels), screen.Url);

    public static bool IsHumanCheck(string text, IEnumerable<string> labels, string url)
    {
        if (Regex.IsMatch(url, @"(?i)/(?:checkpoint|captcha|challenge|errors/validatecaptcha)\b")) return true;
        var words = (text + " " + string.Join(" ", labels)).ToLowerInvariant();
        return Regex.IsMatch(words, @"\b(?:i am human|i'm not a robot|i am not a robot|verify (?:that )?you are (?:a )?human|are you a robot|captcha|check the box to continue|press (?:and|&) hold|confirm you are human|security check)\b");
    }

    /// "Done, it worked" right after a step that failed: nothing on screen showed that.
    public static bool ClaimsSuccessAfterFailure(bool lastFailed, string say) =>
        lastFailed && !Regex.IsMatch(say, @"(?i)\b(?:couldn't|could not|can't|cannot|unable|failed|didn't|did not|not able|stopped|problem|isn't|wasn't)\b");

    /// A done that talks about what comes next, or about a button that is only visible.
    public static bool SoundsUnfinished(string say)
    {
        string[] patterns =
        [
            @"(?i)\b(?:next|then|now),? (?:i'll|i will|i need to|i'm going to|let's|we'll|proceed|go|open|text|send|move on)\b",
            @"(?i)\bproceed to\b",
            // Handing the rest to the person: "you can now browse the results and add items".
            @"(?i)\b(?:you can now|now you can|you may now|you can (?:browse|add|choose|select|pick|click|go)|you(?:'ll| will)? need to|next,? you)\b",
            @"(?i)\bi (?:will|'ll|need to|still need to|am going to) (?:now |then |next )?(?:add|click|open|type|go|send|press|fill|enter|select|create|save|text|search|find|navigate)\b",
            @"(?i)\b(?:still (?:need|have) to|remaining step|not (?:yet )?(?:finished|complete|done))\b",
            @"(?i)\b(?:button|link) is (?:visible|available|shown|ready)\b",
        ];
        return patterns.Any(p => Regex.IsMatch(say, p));
    }

    /// A purchase step the goal never asked for ends the task instead.
    string? Overreach(JsonObject step, Screen screen, string goal)
    {
        if (Str(step, "do") != "click" || Int(step["id"]) is not int id || id < 1 || id > screen.Controls.Count) return null;
        var label = string.Join(" ", screen.Controls[id - 1].Labels);
        if (!Regex.IsMatch(label, @"(?i)\b(check ?out|buy now|place (?:your )?order|purchase|pay now|pay \$|complete order|submit order)\b")
            || Regex.IsMatch(goal, @"(?i)\b(buy|check ?out|order|purchase|pay)\b")) return null;
        var last = steps.LastOrDefault(s => !s.Failed)?.Text ?? "Done";
        return $"{last}. I stopped before “{Text.Brief(screen.Controls[id - 1].Labels[0])}”, since you didn't ask me to buy anything.";
    }

    /// Runs `work`, giving up after the step limit. The work isn't stopped (an app call can't be),
    /// but the task moves on and learns the step took too long.
    static async Task<string> Limited(Func<Task<string>> work, CancellationToken token, TimeSpan? limit = null)
    {
        var task = work();
        var winner = await Task.WhenAny(task, Task.Delay(limit ?? StepLimit, token));
        if (winner == task) return await task;
        token.ThrowIfCancellationRequested();
        _ = task.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
        throw new StepTookTooLong();
    }

    // Batches

    /// Runs a batch without asking the model. Numbers point at the screen the batch was planned
    /// on; after the first step they are looked up again by label, since the screen may have moved.
    /// Returns what was done, and what went wrong if anything did.
    async Task<(string Done, string? Problem)> RunBatch(TaskBatch batch, Screen first, CancellationToken token)
    {
        var done = new List<string>();
        for (int i = 0; i < batch.Steps.Count; i++)
        {
            await WaitIfPaused(token);
            var ticket = InputHold.Holds; // taken before looking, so a pause during the look counts
            var step = (JsonObject)batch.Steps[i].DeepClone();
            // Typing with Enter already submitted: clicking Go/Search too sends the search twice.
            if (i > 0 && IsSubmitClick(step, batch.Steps[i - 1], first)) continue;
            var screen = first;
            if (i > 0)
            {
                screen = await Look(false, token);
                // A bot check appeared mid-batch: leave the rest to the main loop, which pauses for the person.
                if (IsHumanCheck(screen)) return (string.Join("; ", done), null);
                if (Int(step["id"]) is int id && id >= 1 && id <= first.Controls.Count)
                {
                    var label = first.Controls[id - 1].Labels[0];
                    step.Remove("id");
                    step["label"] = label;
                    // Three "Add to Cart" buttons: keep which one it was.
                    step["occurrence"] = first.Controls.Take(id - 1).Count(c => TaskBatch.Fold(c.Labels[0]) == TaskBatch.Fold(label));
                }
            }
            try
            {
                done.Add(await Limited(() => Perform(step, screen, token), token));
                if (IsAddToCart(ClickedLabel(step, screen))) addedToCart = true;
                await ScreenSettle.Wait(Str(step, "do") ?? "", ScreenSettle.Area(screen.App?.Window ?? IntPtr.Zero), token);
            }
            catch (SayException e) when (e.Message == "Cancelled" || e.Message.StartsWith("You switched apps")) { throw; }
            catch (HeldException) when (done.Count > 0) { return (string.Join("; ", done) + "; the rest wasn't done because the user paused", null); }
            catch (OperationCanceledException) { throw; }
            catch (Exception e)
            {
                var summary = done.Count == 0 ? "Started a batch" : string.Join("; ", done);
                var why = e is StepTookTooLong ? "it took over 3 seconds" : e.Message;
                var hint = e is NotFoundException ? " It may still be loading: wait, then try that step again." : "";
                return (summary, $"step {i + 1} of the batch ({Describe(step)}) failed: {why}.{hint}");
            }
        }
        var all = string.Join("; ", done);
        if (batch.Expected.IsEmpty) return (all, null);
        OnStep("Checking for " + batch.Expected.Description, null);
        var clock = Stopwatch.StartNew();
        do
        {
            var now = await Look(false, token);
            if (batch.Expected.IsMet(now.Text, now.Controls.Select(c => string.Join(" ", c.Labels)), now.Url, now.Name ?? "")) return (all + " (checked)", null);
            await Task.Delay(250, token);
        } while (clock.Elapsed.TotalSeconds < batch.Timeout);
        return (all, $"expected {batch.Expected.Description}, but it didn't appear");
    }

    static bool IsSubmitClick(JsonObject step, JsonObject previous, Screen screen)
    {
        if (Str(step, "do") != "click" || Str(previous, "do") != "type" || previous["enter"]?.GetValueKind() != JsonValueKind.True) return false;
        var label = Str(step, "label") ?? "";
        if (label.Length == 0 && Int(step["id"]) is int id && id >= 1 && id <= screen.Controls.Count) label = screen.Controls[id - 1].Labels[0];
        return label.Trim().ToLowerInvariant() is "go" or "search" or "submit" or "search amazon" or "search google";
    }

    /// The control on screen best matching a label the model gave: exact first, then contained.
    static UiaScanner.TaskNode? Control(string label, List<UiaScanner.TaskNode> controls, int occurrence = 0)
    {
        var want = TaskBatch.Fold(label.Trim());
        if (want.Length == 0) return null;
        var exact = controls.Where(c => c.Labels.Any(l => TaskBatch.Fold(l) == want)).ToList();
        if (occurrence > 0 && occurrence < exact.Count) return exact[occurrence];
        return exact.FirstOrDefault() ?? controls.FirstOrDefault(c => c.Labels.Any(l => TaskBatch.Fold(l).Contains(want)));
    }

    // Doing

    async Task<string> Perform(JsonObject step, Screen screen, CancellationToken token)
    {
        OnProgress(partIndex + 1, parts.Count, ++stepNumber);
        var kind = Str(step, "do") ?? "";
        var why = Str(step, "why") is { } w ? " to " + w : "";
        UiaScanner.TaskNode Node()
        {
            if (Str(step, "label") is { } label)
                return Control(label, screen.Controls, Int(step["occurrence"]) ?? 0) ?? throw new NotFoundException(label, screen.Name ?? "this app");
            if (Int(step["id"]) is not int id || id < 1 || id > screen.Controls.Count) throw new SayException("There is no control with that number.");
            return screen.Controls[id - 1];
        }
        if (Extras is { } extras)
        {
            if (kind is "graph" or "derivative" && extras.Graph)
            {
                var formula = TaskExtras.Formula(step, executor.LastFormula) ?? throw new SayException("That isn't one formula Desmos can graph. Write the user's own formula alone, starting with y=.");
                OnStep("Graphing " + SpokenMath.Readable(formula), null);
                if (overwrites)
                {
                    overwrites = false;
                    try { return await executor.ChangeGraph(formula, token); } catch (SayException) { }
                }
                return await executor.Graph(formula, token);
            }
            if (kind == "screenshot" && extras.Screenshot)
            {
                OnStep("Taking a screenshot", null);
                return await executor.Screenshot(screen.Window.Width > 0 ? screen.Window : null, token);
            }
        }
        var app = screen.App ?? throw new SayException("No app is in front.");
        // Clicking Capsay's task bar makes nothing else the front app, but a stray focus change
        // can. Put the task's app back in front first; Capsay never acts on itself.
        if (kind is not ("open_app" or "open_url" or "search") && ForegroundApp.Current() is { } front && front.Pid != app.Pid && Native.IsWindow(app.Window))
        {
            ActionExecutor.BringToFront(app.Window);
            await ForegroundApp.WaitUntilInFront(f => f.Pid == app.Pid, token);
        }
        switch (kind)
        {
            case "click":
            {
                var target = Node();
                CheckCartItem(target, screen);
                OnStep($"Clicking “{Text.Brief(target.Labels[0])}”{why}", target.Box);
                if (target.Element == null) // seen on screen, not in UI Automation: click where it is
                    return await executor.ClickPoint(new Point(target.Box.X + target.Box.Width / 2, target.Box.Y + target.Box.Height / 2), target.Labels[0], app, token);
                return await executor.Press(target, app, token);
            }
            case "click_at":
            {
                if (!sees || screen.PictureArea is not { } area || Number(step["x"]) is not double x || Number(step["y"]) is not double y || x is < 0 or > 1000 || y is < 0 or > 1000)
                    throw new SayException("That spot isn't on the screen.");
                var point = new Point(area.X + area.Width * x / 1000, area.Y + area.Height * y / 1000);
                var label = await Task.Run(() => UiaScanner.LabelAt(point), token) ?? "that spot";
                if (WantsCart(whole) && IsAddToCart(label)) throw new SayException("Click an Add to cart button by its number, not by position.");
                OnStep($"Clicking {(label == "that spot" ? label : $"“{Text.Brief(label)}”")}{why}", new Rect(point.X - 18, point.Y - 18, 36, 36));
                await Task.Delay(150, token);
                return await executor.ClickPoint(point, label, app, token);
            }
            case "type":
            {
                if (Str(step, "text") is not { Length: > 0 } text) throw new SayException("Type what?");
                string done;
                if (step["id"] != null || step["label"] != null)
                {
                    var field = Node();
                    if (sturdy && field.Role is ("button" or "splitbutton" or "menuitem" or "checkbox" or "radiobutton" or "link"))
                        throw new SayException($"“{Text.Brief(field.Labels[0])}” is a button, not a field, so nothing was typed. Click it, or leave out id to type on the keyboard.");
                    OnStep($"Typing into “{Text.Brief(field.Labels[0])}”", field.Box);
                    if (field.Element == null)
                    {
                        await executor.ClickPoint(new Point(field.Box.X + field.Box.Width / 2, field.Box.Y + field.Box.Height / 2), field.Labels[0], app, token);
                        done = await executor.Run(new PcAction.TypeText(text), token);
                    }
                    else done = await executor.Fill(field, text, app, token);
                }
                else
                {
                    // Nothing is ready to be typed in, and the search is a click away.
                    if (sturdy && Regex.IsMatch(whole, @"(?i)\bsearch\b") && !ActionPolicy.IsTextRole((await Task.Run(UiaScanner.FocusNow, token)).Role)
                        && screen.Controls.FindIndex(c => c.Labels.Any(l => l.StartsWith("search", StringComparison.OrdinalIgnoreCase))) is >= 0 and var at)
                        throw new SayException($"No text field is selected, so nothing was typed. Click “{Text.Brief(screen.Controls[at].Labels[0])}” [{at + 1}] first, then type into its field.");
                    OnStep($"Typing “{Text.Brief(text)}”", null);
                    if (sturdy && ActionPolicy.Calculators.Contains(app.Process) && text.TrimEnd().EndsWith('=')) return await Calculate(text.Trim(), token);
                    done = await executor.Run(new PcAction.TypeText(text), token);
                }
                // Words left in an app's own search box may search for nothing until Enter.
                var searches = sturdy && !app.IsBrowser && (step["id"] != null || step["label"] != null) && Node().Labels.Any(l => l.Equals("search", StringComparison.OrdinalIgnoreCase));
                if ((searches || step["enter"]?.GetValueKind() == JsonValueKind.True) && Shortcut.Parse(["enter"]) is { } enter)
                {
                    await Task.Delay(60, token);
                    await executor.Run(new PcAction.Press(enter), token);
                    done += " and pressed Enter";
                }
                return done;
            }
            case "key":
            {
                var keys = step["keys"] is JsonArray list ? list.Select(k => k?.GetValue<string>() ?? "").ToList()
                    : (Str(step, "key") ?? "").Split('+').ToList();
                // Mac-style names the model may borrow.
                var mapped = keys.Select(k => k.Trim().ToLowerInvariant() switch { "cmd" or "command" => "ctrl", "option" => "alt", "return" => "enter", var o => o });
                if (Shortcut.Parse(mapped) is not { } shortcut) throw new SayException($"I don't know the key {string.Join(" + ", keys)}.");
                OnStep($"Pressing {shortcut.Label}", null);
                return await executor.Run(new PcAction.Press(shortcut), token);
            }
            case "scroll":
            {
                var down = Str(step, "direction")?.ToLowerInvariant() != "up";
                OnStep(down ? "Scrolling down" : "Scrolling up", screen.Window.Width > 0 ? screen.Window : null);
                return await executor.Scroll(down, app, token);
            }
            case "wait":
                OnStep("Waiting for it to load", null);
                await ScreenSettle.Wait("wait", ScreenSettle.Area(app.Window), token);
                return "Waited for the page";
            case "open_app":
                OnStep(Describe(step), null);
                return await executor.Run(new PcAction.OpenApp(Str(step, "app") ?? throw new SayException("Which app?")), token);
            case "open_url":
            case "search":
            {
                // "Open Maps and find coffee": the search is Maps' own, not the web's.
                if (sturdy && kind == "search" && Str(step, "query") is { Length: > 0 } query && !app.IsBrowser && SearchesInside(app.Name, whole))
                {
                    static bool Named(UiaScanner.TaskNode c) => c.Labels.Any(l => l.StartsWith("search", StringComparison.OrdinalIgnoreCase));
                    if (screen.Controls.FindIndex(c => ActionPolicy.IsTextRole(c.Role) && Named(c)) is >= 0 and var box)
                        return await Perform(new JsonObject { ["do"] = "type", ["id"] = box + 1, ["text"] = query, ["enter"] = true }, screen, token);
                    if (screen.Controls.FindIndex(Named) is >= 0 and var button)
                        throw new SayException($"That would search the web, not {app.Name}. Click “{Text.Brief(screen.Controls[button].Labels[0])}” [{button + 1}], then type into its field.");
                }
                var action = kind == "open_url" ? PcAction.Browsing(Str(step, "url"), null, null) : PcAction.Browsing(null, Str(step, "query"), Str(step, "site") ?? "google");
                if (action == null) throw new SayException("That isn't a web address I can open.");
                OnStep(Describe(step), null);
                return await executor.Run(action, token);
            }
            default:
                throw new SayException($"I don't know how to “{kind}”.");
        }
    }

    /// A sum for Calculator: a new one starts clean instead of joining what was left on the display,
    /// and Enter works it out.
    /// The goal is to search in this app, and says nothing of the web.
    public static bool SearchesInside(string app, string goal) => app.Length > 0 && goal.Contains(app, StringComparison.OrdinalIgnoreCase)
        && Regex.IsMatch(goal, @"(?i)\b(?:search|find|look (?:up|for))\b") && !Regex.IsMatch(goal, @"(?i)\b(?:web|online|internet|google|browser)\b");

    /// Enter, "=" or the Equals button.
    static bool IsEquals(JsonObject step, Screen screen) => Str(step, "do") switch
    {
        "key" => string.Join("+", step["keys"] is JsonArray list ? list.Select(k => k?.ToString() ?? "") : [Str(step, "key") ?? ""]).Trim().ToLowerInvariant() is "enter" or "return" or "=",
        "type" => Str(step, "text")?.Trim() == "=",
        "click" => ClickedLabel(step, screen)?.ToLowerInvariant() is "equals" or "=",
        _ => false,
    };

    async Task<string> Calculate(string sum, CancellationToken token)
    {
        if (char.IsDigit(sum[0]) && Shortcut.Parse(["escape"]) is { } clear)
            for (int i = 0; i < 2; i++) { await executor.Run(new PcAction.Press(clear), token); await Task.Delay(60, token); }
        await executor.Run(new PcAction.TypeText(sum.TrimEnd('=')), token);
        await Task.Delay(60, token);
        if (Shortcut.Parse(["enter"]) is { } equals) await executor.Run(new PcAction.Press(equals), token);
        return $"Typed \"{Text.Brief(sum)}\"";
    }

    // Words

    public static string? Str(JsonObject o, string key) =>
        o[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    public static int? Int(JsonNode? value)
    {
        if (value is not JsonValue v) return null;
        if (v.TryGetValue<int>(out var n)) return n;
        if (v.TryGetValue<double>(out var d)) return (int)d;
        if (v.TryGetValue<string>(out var s) && int.TryParse(s.Trim('[', ']', ' '), out var p)) return p;
        return null;
    }

    public static double? Number(JsonNode? value)
    {
        if (value is not JsonValue v) return null;
        if (v.TryGetValue<double>(out var d)) return d;
        if (v.TryGetValue<int>(out var n)) return n;
        if (v.TryGetValue<string>(out var s) && double.TryParse(s, System.Globalization.CultureInfo.InvariantCulture, out var p)) return p;
        return null;
    }

    static string Signature(JsonObject step)
    {
        var keys = new[] { "do", "id", "label", "text", "keys", "app", "url", "query", "x", "y", "direction", "formula", "of" };
        var parts = keys.Select(k => step[k]?.ToJsonString() ?? "").ToList();
        if (step["steps"] is JsonNode inner) parts.Add(inner.ToJsonString());
        return string.Join("|", parts);
    }

    public static string Describe(JsonObject step) => (Str(step, "do") ?? "") switch
    {
        "open_app" => $"Opening {Str(step, "app") ?? "the app"}",
        "open_url" => $"Going to {Str(step, "url") ?? "the page"}",
        "graph" => $"Graphing {Str(step, "formula")}",
        "derivative" => $"Graphing the derivative of {Str(step, "of")}",
        "screenshot" => "Taking a screenshot",
        "search" => $"Searching for “{Str(step, "query") ?? ""}”",
        "click" => Str(step, "label") is { } l ? $"Clicking “{l}”" : $"Clicking [{step["id"]?.ToJsonString() ?? "?"}]",
        "type" => $"Typing “{Text.Brief(Str(step, "text") ?? "")}”",
        var other => other.Length > 0 ? char.ToUpperInvariant(other[0]) + other[1..] : "A step",
    };

    static string KindName(string role) => role switch
    {
        "button" or "splitbutton" => "button",
        "link" => "link",
        "edit" or "combo box" => "field",
        "document" => "text area",
        "tabitem" => "tab",
        "checkbox" => "checkbox",
        "radiobutton" => "option",
        "menuitem" => "menu item",
        "listitem" or "treeitem" or "dataitem" => "row",
        "ocrtext" => "text on screen",
        _ => "control",
    };

    static string Cut(string s, int limit, string more = "...") => s.Length > limit ? s[..Math.Max(0, limit - more.Length)] + more : s;

    // Short on purpose: the model re-reads the whole prompt every step, so every word costs every step.
    const string Prompt = """
        You control a Windows PC step by step to reach the user's goal. Each turn: the goal, steps done, and the screen (app, numbered controls, some text).
        Reply with ONE JSON object only.
        {"do":"batch","steps":[...]} up to 6 obvious steps at once, best for forms and searches: {"do":"batch","steps":[{"do":"type","id":1,"text":"Alex"},{"do":"type","id":2,"text":"a@b.com"},{"do":"click","id":4}]}
        {"do":"click","id":3}
        {"do":"type","id":5,"text":"words","enter":true}  (clicks field 5 first; enter presses Enter)
        {"do":"key","keys":["ctrl","t"]}
        {"do":"scroll","direction":"down"}
        {"do":"open_app","app":"Notepad"}  {"do":"open_url","url":"https://..."}  {"do":"search","query":"..."}  {"do":"wait"}
        {"do":"done","say":"short result for the user"}
        Rules:
        - Use only ids from this list. To type in a field, type with its id; don't click it first.
        - Only what is on screen is listed. If what you need isn't there, scroll to find it.
        - Match the goal exactly: "AA" is not "AAA"; "cheapest" means compare the prices.
        - If a step failed, try another way.
        - Never buy, pay, send, delete or check out unless the goal says to. Never type passwords.
        - Human checks ("I am human", CAPTCHA): reply done saying the user must complete it.
        - Reply done as soon as the steps or screen show the goal is reached. Done ends the task; never use it for progress.
        """;

    /// For Performance. Qwen 3.5 typed the sample email from the prompt above into a real form, so the
    /// examples here hold no values it could copy, and the rules say where a value must come from.
    const string TunedPrompt = """
        You work a PC for the user, one reply at a time, until their goal is reached. Each turn shows what happened and the screen: the app in front, numbered controls, some text.
        Reply with ONE JSON object only, one of:
        {"do":"click","id":N}
        {"do":"type","id":N,"text":"..."}  types into field N, no click needed first. Add "enter":true to press Enter after.
        {"do":"type","text":"...","enter":true}  without id, only in an app with no field to type in. In Calculator type the whole sum and an equals sign: 48*12=, or 80*15/100= for a percentage
        {"do":"batch","steps":[...]}  up to 6 of the steps above at once, best for filling in a form
        {"do":"key","keys":["ctrl","s"]}  maximize is win up, full screen is f11, find is ctrl f
        {"do":"scroll","direction":"down"}
        {"do":"open_app","app":"..."}
        {"do":"open_url","url":"https://..."}
        {"do":"search","query":"..."}
        {"do":"wait"}  when something is still loading or a button isn't ready
        {"do":"done","say":"one short spoken sentence on the result"}
        Rules:
        - Every name, email, time and number you type comes from the goal, the steps so far or the screen. If one is missing, look for it; if you can't find it, reply done and say what is missing.
        - Read each control's name before using its number: a person goes in To, the words of a message go in Message.
        - Use only numbers listed now; they change when the screen does. If what you need isn't listed, scroll.
        - Match the goal exactly: "AA" is not "AAA"; "cheapest" means compare the prices.
        - If a step fails, wait and try once more, then try another way.
        - Do only what the goal asks: never make, add or change anything else.
        - A search is done once its results show, whatever they are. Open one only if the goal asks.
        - Never buy, pay, send, delete or check out unless the goal says to. Never type passwords.
        - Human checks ("I am human", CAPTCHA): reply done saying the user must do it.
        - Reply done once the screen shows the goal is reached, not before, and say only what you saw happen.
        """;

    const string Seeing = """


        No picture comes unless you reply {"do":"look"}. With a picture, click spots that have no id with {"do":"click_at","x":500,"y":300} (0 to 1000 across and down).
        """;
}
