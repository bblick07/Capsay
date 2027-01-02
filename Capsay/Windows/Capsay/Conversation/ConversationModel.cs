using System.Text.RegularExpressions;
using System.Windows;

namespace Capsay;

/// The Ask AI conversation: what was said, what is happening, and the questions waiting for a yes or no.
/// Lives on the UI thread.
sealed class ConversationModel
{
    public abstract record Status
    {
        public sealed record Ready : Status;
        public sealed record Listening : Status;
        public sealed record Thinking : Status;
        public sealed record Replying : Status;
        public sealed record Acting : Status;
        public sealed record Confirming : Status;
        public sealed record Preparing(string What) : Status;

        public string Label => this switch
        {
            Ready => $"Hold {Hotkeys.Name} to speak",
            Listening => "Listening...",
            Thinking => "Thinking...",
            Replying => "Replying...",
            Acting => "Working...",
            Confirming => "Waiting for you",
            Preparing p => p.What,
            _ => "",
        };
    }

    /// A step that needs the user's click before it runs.
    public sealed record Confirmation(string Question, SpokenAnswer.Topic Topic)
    {
        public DateTime Shown { get; } = DateTime.Now;
    }

    public event Action? Changed;
    /// What is being said, as far as it is understood, while the person is still talking.
    public string LiveWords { get; private set; } = "";
    public void ShowLive(string text) { LiveWords = text; Notify(); }
    public List<ChatMessage> Messages { get; } = [];
    public Status Current { get; private set; } = new Status.Ready();
    public bool IsOpen { get; private set; }
    public string ModelName { get; private set; } = "";
    /// Listening by itself, turn after turn. Driven by HandsFreeLoop.
    bool handsFree;
    public bool HandsFree { get => handsFree; set { handsFree = value; Notify(); } }
    bool speakReplies;
    public bool SpeakReplies { get => speakReplies; set { speakReplies = value; if (!value) speaker.Stop(); Notify(); } }
    public Confirmation? Pending { get; private set; }
    /// What was heard instead of a yes or no, shown on the card.
    public string? UnclearAnswer { get; private set; }
    /// Live mic level while listening, for the status pill.
    public Func<float> Level = () => 0;
    /// When something else may be talking, hands-free should not listen to it.
    public DateTime QuietUntil { get; private set; } = DateTime.MinValue;

    public readonly ActionExecutor Executor = new();
    readonly DirectControls direct = new();
    readonly ReplySpeaker speaker = new();
    readonly Settings settings = Settings.Shared;
    TaskCompletionSource<bool>? answer;
    CancellationTokenSource? confirmationTimeout;
    CancellationTokenSource? reply;
    Task<OllamaModel>? preparation;
    Task? warming;
    string? lastSearch;
    int routineDepth;

    public ConversationModel()
    {
        speakReplies = settings.SpeakRepliesByDefault;
        Executor.Remind = async (text, token) =>
        {
            return (await direct.Run(DirectRequest.Reminding(text) ?? new DirectRequest.Reminder(Text.Capital(text), null), token))?.Text ?? "";
        };
        direct.Confirm = Ask;
        Executor.Confirm = Ask;
    }

    void Notify() => Changed?.Invoke();

    void SetStatus(Status s) { Current = s; Notify(); }

    void Append(ChatMessage m) { Messages.Add(m); Notify(); }

    /// The chosen voice changed.
    public void RefreshVoice() => speaker.RefreshVoice();

    // Lifecycle

    public void Open()
    {
        IsOpen = true;
        SetStatus(new Status.Ready());
        Prepare();
    }

    public void Close()
    {
        LiveWords = "";
        IsOpen = false;
        waiting.Clear();
        unsure = null;
        _ = VolumeDip.Up();
        CancelReply();
        SetStatus(new Status.Ready());
    }

    enum Kind { Ask, Act }

    /// Loads the small model so the first question is quick. If the action model is still
    /// warm from a moment ago, it answers instead and nothing is reloaded.
    void Prepare()
    {
        var task = PrepareModel();
        preparation = task;
        warming = WarmPrepared(task);
    }

    async Task<OllamaModel> PrepareModel()
    {
        if (settings.PcControl && await WarmActionModel() is { } warm) return warm;
        return await Resolve(settings.PcControl ? Kind.Act : Kind.Ask, CancellationToken.None); // loaded as commands need it
    }

    async Task WarmPrepared(Task<OllamaModel> task)
    {
        try
        {
            var model = await task;
            if (Current is Status.Preparing) SetStatus(reply == null ? new Status.Ready() : new Status.Thinking());
            if (!IsOpen || preparation != task || reply != null || (await OllamaClient.Running()).Contains(model.Name)) return;
            if (settings.PcControl) await ActionEngine.Warm(model); else await ConversationEngine.Warm(model);
        }
        catch (Exception e)
        {
            if (preparation != task || !IsOpen) return;
            if (Current is Status.Preparing) SetStatus(reply == null ? new Status.Ready() : new Status.Thinking());
            if (reply == null) Fail(e);
        }
    }

    Task<OllamaModel> Resolve(Kind kind, CancellationToken token)
    {
        var name = kind == Kind.Act ? ActionEngine.Fallback : ConversationEngine.DefaultModel;
        var ui = System.Windows.Application.Current.Dispatcher;
        void Progress(double f) => ui.BeginInvoke(() => ShowDownload(name, f));
        return kind == Kind.Act ? ActionEngine.Resolve(settings.ActionModel, Progress, token) : ConversationEngine.Resolve(AskChoice, Progress, token);
    }

    /// No model picked for questions: they go to the one picked for actions.
    string AskChoice => settings.AskModel.Length == 0 ? settings.ActionModel : settings.AskModel;

    async Task<OllamaModel?> WarmActionModel()
    {
        var running = await OllamaClient.Running();
        if (running.Count == 0 || LocalServer.Base != null) return null;
        List<OllamaModel> installed;
        try { installed = await OllamaClient.LocalModels(); } catch { return null; }
        var chosen = CustomModels.AiName ?? settings.ActionModel;
        var model = chosen.Length == 0 ? ActionEngine.Automatic(installed) : installed.FirstOrDefault(m => m.Name == chosen);
        return model != null && running.Contains(model.Name) ? model : null;
    }

    /// Loads what is needed after freeing the other model: only one is ever in memory.
    async Task<OllamaModel> Ready(Kind kind, CancellationToken token)
    {
        if (warming != null) { try { await warming; } catch { } }
        var model = await Resolve(kind, token);
        token.ThrowIfCancellationRequested();
        var running = await OllamaClient.Running();
        // A local server loads its own model.
        if (!running.Contains(model.Name) && !model.Name.StartsWith(LocalServer.Prefix))
        {
            var other = await ResolveInstalled(kind == Kind.Act ? Kind.Ask : Kind.Act);
            if (other != null && other != model.Name && running.Contains(other)) await OllamaClient.Unload(other);
            // Models from older versions (gemma3:1b, capsay-action:4b) may still be loaded.
            foreach (var name in running.Where(n => n != model.Name && n != other && ModelTiers.CapsayModels.Contains(n)))
                await OllamaClient.Unload(name);
            token.ThrowIfCancellationRequested();
            SetStatus(new Status.Preparing($"Loading {model.Name}..."));
            // Also leaves the checkpoint that keeps later commands fast.
            if (kind == Kind.Act) await ActionEngine.Warm(model);
        }
        token.ThrowIfCancellationRequested();
        SetStatus(new Status.Thinking());
        ModelName = model.Name;
        return model;
    }

    async Task<string?> ResolveInstalled(Kind kind)
    {
        var installed = await OllamaClient.LocalModels();
        if (CustomModels.AiName is { } custom) return custom;
        return kind == Kind.Act
            ? (settings.ActionModel.Length == 0 ? ActionEngine.Automatic(installed)?.Name : settings.ActionModel)
            : (AskChoice.Length == 0 ? ConversationEngine.Automatic(installed)?.Name : AskChoice);
    }

    void ShowDownload(string name, double fraction)
    {
        if (!IsOpen || Current is Status.Listening or Status.Replying) return;
        SetStatus(new Status.Preparing($"Downloading {name} {(int)(fraction * 100)}%"));
    }

    // Turns

    public void StartListening()
    {
        if (TaskRunning && Pending == null && agent != null)
        {
            // Talking to a running task steers it: hold the next step, keep everything done so far.
            steering++;
            agent.Pause();
            Overlay.Caption = "Listening...";
            SetStatus(new Status.Listening());
            return;
        }
        if (Pending != null)
        {
            // Answering the question: keep it up, and do not let it time out mid-word.
            confirmationTimeout?.Cancel();
            speaker.Stop();
        }
        else CancelReply();
        SetStatus(new Status.Listening());
    }

    /// Hands-free: the microphone is open but nobody has spoken yet, so an open question keeps its time limit.
    public void WaitForSpeech() { if (!HearsTask) SetStatus(new Status.Listening()); }

    public void ListeningStopped()
    {
        LiveWords = "";
        if (TaskRunning && Pending == null) { CancelTurn(); return; } // a held task goes on
        if (Current is Status.Listening) SetStatus(Pending == null ? new Status.Ready() : new Status.Confirming());
    }

    /// Hands-free: someone started talking.
    public void SpeechBegan()
    {
        if (HandsFree && (settings.TalkDuringTasks || !AudioOutput.IsPrivate)) VolumeDip.Down();
        if (Pending != null) confirmationTimeout?.Cancel();
    }

    public bool IsSpeaking => speaker.IsSpeaking;

    /// Ready for the next hands-free turn: nothing running and nothing being read aloud.
    public bool CanListen => DateTime.Now > QuietUntil && (Current is Status.Ready or Status.Confirming || HearsTask) && !speaker.IsSpeaking;

    /// The beta: hands-free keeps the microphone open while a task works. Only with Capsay's own
    /// models, which can tell a change from another job and from someone else in the room.
    public bool HearsTask => settings.TalkDuringTasks && HandsFree && TaskRunning && Pending == null && !sorting && taskModel is { } m && ActionEngine.Sturdy(m);

    public void StartTranscribing() { if (!(HandsFree && TaskRunning && Pending == null)) SetStatus(new Status.Thinking()); }

    public void CancelTurn(Exception? error = null)
    {
        LiveWords = "";
        if (TaskRunning && Pending == null)
        {
            // Nothing usable was heard: carry on, unless the words are still on their way to Hear().
            SetStatus(new Status.Acting());
            var turn = steering;
            _ = Task.Delay(400).ContinueWith(_ =>
            {
                if (steering == turn && TaskRunning && !Overlay.Paused) agent?.Resume();
            }, TaskScheduler.FromCurrentSynchronizationContext());
            return;
        }
        if (Pending != null)
        {
            SetStatus(new Status.Confirming());
            StartConfirmationTimeout();
        }
        else SetStatus(new Status.Ready());
        if (error != null) Fail(error);
    }

    /// Set by the app: "stop listening" turns hands-free off.
    public Action StopListeningForGood = () => { };

    /// What the user just said: an answer to the open question if it is one, otherwise a new message.
    public void Hear(string text, string raw)
    {
        LiveWords = "";
        if (HandsFree && Regex.IsMatch(text, @"(?i)^\W*(?:(?:ok|okay|please|you can|hey)\W+)*(?:stop listening(?: to me)?|(?:turn|switch) off (?:the )?hands[- ]free(?: mode)?|(?:turn |switch )?hands[- ]free (?:mode )?off)(?:\W+(?:now|please|thanks|thank you))*\W*$"))
        {
            Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = "Hands-free is off." });
            if (TaskRunning && Pending == null) ResumeTask(); // the job itself goes on
            StopListeningForGood();
            return;
        }
        if (TaskRunning && Pending == null && agent != null)
        {
            steering++;
            if (Regex.IsMatch(text, @"(?i)^(?:please )?(?:stop|cancel|never ?mind|quit|abort|that's enough)\b")
                && (!HearsTask || text.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length <= 3)) { StopTask("Stopped."); return; }
            if (text.Length == 0) { ResumeTask(); return; }
            if (settings.TalkDuringTasks && taskModel is { } model && ActionEngine.Sturdy(model)) { _ = Sort(text, agent, model); return; }
            // Told as one more note, a job whose steps Capsay had already lined up went on as before.
            if (taskModel is { } own && ActionEngine.Sturdy(own)) _ = Turn(text, agent); else Change(text, agent);
            return;
        }
        if (Pending is { } pending)
        {
            // The whole room can be heard in hands-free. Right after the card appears "okay" is an
            // answer; much later it is more likely someone talking.
            if (HandsFree && SpokenAnswer.IsCasual(raw) && DateTime.Now - pending.Shown > TimeSpan.FromSeconds(15))
            {
                UnclearAnswer = raw;
                Notify();
                return;
            }
            if ((SpokenAnswer.Parse(raw, pending.Topic) ?? SpokenAnswer.Parse(text, pending.Topic)) is { } spoken)
            {
                ResolveConfirmation(spoken == SpokenAnswer.Answer.Yes);
                return;
            }
            // Other voices must not cancel the card. A new command still does.
            if (HandsFree && !CommandRouter.IsCommand(text) && !(Correction.Strip(text) is { } meant && CommandRouter.IsCommand(meant)))
            {
                UnclearAnswer = raw;
                Notify();
                return;
            }
        }
        else if (settings.PcControl && SpokenAnswer.Bare(raw) != null && (Messages.Count == 0 || Messages[^1].Role == ChatMessage.Roles.Action))
        {
            // A late yes must not reach the model, which could repeat the last command.
            if (!HandsFree) Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = "Nothing is waiting for a yes or no.", IsError = true });
            return;
        }
        // "Actually", "wait", "hmm" on their own: the thought isn't finished, so do nothing yet.
        if (Pending == null && Regex.IsMatch(text, @"(?i)^\W*(?:actually|wait|hold on|hmm+|um+|uh+|so|okay so|well|and|but)\W*$")) return;
        if (text.Length > 0) Submit(text); // also declines an open question
    }

    // Talking to a running task (beta)

    /// Jobs said during a task, waiting for it to finish.
    readonly List<string> waiting = [];
    OllamaModel? taskModel;
    /// Working out what was just said.
    bool sorting;
    /// Words that could be either, until "Now, or after this?" is answered.
    string? unsure;

    string RunningHint => waiting.Count == 0 ? TaskOverlay.RunningHint : $"Next: {waiting[0]}" + (waiting.Count > 1 ? $" (+{waiting.Count - 1})" : "");

    void Change(string text, TaskAgent task)
    {
        Append(new ChatMessage { Role = ChatMessage.Roles.User, Text = text });
        task.Steer(text);
        ResumeTask();
        Overlay.Caption = "Got it: " + text;
    }

    async Task Sort(string text, TaskAgent task, OllamaModel model)
    {
        var asked = unsure;
        if (asked != null && TaskWords.Answer(text) is { } answered) { unsure = null; Take(answered, asked, task); return; }
        var byHand = Overlay.Paused; // paused by the mouse or a question: other voices don't resume it
        var held = !HandsFree;
        var turn = steering;
        task.Pause();
        sorting = true;
        TaskWords.Kind kind;
        try { kind = await TaskWords.Sort(text, Executor.TaskGoal ?? "", Overlay.Caption, [.. waiting], model); }
        finally { sorting = false; }
        if (!TaskRunning || agent != task || steering != turn) return;
        if (held && kind == TaskWords.Kind.Other) kind = TaskWords.Kind.Unsure; // holding the key means it is for Capsay
        // Someone else talking leaves the question open; its own timer still ends it.
        if (kind == TaskWords.Kind.Other && byHand) return;
        if (unsure == asked) unsure = null; // said again, more clearly
        if (kind == TaskWords.Kind.Change) { await Turn(text, task); return; }
        Take(kind, text, task);
    }

    /// The running job, rewritten with the change; without a usable rewrite the task just hears the words.
    async Task Turn(string text, TaskAgent task)
    {
        var at = steering;
        var goal = taskModel is { } model ? await TaskWords.Rewrite(Executor.TaskGoal ?? "", text, model) : null;
        if (!TaskRunning || agent != task || steering != at) return;
        if (goal == null) { Change(text, task); return; }
        if (goal == Executor.TaskGoal)
        {
            Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = $"I heard “{text}”, which didn't fit, so I carried on. Say it again if it was for me." });
            ResumeTask();
            return;
        }
        Append(new ChatMessage { Role = ChatMessage.Roles.User, Text = text });
        Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = "Changed to: " + goal });
        Executor.TaskGoal = goal;
        Overlay.Goal = char.ToUpperInvariant(goal[0]) + goal[1..];
        task.Turn(goal, text);
        ResumeTask();
        Overlay.Caption = "Got it: " + text;
    }

    void Take(TaskWords.Kind kind, string text, TaskAgent task)
    {
        switch (kind)
        {
            case TaskWords.Kind.Change: _ = Turn(text, task); break;
            case TaskWords.Kind.After:
                waiting.Add(TaskWords.Job(text));
                Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = "Next: " + waiting[^1] });
                ResumeTask();
                break;
            case TaskWords.Kind.Other: ResumeTask(); break;
            default:
                unsure = text;
                Overlay.Paused = true;
                Overlay.Caption = "Now, or after this?";
                Overlay.Hint = $"“{text}”";
                if (SpeakReplies) speaker.Add("Now, or after this?\n");
                // Nobody answers: it waits its turn, and the task goes on.
                _ = Task.Delay(12_000).ContinueWith(_ =>
                {
                    if (unsure == text && TaskRunning && agent == task) { unsure = null; Take(TaskWords.Kind.After, text, task); }
                }, TaskScheduler.FromCurrentSynchronizationContext());
                break;
        }
    }

    /// The task is over: the next job goes through everything a new request does, confirmations included.
    void StartNext()
    {
        if (waiting.Count == 0 || reply != null || !IsOpen) return;
        var next = waiting[0];
        waiting.RemoveAt(0);
        Append(new ChatMessage { Role = ChatMessage.Roles.User, Text = next });
        Begin(next);
    }

    public void Submit(string text)
    {
        CancelReply();
        Append(new ChatMessage { Role = ChatMessage.Roles.User, Text = text });
        Begin(text);
    }

    void Begin(string text)
    {
        SetStatus(new Status.Thinking());
        var cts = new CancellationTokenSource();
        reply = cts;
        _ = RunTurn(text, cts);
    }

    async Task RunTurn(string text, CancellationTokenSource cts)
    {
        try
        {
            await Respond(text, cts.Token);
            cts.Token.ThrowIfCancellationRequested();
            if (SpeakReplies) speaker.Finish();
            if (reply == cts) reply = null;
            SetStatus(new Status.Ready());
            StartNext();
        }
        catch (Exception e)
        {
            if (cts.IsCancellationRequested) return;
            speaker.Stop();
            if (reply == cts) reply = null;
            SetStatus(new Status.Ready());
            Fail(e);
            StartNext();
        }
    }

    /// The last thing asked for, in full, and the timer or event it made.
    (string Text, DateTime At, Made.Item? Made)? lastRequest;
    /// The full request behind a follow-up, for the models, which read what was said last.
    string? meant;
    /// The last reply was talk, not something done or looked up: the model that wrote it reads what comes next itself.
    bool chatting;

    /// Understood on its own, so it never needs the request before.
    bool IsComplete(string text) =>
        PhraseBook.Match(text) != null || PhraseBook.IsEdit(text) || DirectRequest.Parse(text) != null || TaskExtras.IsJob(text)
        || AssistantRequest.Parse(text, settings.Routines.Select(r => r.Name).ToList()) != null
        || QuickCommand.Parse(text, name => AppFinder.Installed(name) != null || AppFinder.Running(name) != null) != null;

    async Task Respond(string heard, CancellationToken token)
    {
        meant = null;
        var said = Correction.Misheard(heard);
        // A change of mind: act on what it asks for, never on the "no" or "actually" in front.
        var text = Correction.Strip(said) ?? said;
        // "Actually make it radius 4": about the graph made last, while it is still in front.
        if (settings.PcControl && Executor.LastFormula is { } formula && GraphChange.MayBe(text, Executor.Shapes.ContainsKey(formula)) && ActionExecutor.OnDesmos()
            && await ChangeGraph(text, formula, token)) return;
        var talked = chatting;
        chatting = false;
        var replaces = text != said && !FollowUp.Adds(text);
        // "Make it 10", "what about New York": the whole request those words stand for.
        if (lastRequest is { } last && !talked && DateTime.Now - last.At < TimeSpan.FromMinutes(15) && !IsComplete(FollowUp.Bare(text)) && FollowUp.MayBe(said)
            && !CommandRouter.AsksWhatHappened(text))
        {
            var model = await Ready(Kind.Act, token);
            if (ActionEngine.Sturdy(model))
            {
                var done = Messages.LastOrDefault(m => m.Role != ChatMessage.Roles.User)?.Text ?? "";
                var (kind, whole) = await FollowUp.Read(said, last.Text, done, model);
                token.ThrowIfCancellationRequested();
                replaces = kind == FollowUp.Kind.Change && !FollowUp.Adds(said);
                if (kind != FollowUp.Kind.New) { text = whole; meant = whole; }
            }
        }
        var made = Made.Last;
        try { await Route(text, token); }
        finally
        {
            // The new one is in place: the one it corrects goes. Nothing is removed when nothing took its place.
            if (replaces && made != null && made == lastRequest?.Made && Made.Last is { } now && now != made && now.Kind == made.Kind) made.Remove();
            lastRequest = (text, DateTime.Now, Made.Last == made ? null : Made.Last);
        }
    }

    /// False when the words turn out to be about something else.
    async Task<bool> ChangeGraph(string text, string last, CancellationToken token)
    {
        var (words, rest) = GraphChange.Split(text);
        // A formula of its own is a new graph, not a change: "graph y equals 2x".
        if (SpokenMath.Request(words, true) != null || TaskExtras.IsJob(words) && !GraphChange.RefersBack(words)) return false;
        var model = await Ready(Kind.Act, token);
        if (!ActionEngine.Sturdy(model)) return false;
        if (GraphChange.AnotherLine(words)) { Report("I can only change the last graph I made. Say the new one, and I'll add it."); return true; }
        SetStatus(new Status.Acting());
        var (kind, formula, shape) = await GraphChange.Ask(words, last, Executor.Shapes.GetValueOrDefault(last), model);
        token.ThrowIfCancellationRequested();
        if (kind == GraphChange.Kind.Other) return false;
        var done = kind == GraphChange.Kind.Add ? await Executor.Graph(formula, token) : await Executor.ChangeGraph(formula, token);
        if (shape != null) Executor.Shapes[formula] = shape;
        Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = done });
        if (rest != null) await RunTask(rest, token); else if (SpeakReplies) speaker.Add("Done.\n");
        return true;
    }

    /// Picks what handles this: nothing but code, the action model, or the question model.
    async Task Route(string text, CancellationToken token)
    {
        // "Never mind" asks for nothing; a model would make something of it.
        if (System.Text.RegularExpressions.Regex.IsMatch(PhraseBook.Tidy(text), @"^(?:never ?mind|forget it|nothing)$")) { Say("Okay."); return; }
        if (CommandRouter.AsksWhatHappened(text))
        {
            // The record, not a model's opinion of it.
            var last = Messages.LastOrDefault(m => m.Role == ChatMessage.Roles.Action);
            Say(last == null ? "I haven't done anything on your PC in this conversation." : last.IsError ? $"No. {last.Text}" : $"Yes: {last.Text}");
            return;
        }
        // Before the music and Siri-style rules, which also start with "play".
        if (settings.PcControl && SpokenMath.Request(text, ActionExecutor.OnDesmos(), Executor.LastFormula) is { } formula) { await Graph(formula, token); return; }
        // More than one formula, or something to do afterwards: a job of its own, with a step for each graph.
        if (settings.PcControl && ActionExecutor.OnDesmos() && Regex.IsMatch(text, @"(?i)^(?:(?:ok|okay|now|please|and)[,]?\s+)*(?:graph|plot)\b"))
        {
            if (ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await RunTask(text, token); return; }
            Report("I couldn't turn that into a formula, so I didn't type anything.");
            return;
        }
        // Graph this, then its derivative, then a screenshot: one job from the start, whatever is on the screen now.
        if (settings.PcControl && TaskExtras.IsJob(text) && ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await RunTask(text, token); return; }
        if (settings.PcControl && PhraseBook.IsEdit(text) && await EditSelection(text, token)) return;
        if (settings.PcControl && PhraseBook.Match(text) is { } listed) { await Perform([listed], token); return; }
        if (settings.PcControl && (QuickCommand.Video(text) ?? QuickCommand.SideBySide(text, name => AppFinder.Installed(name) != null)) is { } video) { await Perform(video, token); return; }
        var assistant = AssistantRequest.Parse(text, settings.Routines.Select(r => r.Name).ToList());
        if (assistant != null && !assistant.IsSiri && await Handle(assistant, token)) return;
        // Windows itself first; what only Siri could do on a Mac is left.
        if (DirectRequest.Parse(text) is { } request && await Handle(request, token)) return;
        if (settings.PcControl && !ActionEngine.Performing && FileFinder.MayAsk(text) && QuickCommand.Parse(text, name => AppFinder.Installed(name) != null) == null)
        {
            var model = await Ready(Kind.Act, token);
            FileFinder? wanted = null;
            if (model.Name == ModelTiers.Speed) try { wanted = await FileFinder.Ask(text, model); } catch (Exception e) when (e is not OperationCanceledException) { }
            token.ThrowIfCancellationRequested();
            if (wanted != null) { await Find(wanted, token); return; }
        }
        if (assistant != null && assistant.IsSiri && await Handle(assistant, token)) return;
        direct.ForgetFound();
        var command = CommandRouter.IsCommand(text);
        var kind = QuestionKind.Of(text);
        if (kind is QuestionKind.Clock clock) { Say(clock.Answer); return; }
        if (!settings.PcControl)
        {
            if (kind is QuestionKind.Live) { Report("I don't have live information. Turn on PC Control and I can look it up."); return; }
            if (kind is QuestionKind.Page) { Report("Turn on PC Control and I can read the page for you."); return; }
            // The question model cannot act, but would say it had.
            if (command) { Report("PC Control is off, so I can't do that. Turn it on at the top of this panel."); return; }
            await Answer(Kind.Ask, token);
            return;
        }
        if (CommandRouter.SendsFile(text))
        {
            // Everything up to the sending; the task ends by saying where the screenshot is.
            if (settings.PcControl && new TaskExtras(text) is { WantsSending: true, MakesFirst: true } && ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await RunTask(text, token); return; }
            Report("I can't send screenshots, photos or files.");
            return;
        }
        // "Go back to the first app": worked out from what was opened here, not left to the model.
        if (ActionEngine.AppByOrder(text, Messages) is { } byOrder) { await Perform([new PcAction.OpenApp(byOrder)], token); return; }
        // Jobs that take several steps on screen go straight to a task.
        if (TaskAgent.SiteSearch(text) is { } there && ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await Perform([new PcAction.Browse(there.Url, there.Label)], token); return; }
        if (TaskAgent.AskedOnline(text) is { } question && ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await RunTask($"look up {question} and tell me", token); return; }
        if (TaskHint.IsTask(text)) { await RunTask(text, token); return; }
        // "Open the page about Saturn and tell me ...", on a site: not about the page in front.
        if ((TaskAgent.SurelyOnSite(text) || TaskAgent.TheirSite(text) || ActionEngine.TellsAfter(text) && (TaskAgent.SomeWebsite(text) ?? TaskAgent.UnknownPlace(text)) != null) && !ActionPolicy.AsksToDeleteFiles(text) && ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await RunTask(text, token); return; }
        if (TaskAgent.AsksWeb(text) && ActionEngine.Sturdy(await Ready(Kind.Act, token))) { await RunTask(ActionEngine.TellsAfter(text) ? text : text.Trim(' ', '.', '?', '!') + " and tell me", token); return; }
        if (QuickCommand.Parse(text, name => AppFinder.Installed(name) != null || AppFinder.Running(name) != null) is { } step) { await Perform([step], token); return; }
        // "Study mode" with no such routine: a model would say it was running it.
        if (Regex.IsMatch(text, @"(?i)^(?:(?:run|start|begin|activate|turn on|go into|enter) )?(?:my |the )?(?:\w+ ){1,2}(?:mode|routine)[.!]?$"))
        {
            Report("There's no routine with that name. Add one in Settings, or say \"When I say ..., open Notepad and play music\".");
            return;
        }
        if (kind is QuestionKind.Page) { await ReadPage(text, token); return; }
        var lookup = Regex.IsMatch(text, @"(?i)\b(?:check|look up|find out|see)\b");
        if (kind is QuestionKind.Live && (!command || lookup)) { await LookUp(text, token); return; }
        if (command) { await Answer(Kind.Act, token); return; }
        // Already in memory, and the better of the two: no reason to swap it out for a question.
        // Performance answers in words or looks for itself: without its tools it made up "what did I download
        // this week". A follow-up on something just looked up still goes to the one that saw it.
        if (ActionEngine.Performing)
        {
            var saw = Messages.Take(Math.Max(0, Messages.Count - 1)).LastOrDefault(m => m.Role != ChatMessage.Roles.User)?.FromPage == true;
            await Answer(saw ? Kind.Ask : Kind.Act, token);
            return;
        }
        await Answer(await WarmActionModel() != null ? Kind.Act : Kind.Ask, token);
    }

    async Task Find(FileFinder search, CancellationToken token)
    {
        SetStatus(new Status.Acting());
        var reply = await direct.Find(search, token);
        token.ThrowIfCancellationRequested();
        if (reply.IsAction)
        {
            Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = reply.Text });
            if (SpeakReplies) speaker.Add(Polite(reply.Text) + ".\n");
        }
        else Say(reply.Text, reply.Data);
    }

    // Direct requests, routines and memory

    async Task<bool> Handle(DirectRequest request, CancellationToken token)
    {
        if (!settings.PcControl && request is DirectRequest.Wifi or DirectRequest.Bluetooth or DirectRequest.Call or DirectRequest.Directions
                or DirectRequest.PlayMusic or DirectRequest.Shuffle or DirectRequest.OpenFound or DirectRequest.Brightness)
        {
            Report("PC Control is off, so I can't do that.");
            return true;
        }
        SetStatus(new Status.Acting());
        try
        {
            var result = await direct.Run(request, token);
            if (result == null) return false;
            token.ThrowIfCancellationRequested();
            if (result.IsAction)
            {
                Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = result.Text });
                if (SpeakReplies) speaker.Add(Polite(result.Text) + ".\n");
            }
            else Say(result.Text, result.Data);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception e)
        {
            token.ThrowIfCancellationRequested();
            Report(e is SayException ? e.Message : "That didn't work: " + e.Message);
        }
        return true;
    }

    async Task<bool> Handle(AssistantRequest request, CancellationToken token)
    {
        switch (request)
        {
            case AssistantRequest.NoSiri s:
                Report($"Windows has no Siri, so I can't do \"{Text.Brief(s.Words)}\" yet.");
                break;
            case AssistantRequest.RunRoutine run:
                if (!settings.PcControl) { Report("PC Control is off, so I can't run routines."); return true; }
                if (RoutineStore.Named(run.Name) is not { } routine) return false;
                if (routineDepth > 0) { Report("A routine can't start another routine."); return true; }
                routineDepth++;
                try
                {
                    Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = $"Starting {routine.Name}" });
                    foreach (var raw in routine.Steps)
                    {
                        var step = raw.Trim();
                        if (step.Length == 0) continue;
                        token.ThrowIfCancellationRequested();
                        var failed = Messages.Count(m => m.Role == ChatMessage.Roles.Action && m.IsError);
                        await Respond(step, token); // the same checks and questions as if it were spoken
                        token.ThrowIfCancellationRequested();
                        if (Messages.Count(m => m.Role == ChatMessage.Roles.Action && m.IsError) > failed) { Report($"Stopped {routine.Name} at \"{step}\"."); return true; }
                        await Task.Delay(500, token);
                    }
                }
                finally { routineDepth--; }
                break;
            case AssistantRequest.NewRoutine nr:
                if (nr.Steps.Count == 0) return false;
                if (!await Ask($"Save routine \"{nr.Name}\"?\n" + string.Join("\n", nr.Steps.Select((s, i) => $"{i + 1}. {s}")), new(["save"], nr.Name)))
                {
                    Report("Not saved.");
                    return true;
                }
                token.ThrowIfCancellationRequested();
                RoutineStore.Put(nr.Name, nr.Steps);
                Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = $"Saved. Say \"{nr.Name}\" to run it." });
                break;
            case AssistantRequest.Remember r:
                MemoryStore.Add(r.Fact);
                Say("I'll remember that.");
                break;
            case AssistantRequest.Forget f:
                Say(MemoryStore.Remove(f.Words) is string gone ? $"Forgotten: {gone}" : "I don't have one clear memory matching that.");
                break;
            case AssistantRequest.Recall:
                var facts = MemoryStore.Facts();
                Say(facts.Count == 0 ? "You haven't asked me to remember anything yet." : "You asked me to remember: " + string.Join(". ", facts.TakeLast(12)) + ".");
                break;
        }
        return true;
    }

    /// Everything said aloud lately, for telling it apart from an interruption.
    public string SpokenText => string.Join(" ", speaker.Recent);

    /// A timer went off. Spoken only if replies are.
    public void Announce(string text)
    {
        if (SpeakReplies && IsOpen) speaker.Add(text + ".\n");
    }

    /// Someone cut in while a reply was being read.
    public void Interrupt()
    {
        CancelReply();
        SetStatus(new Status.Ready());
    }

    // Reading

    async Task LookUp(string text, CancellationToken token)
    {
        var words = QuestionKind.SearchWords(text);
        // The larger model reads tables and dates correctly where the small one guesses. Loads while the page does.
        var model = Ready(Kind.Act, token);
        SetStatus(new Status.Preparing("Looking it up..."));
        var page = await Reading(() => Executor.LookUp(words, token), token);
        if (page == null) { try { await model; } catch { } return; }
        lastSearch = words;
        await AnswerFrom(page, text, words, await model, token);
    }

    async Task ReadPage(string text, CancellationToken token)
    {
        var model = Ready(Kind.Act, token);
        SetStatus(new Status.Preparing("Reading the screen..."));
        var front = ForegroundApp.Current();
        var app = front != null && !front.IsSelf ? front.Name : AppWatcher.ForReading?.Name;
        // Qwen3-VL can look: a window with no text (a photo, a video) is still worth a picture.
        var look = QuestionKind.WantsPicture(text);
        PageReader.Page page;
        try { page = await Executor.ReadFront(token, QuestionKind.WantsWholePage(text)); }
        catch (SayException e) when (look && e.Message.StartsWith("I couldn't read any text")) { page = new PageReader.Page("", ""); }
        catch (OperationCanceledException) { throw; }
        catch (Exception e)
        {
            token.ThrowIfCancellationRequested();
            Report(e is SayException ? e.Message : "I couldn't read that: " + e.Message);
            try { await model; } catch { }
            return;
        }
        var loaded = await model;
        // A PDF or drawing often gives UI Automation nothing but the page around it. Asked about "the screen",
        // read what is visibly there.
        if (QuestionKind.AboutScreen(text) && AppWatcher.ForReading is { } seeing && Native.FrameOf(seeing.Window) is { Width: > 0 } shown)
        {
            var words = await ScreenGrab.RecognizeText(new Rect(shown.Left, shown.Top, shown.Width, shown.Height));
            var seen = string.Join("\n", words.Select(w => w.Text));
            if (seen.Length > 200) page = new PageReader.Page(seen.Length > 5200 ? seen[..5200] : seen, page.Url);
        }
        string? picture = null;
        if (look && loaded.CanSee)
        {
            var window = AppWatcher.ForReading is { } reading ? Native.FrameOf(reading.Window) : default;
            Rect? area = window.Width > 0 ? new Rect(window.Left, window.Top, window.Width, window.Height) : null;
            try { picture = await Task.Run(() => ScreenGrab.Jpeg(area), token); } catch (Exception e) when (e is not OperationCanceledException) { Log.Error("screen picture failed: " + e.Message); }
        }
        // "What does it say?" means about the thing just searched for, if that page is still in front.
        var about = lastSearch != null && ActionExecutor.IsResults(page.Url, lastSearch) ? lastSearch : Searched(page.Url);
        await AnswerFrom(page, text, about, loaded, token, app, picture);
    }

    static string? Searched(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u) || !u.Host.Contains("google.") || u.AbsolutePath != "/search") return null;
        return System.Web.HttpUtility.ParseQueryString(u.Query)["q"];
    }

    async Task<PageReader.Page?> Reading(Func<Task<PageReader.Page>> work, CancellationToken token)
    {
        try { return await work(); }
        catch (OperationCanceledException) { throw; }
        catch (Exception e)
        {
            token.ThrowIfCancellationRequested();
            Report(e is SayException ? e.Message : "I couldn't read that: " + e.Message);
            return null;
        }
    }

    async Task AnswerFrom(PageReader.Page page, string question, string? about, OllamaModel model, CancellationToken token,
        string? app = null, string? picture = null)
    {
        token.ThrowIfCancellationRequested();
        SetStatus(page.Text.Length > PageFocus.Most + 400 ? new Status.Preparing("Reading the whole page...") : new Status.Thinking());
        var excerpt = QuestionKind.WantsWholePage(question) ? page.Text : PageFocus.Excerpt(page.Text, question, lastPage);
        lastPage = new PageFocus.Sent(page.Text, excerpt);
        ChatMessage? bubble = null;
        var ui = System.Windows.Application.Current.Dispatcher;
        var held = "";
        bool holding = excerpt != page.Text, missing = false;
        void Show(string piece)
        {
            if (bubble == null)
            {
                bubble = new ChatMessage { Role = ChatMessage.Roles.Assistant, FromPage = true };
                Messages.Add(bubble);
                Current = new Status.Replying();
            }
            bubble.Text += piece;
            if (SpeakReplies) speaker.Add(piece);
            Notify();
        }
        // The first sentence of an answer from part of the page is checked before it is shown.
        void Release()
        {
            holding = false;
            missing = PageFocus.SaysMissing(held);
            if (!missing) Show(held);
        }
        await ConversationEngine.Read(excerpt, question, about, model, piece => ui.Invoke(() =>
        {
            if (token.IsCancellationRequested || missing) return;
            if (!holding) { Show(piece); return; }
            held += piece;
            if (held.Length >= 100 || System.Text.RegularExpressions.Regex.IsMatch(held, @"[.!?]\s")) Release();
        }), token, app, picture);
        token.ThrowIfCancellationRequested();
        if (holding && held.Length > 0) ui.Invoke(Release);
        if (!missing) return;
        // Not in that part: read the whole page.
        lastPage = new PageFocus.Sent(page.Text, page.Text);
        await ConversationEngine.Read(page.Text, question, about, model, piece => ui.Invoke(() =>
        {
            if (!token.IsCancellationRequested) Show(piece);
        }), token, app, picture);
    }

    PageFocus.Sent? lastPage;

    void Say(string text, bool data = false)
    {
        Append(new ChatMessage { Role = ChatMessage.Roles.Assistant, Text = text, FromPage = data });
        if (SpeakReplies) speaker.Add(text + "\n");
    }

    void Report(string text)
    {
        Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = text, IsError = true });
        if (SpeakReplies) speaker.Add(text + "\n");
    }

    async Task Answer(Kind kind, CancellationToken token)
    {
        var acting = kind == Kind.Act;
        var model = await Ready(kind, token);
        var history = Messages.ToList();
        if (meant != null && history.FindLastIndex(m => m.Role == ChatMessage.Roles.User) is >= 0 and var spoken) history[spoken] = new ChatMessage { Role = ChatMessage.Roles.User, Text = meant };
        ChatMessage? bubble = null;
        var whole = "";
        var ui = System.Windows.Application.Current.Dispatcher;
        void Receive(string piece) => ui.Invoke(() =>
        {
            if (token.IsCancellationRequested) return;
            whole += piece;
            // A command arrives as JSON; keep it off the screen and out of the speaker.
            if (acting && (PcAction.LooksLikeJson(whole) || string.IsNullOrWhiteSpace(whole))) return;
            chatting = true;
            if (bubble == null)
            {
                bubble = new ChatMessage { Role = ChatMessage.Roles.Assistant };
                Messages.Add(bubble);
                Current = new Status.Replying();
            }
            bubble.Text += piece;
            if (SpeakReplies) speaker.Add(piece);
            Notify();
        });
        if (acting)
        {
            await ActionEngine.Reply(history, model, Receive, token);
            token.ThrowIfCancellationRequested();
            if (bubble != null) return;
            var asked = history.LastOrDefault(m => m.Role == ChatMessage.Roles.User)?.Text;
            // The model can't see the screen, but it can ask for it to be read.
            // "Open Reuters, then read the screen": only the reading was done, of whatever was in front.
            if (settings.PcControl && ActionEngine.SturdyNow && asked != null && whole.Contains("\"read_screen\"") && (whole.Contains("\"browser_action\"") || whole.Contains("\"open_app\""))) { await RunTask(asked, token); return; }
            if (whole.Contains("\"read_screen\"") && asked != null) { await ReadPage(asked, token); return; }
            if (FileFinder.Read(whole) is { } search) { await Find(search, token); return; }
            // "I'm cold" asks for nothing that can be done here.
            if (asked != null && TaskGoal(whole) == asked && ActionEngine.IsRemark(asked)) { await Answer(Kind.Ask, token); return; }
            // A job of many steps, or one that needs to look between steps, runs as a task.
            if ((TaskGoal(whole) ?? (TooManySteps(whole) ? asked : null)) is { } goal) { await RunTask(goal, token); return; }
            var steps = PcAction.Parse(whole);
            // "Add batteries to my cart" answered with only "open Amazon": do the whole job.
            if (steps.All(s => s is PcAction.Browse or PcAction.OpenApp) && asked != null && TaskHint.AsksForMoreThanOpening(asked)) { await RunTask(asked, token); return; }
            // "23", "×", "19" typed blind, one after another: a job that looks at the screen checks itself and can be changed halfway.
            if (settings.PcControl && ActionEngine.SturdyNow && asked != null && steps.Count(s => s is PcAction.TypeText) > 1) { await RunTask(asked, token); return; }
            await Perform(steps, token);
        }
        else await ConversationEngine.Reply(history, model, Receive, token);
    }

    // PC Control

    /// "Fix the grammar in what I just wrote": rewrites the selected text and pastes it back.
    /// False when nothing is selected and "that" can only mean the last answer, which the model then redoes.
    async Task<bool> EditSelection(string instruction, CancellationToken token)
    {
        var paster = new PasteManager();
        var text = await paster.CopySelection();
        if (text == null)
        {
            if (Messages.Take(Messages.Count - 1).LastOrDefault(m => m.Role != ChatMessage.Roles.User)?.Role == ChatMessage.Roles.Assistant) return false;
            Report("Select the text first, then ask again."); return true;
        }
        if (text.Length > 2000) { Report("That's a lot of text. Select a few paragraphs at a time."); return true; }
        var model = await Ready(Kind.Act, token);
        if (LocalServer.HidesScreen(model.Name)) { Report(LocalServer.ScreenRefused); return true; }
        var result = await ConversationEngine.Rewrite(text, instruction, model, token);
        token.ThrowIfCancellationRequested();
        if (result.Length == 0) { Report("I couldn't rewrite that, so I left it alone."); return true; }
        await paster.Paste(result);
        Messages.Add(new ChatMessage { Role = ChatMessage.Roles.Action, Text = "Rewrote the selected text. Undo brings the old one back." });
        if (SpeakReplies) speaker.Add("Done.\n");
        Notify();
        return true;
    }

    string Polite(string done) => Manner.Done(done, settings.Butler, settings.AddressAs, Messages.Count);

    /// Stops at the first step that fails or is declined.
    /// "Click Captain Sparklez Hunger Games on YouTube" when no one title says all that: search for it
    /// and take the first video. Short labels are buttons, and stay an error.
    static List<PcAction>? SearchFor(string label)
    {
        var m = System.Text.RegularExpressions.Regex.Match(label, @"^(?i)(.+?)\s+on\s+youtube$");
        return m.Success && m.Groups[1].Value.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length >= 3
            ? QuickCommand.Video($"watch {m.Groups[1].Value} on YouTube") : null;
    }

    async Task Graph(string formula, CancellationToken token)
    {
        SetStatus(new Status.Acting());
        Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = await Executor.Graph(formula, token) });
        if (SpeakReplies) speaker.Add("Graphed.\n");
    }

    async Task Perform(List<PcAction> steps, CancellationToken token)
    {
        for (int i = 0; i < steps.Count; i++)
        {
            token.ThrowIfCancellationRequested();
            SetStatus(new Status.Acting());
            // A click right after opening a page must not land on the page that was there before.
            if (i > 0 && steps[i - 1] is PcAction.Browse opened && steps[i] is PcAction.Click) await ScreenSettle.WaitForPage(opened.Url, 2500, token);
            else if (i > 0) await Task.Delay(300, token);
            try
            {
                var done = await Executor.Run(steps[i], token);
                token.ThrowIfCancellationRequested();
                Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = done });
                if (SpeakReplies) speaker.Add(Polite(done) + ".\n");
            }
            catch (OperationCanceledException) { throw; }
            catch (NotFoundException) when (steps[i] is PcAction.Click missed && SearchFor(missed.Label) is { } instead)
            {
                await Perform(instead, token);
            }
            catch (Exception e)
            {
                token.ThrowIfCancellationRequested();
                var left = steps.Count - i - 1;
                var message = e is SayException ? e.Message : "That didn't work: " + e.Message;
                Append(new ChatMessage { Role = ChatMessage.Roles.Action, IsError = true, Text = message + (left > 0 ? $" ({left} more step{(left == 1 ? "" : "s")} skipped)" : "") });
                return;
            }
        }
    }

    // Tasks

    /// Drawn over the screen while a task runs.
    public readonly TaskOverlay Overlay = new();
    /// True while a task is working the PC.
    public bool TaskRunning { get; private set; }
    /// The panel hides during a task (it would cover the page); it comes back for a question.
    public event Action<bool>? TaskRunningChanged;
    TaskAgent? agent;
    DateTime escapeAt = DateTime.MinValue;
    /// Input from the person is ignored until then (right after Resume, the hand is still on the mouse).
    DateTime takeoverQuietUntil = DateTime.MinValue;
    /// Bumped whenever the person starts talking to a running task.
    int steering;

    static string? TaskGoal(string reply)
    {
        if (!reply.Contains("\"do_task\"")) return null;
        var o = TaskAgent.Parse(reply.Replace("\"action\"", "\"do\""));
        return o != null && TaskAgent.Str(o, "goal") is { Length: > 0 } goal ? goal : null;
    }

    static bool TooManySteps(string reply)
    {
        try { PcAction.Parse(reply); return false; }
        catch (SayException e) { return e.Message.StartsWith("That takes more than"); }
    }

    /// Works on the PC step by step, looking at the screen between steps, until the goal is met.
    async Task RunTask(string goal, CancellationToken token)
    {
        if (!settings.PcControl) { Report("PC Control is off, so I can't do that."); return; }
        // The same model that answers works the screen: nothing is swapped in.
        var model = await Ready(Kind.Act, token);
        var task = new TaskAgent(Executor, model, model.CanSee);
        agent = task;
        taskModel = model;
        Overlay.OnPause = () => PauseTask(null);
        Overlay.OnResume = ResumeTask;
        Overlay.OnStop = () => StopTask("Stopped.");
        task.OnStep = (caption, rect) => Overlay.Step(caption, rect);
        task.OnProgress = (part, parts, step) => Overlay.Progress =
            string.Join(" · ", new[] { parts > 1 ? $"Part {part} of {parts}" : "", step > 0 ? $"Step {step}" : "" }.Where(s => s.Length > 0));
        task.OnNeedsPerson = why =>
        {
            PauseTask(why);
            Overlay.Hint = why; // the panel is hidden during a task, so say it on the bar
            System.Media.SystemSounds.Exclamation.Play();
            if (SpeakReplies) speaker.Add(why + "\n");
        };
        task.OnPersonDone = () =>
        {
            ResumeTask();
            takeoverQuietUntil = DateTime.Now.AddSeconds(4); // their hand is still on the mouse
        };
        task.OnDone = (text, failed) => Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = text, IsError = failed });
        Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = "Working on it: " + goal });
        if (SpeakReplies) speaker.Add("On it.\n");
        TaskRunning = true;
        SetStatus(new Status.Acting());
        var app = AppWatcher.ForReading;
        var frame = app != null ? Native.FrameOf(app.Window) : default;
        Overlay.Show(frame.Width > 0 ? new Rect(frame.Left, frame.Top, frame.Width, frame.Height) : null);
        Overlay.Goal = goal.Length > 0 ? char.ToUpperInvariant(goal[0]) + goal[1..] : "";
        takeoverQuietUntil = DateTime.Now.AddSeconds(1);
        Executor.TaskGoal = goal;
        TaskRunningChanged?.Invoke(true);
        try
        {
            var summary = await task.Run(goal, token);
            token.ThrowIfCancellationRequested();
            Say(summary);
        }
        finally
        {
            Overlay.Hide();
            TaskRunning = false;
            agent = null;
            unsure = null;
            Executor.TaskGoal = null;
            TaskRunningChanged?.Invoke(false);
            Notify();
        }
    }

    /// Esc once shows how to stop; twice within two seconds stops.
    public void EscapeDuringTask()
    {
        if ((DateTime.Now - escapeAt).TotalSeconds < 2) StopTask("Stopped.");
        else
        {
            escapeAt = DateTime.Now;
            Overlay.Hint = "Press Esc again to stop";
        }
    }

    /// The person took the mouse or started typing: they want the PC for a moment.
    public void Takeover(string how)
    {
        if (!TaskRunning || Pending != null || DateTime.Now < takeoverQuietUntil) return;
        PauseTask(how == "keys" ? "You started typing, so I paused." : "You clicked, so I paused.");
    }

    /// Holds the task before its next step. `why` goes in the chat.
    void PauseTask(string? why)
    {
        if (!TaskRunning || agent == null || agent.IsPaused) return;
        agent.Pause();
        Overlay.Paused = true;
        Overlay.Hint = "Resume when you're ready, or Stop";
        if (why != null) Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = why });
    }

    void ResumeTask()
    {
        if (!TaskRunning || agent == null) return;
        takeoverQuietUntil = DateTime.Now.AddSeconds(1.5);
        Overlay.Paused = false;
        Overlay.Hint = RunningHint;
        SetStatus(new Status.Acting());
        agent.Resume();
    }

    void StopTask(string why)
    {
        if (!TaskRunning) return;
        CancelReply(); // cancels the task's turn; RunTask tidies up
        agent?.Resume(); // let a paused task see that it was cancelled
        Overlay.Hide();
        Append(new ChatMessage { Role = ChatMessage.Roles.Action, Text = waiting.Count == 0 ? why : why + " What was waiting is dropped too." });
        waiting.Clear();
        SetStatus(new Status.Ready());
    }

    async Task<bool> Ask(string question, SpokenAnswer.Topic topic)
    {
        ResolveConfirmation(false);
        if (!IsOpen) return false;
        SetStatus(new Status.Confirming());
        if (SpeakReplies) speaker.Add(question + " Say yes or no.\n");
        var waiting = new TaskCompletionSource<bool>();
        answer = waiting;
        UnclearAnswer = null;
        Pending = new Confirmation(question, topic);
        StartConfirmationTimeout();
        Notify();
        return await waiting.Task;
    }

    void StartConfirmationTimeout()
    {
        confirmationTimeout?.Cancel();
        var cts = new CancellationTokenSource();
        confirmationTimeout = cts;
        _ = Task.Delay(TimeSpan.FromSeconds(30), cts.Token).ContinueWith(t =>
        {
            if (!t.IsCanceled) ResolveConfirmation(false);
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    public void ResolveConfirmation(bool approved)
    {
        confirmationTimeout?.Cancel();
        Pending = null;
        var waiting = answer;
        answer = null;
        if (waiting != null) Current = new Status.Acting();
        Notify();
        waiting?.TrySetResult(approved);
    }

    public void Clear()
    {
        CancelReply();
        Messages.Clear();
        lastRequest = null;
        if (Current is not Status.Listening) Current = new Status.Ready();
        Notify();
    }

    /// Settings changed which model to use, or PC Control was switched.
    public void ModelChanged()
    {
        CancelReply();
        preparation = null;
        ModelName = "";
        if (IsOpen) Prepare();
        Notify();
    }

    void CancelReply()
    {
        InputHold.Holds++; // a step already under way must not finish its click
        reply?.Cancel();
        reply = null;
        ResolveConfirmation(false); // cancelled first, so a declined step cannot continue
        speaker.Stop();
        if (Current is not Status.Listening) Current = new Status.Ready();
        Notify();
    }

    void Fail(Exception e)
    {
        var message = e is SayException ? e.Message : e is TaskCanceledException ? "That took too long." : e.Message;
        Log.Error("conversation: " + message);
        Append(new ChatMessage { Role = ChatMessage.Roles.Assistant, Text = message, IsError = true });
    }
}
