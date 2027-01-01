using System.Diagnostics;
using System.Windows;
using System.Windows.Threading;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace Capsay;

/// The tray icon, model loading and the press / release flow. Everything here runs on the UI thread.
sealed class CapsayApp
{
    readonly Settings settings = Settings.Shared;
    readonly AppState state = AppState.Shared;
    readonly TranscriptionPipeline pipeline = new();
    readonly KeyMonitor keys = new();
    readonly AudioRecorder recorder = new();
    readonly FloatingHud hud = new();
    readonly PasteManager paster = new();
    readonly ConversationModel conversation = new();
    readonly ConversationPanel panel;
    readonly WakeListener wake = new();
    readonly InterruptListener interrupter = new();
    readonly HandsFreeLoop handsFree = new();
    /// Hands-free dictation: types what is said, sentence after sentence. The microphone stays open while one
    /// is being typed, so talking straight on loses nothing. No AI chat, no commands.
    readonly HandsFreeLoop dictation = new();
    bool dictating, dictationTurn;
    /// Sentences are typed one after another, in the order they were said.
    Task typing = Task.CompletedTask;
    readonly Forms.NotifyIcon tray = new();
    SettingsWindow? settingsWindow;

    CancellationTokenSource? speechLoad, cleanupLoad;
    Task speechTask = Task.CompletedTask, cleanupTask = Task.CompletedTask;
    bool speechReady;
    string? speechError;

    /// This conversation was started by name, so it closes itself when nobody speaks.
    bool startedByName;
    bool oneTurn; // the name was said on its own: listen for one request, then stop
    int nameCalls;
    enum Phase { Idle, Recording, Processing }
    Phase phase = Phase.Idle;
    /// Where the current recording goes. Fixed when the key goes down.
    enum Target { Paste, Conversation }
    Target target = Target.Paste;
    /// The current recording was opened by hands-free mode, not by holding the key.
    bool autoRecording, screenAsleep;
    DateTime pressedAt;
    int session;
    /// The last dictation pasted, for "scratch that".
    (uint pid, int length, long mark)? lastPaste;
    CancellationTokenSource? previewStop;
    Task preview = Task.CompletedTask;

    /// While a turn for the AI is recorded, shows what has been said so far, a moment behind.
    void StartPreview(int current)
    {
        previewStop?.Cancel();
        var stop = previewStop = new CancellationTokenSource();
        preview = Task.Run(async () =>
        {
            var last = "";
            while (!stop.IsCancellationRequested)
            {
                try { await Task.Delay(700, stop.Token); } catch { return; }
                var samples = recorder.Snapshot();
                if (samples.Length > 25 * AudioRecorder.SampleRate) samples = samples[^(25 * AudioRecorder.SampleRate)..];
                if (samples.Length < 8000) continue;
                var text = (await pipeline.Listen(samples, [.. settings.VocabularyTerms, settings.AssistantName])).Trim();
                if (stop.IsCancellationRequested || text.Length == 0 || text == last) continue;
                last = text;
                Ui(() => { if (session == current && phase == Phase.Recording) conversation.ShowLive(text); });
            }
        });
    }

    DispatcherTimer? readyUntil, holdLimit;

    /// Shorter than this is an accidental tap.
    static readonly TimeSpan MinimumHold = TimeSpan.FromMilliseconds(250), MaximumHold = TimeSpan.FromSeconds(295);

    public CapsayApp()
    {
        panel = new ConversationPanel(conversation, ExitConversation);
        panel.ToggleHandsFree = on => { if (on != handsFree.IsOn) DoubleControl(); };
        conversation.Executor.SetPanelClickThrough = on => { panel.SetClickThrough(on); conversation.Overlay.SetBarClickThrough(on); };
        // Tasks show Capsay's own cursor where it is working.
        InputInjector.ShowCursorAt = (x, y) => Application.Current.Dispatcher.InvokeAsync(() => conversation.Overlay.MoveCursor(x, y)).Task.Unwrap();
        // During a task the panel hides (it would cover the page) and the person's own input pauses
        // the task. A question for them still shows the panel.
        conversation.TaskRunningChanged += running =>
        {
            keys.WatchInput = running;
            panel.TaskRunning = running;
            SyncPanel();
        };
        conversation.Changed += SyncPanel;
    }

    public void Start()
    {
        ServerKey.Migrate();
        SetUpTray();
        OllamaInstaller.Tidy();
        Updater.Watch(s => tray.Text = s.Length > 0 ? s : "Capsay");
        keys.OnPress = BeginDictation;
        keys.OnCancel = CancelDictation;
        keys.OnRelease = EndDictation;
        keys.OnToggleConversation = ToggleConversation;
        keys.OnToggleHandsFree = ToggleHandsFree;
        keys.OnDoubleTap = DoubleTalkKey;
        keys.OnDoubleControl = DoubleControl;
        keys.OnEscape = () => { if (conversation.TaskRunning) conversation.EscapeDuringTask(); else ExitConversation(); };
        keys.OnTakeover = how => conversation.Takeover(how);
        keys.OnConfirm = () => { if (conversation.Pending != null) conversation.ResolveConfirmation(true); };
        conversation.Level = () => recorder.Level;
        conversation.StopListeningForGood = () => StopHandsFree("Hands-free off");
        recorder.OnInterruption = () =>
        {
            if (dictating) StopDictating("The microphone was disconnected"); else if (autoRecording) StopHandsFree("The microphone was disconnected"); else EndDictation();
        };
        // Never listen to an unattended PC.
        SystemEvents.PowerModeChanged += (_, e) => Ui(() =>
        {
            screenAsleep = e.Mode == PowerModes.Suspend;
            if (screenAsleep) { StopHandsFree(null); StopDictating(null); keys.Reset(); }
        });
        SystemEvents.SessionSwitch += (_, e) => Ui(() =>
        {
            screenAsleep = e.Reason is SessionSwitchReason.SessionLock or SessionSwitchReason.ConsoleDisconnect or SessionSwitchReason.RemoteDisconnect;
            if (screenAsleep) { StopHandsFree(null); StopDictating(null); keys.Reset(); }
        });

        dictation.CanListen = () => dictating && phase == Phase.Recording;
        dictation.IsSpeaking = dictation.IsAnswering = () => false;
        dictation.IsRecording = () => dictationTurn;
        dictation.Begin = () => dictationTurn = true;
        dictation.Finish = TypeWhatWasSaid;
        dictation.Abandon = () => dictationTurn = false;
        dictation.SpeechBegan = () => { };
        dictation.Trim = () => recorder.KeepLast(1.2);
        dictation.Loudness = () => recorder.TakeLoudness();
        dictation.Idle = () => StopDictating("Hands-free dictation off: nothing heard for 2 minutes");
        _ = MusicDip.Up(); // left low by a crash
        handsFree.CanListen = () => phase == Phase.Idle && conversation.IsOpen && conversation.CanListen;
        handsFree.IsSpeaking = () => conversation.IsSpeaking;
        handsFree.IsAnswering = () => conversation.Pending != null;
        handsFree.IsRecording = () => autoRecording;
        handsFree.Begin = BeginHandsFreeTurn;
        handsFree.Finish = () => { EndDictation(); if (oneTurn) StopHandsFree(null); };
        handsFree.Abandon = AbandonHandsFreeTurn;
        handsFree.SpeechBegan = () => { if (conversation.TaskRunning) conversation.StartListening(); conversation.SpeechBegan(); };
        handsFree.Trim = () => recorder.KeepLast(1.2);
        handsFree.Loudness = HandsFreeLoudness;
        handsFree.Idle = HandsFreeWentQuiet;

        foreach (var name in new[] { nameof(Settings.SttModel), nameof(Settings.SpeechModelPath), nameof(Settings.ModelsFolder) })
            settings.Watch(name, LoadSpeech);
        foreach (var name in new[] { nameof(Settings.CleanupModel), nameof(Settings.S1Styling), nameof(Settings.OllamaModel), nameof(Settings.CleanupModelPath), nameof(Settings.ModelsFolder) })
            settings.Watch(name, LoadCleanup);
        foreach (var name in new[] { nameof(Settings.AskModel), nameof(Settings.PcControl), nameof(Settings.ActionModel), nameof(Settings.ModelTier), nameof(Settings.AiModelPath), nameof(Settings.VisionModelPath) })
            settings.Watch(name, () => Ui(conversation.ModelChanged));
        foreach (var name in new[] { nameof(Settings.VoiceId), nameof(Settings.Butler) })
            settings.Watch(name, conversation.RefreshVoice);
        settings.Watch(nameof(Settings.SpeakRepliesByDefault), () => conversation.SpeakReplies = settings.SpeakRepliesByDefault);
        SetUpListeners();
        TimerCenter.Shared.OnFire = text =>
        {
            hud.ShowNotice(text);
            tray.ShowBalloonTip(8000, "Capsay", text, Forms.ToolTipIcon.None);
            conversation.Announce(text);
        };
        TimerCenter.Shared.Start();

        keys.Start();
        AppWatcher.Start();
        LoadSpeech();
        LoadCleanup();
        RefreshStatus();
        if (!File.Exists(Path.Combine(Paths.Roaming, ".welcomed")))
        {
            File.WriteAllText(Path.Combine(Paths.Roaming, ".welcomed"), "");
            tray.ShowBalloonTip(10000, "Capsay is running", $"Hold {Hotkeys.Name}, talk, release. The models download the first time (about 1.2 GB); Settings shows progress.", Forms.ToolTipIcon.Info);
            ShowSettings();
        }
        // Once, for new and updating users alike.
        if (!File.Exists(Path.Combine(Paths.Roaming, ".toured")))
        {
            File.WriteAllText(Path.Combine(Paths.Roaming, ".toured"), "");
            ShowTour();
        }
    }

    public void Stop()
    {
        wake.Stop();
        interrupter.Stop();
        conversation.Close();
        keys.Stop(); // gives Caps Lock back
        VolumeDip.Up().Wait(1000);
        MusicDip.Up().Wait(1500);
        pipeline.Shutdown();
        tray.Visible = false;
        tray.Dispose();
    }

    static void Ui(Action action) => Application.Current?.Dispatcher.BeginInvoke(action);

    // Models

    void LoadSpeech()
    {
        var model = settings.SttModel;
        speechLoad?.Cancel();
        var cts = new CancellationTokenSource();
        speechLoad = cts;
        var previous = speechTask;
        speechReady = false;
        speechError = null;
        state.SpeechStatus = "Loading...";
        RefreshStatus();
        speechTask = Run();

        async Task Run()
        {
            try { await previous; } catch { } // never hold two models in memory
            if (cts.IsCancellationRequested) return;
            try
            {
                await pipeline.LoadSpeech(model, fraction => Ui(() =>
                {
                    if (settings.SttModel != model || speechReady || cts.IsCancellationRequested) return;
                    state.SpeechStatus = fraction < 1 ? $"Downloading {(int)(fraction * 100)}%" : "Preparing...";
                    RefreshStatus();
                }), cts.Token);
                speechReady = true;
                state.SpeechStatus = "Ready";
            }
            catch (Exception e)
            {
                if (cts.IsCancellationRequested) return;
                speechError = e is SayException ? e.Message : $"Couldn't load the speech model: {e.Message}";
                state.SpeechStatus = "Failed: " + speechError;
                Log.Error("speech load failed: " + e);
            }
            RefreshStatus();
        }
    }

    void LoadCleanup()
    {
        var model = settings.CleanupModel;
        cleanupLoad?.Cancel();
        var cts = new CancellationTokenSource();
        cleanupLoad = cts;
        var previous = cleanupTask;
        state.CleanupStatus = model == CleanupModel.None ? "Off" : "Loading...";
        cleanupTask = Run();

        async Task Run()
        {
            await Task.Delay(50); // several settings change together
            try { await previous; } catch { }
            if (cts.IsCancellationRequested) return;
            try
            {
                await pipeline.LoadCleanup(model, settings.S1Styling, settings.OllamaModel, fraction => Ui(() =>
                {
                    if (settings.CleanupModel != model || state.CleanupStatus == "Ready" || cts.IsCancellationRequested) return;
                    state.CleanupStatus = fraction < 1 ? $"Downloading {(int)(fraction * 100)}%" : "Verifying...";
                }), cts.Token);
                state.CleanupStatus = model == CleanupModel.None ? "Off" : "Ready";
            }
            catch (Exception e)
            {
                if (cts.IsCancellationRequested) return;
                state.CleanupStatus = "Failed: " + (e is SayException ? e.Message : e.Message);
                Log.Error("cleanup load failed: " + e);
            }
        }
    }

    // Dictation

    void BeginDictation()
    {
        if (dictating) return; // already listening: what is said while the key is held is typed anyway
        wake.Yield();
        if (autoRecording)
        {
            // Holding the key during hands-free: this turn now ends on release instead of on a pause.
            autoRecording = false;
            pressedAt = DateTime.Now;
            if (conversation.TaskRunning) conversation.StartListening(); // the key holds the task still
            conversation.SpeechBegan();
            return;
        }
        if (phase != Phase.Idle) return;
        readyUntil?.Stop();
        target = conversation.IsOpen ? Target.Conversation : Target.Paste;
        if (!speechReady)
        {
            hud.ShowNotice(speechError == null ? $"Speech model: {state.SpeechStatus}" : "Speech model failed to load. See Settings.");
            return;
        }
        phase = Phase.Recording;
        var current = ++session;
        pressedAt = DateTime.Now;
        SetStatus("Listening");
        if (target == Target.Paste) hud.ShowListening(() => recorder.Level);
        else { conversation.StartListening(); StartPreview(current); } // also stops any reply being read aloud
        recorder.Start(error =>
        {
            if (error == null || session != current || phase != Phase.Recording) return;
            Fail(error);
        });
        holdLimit?.Stop();
        holdLimit = new DispatcherTimer { Interval = MaximumHold };
        holdLimit.Tick += (_, _) => { holdLimit?.Stop(); EndDictation(); };
        holdLimit.Start();
    }

    DateTime tapToggledAt;

    /// Shift followed the talk key: throw away what was being recorded.
    void CancelDictation()
    {
        // A quick tap had already switched Caps Lock; switch it back.
        if (DateTime.Now - tapToggledAt < TimeSpan.FromSeconds(0.5)) CapsLock.Toggle();
        tapToggledAt = default;
        if (phase != Phase.Recording || dictating) return;
        session++;
        _ = VolumeDip.Up();
        autoRecording = false;
        previewStop?.Cancel();
        holdLimit?.Stop();
        _ = recorder.Stop();
        phase = Phase.Idle;
        if (target == Target.Conversation) conversation.ListeningStopped();
        else hud.Hide();
        RefreshStatus();
    }

    async void EndDictation()
    {
        if (phase != Phase.Recording || dictating) return;
        phase = Phase.Processing;
        _ = VolumeDip.Up();
        holdLimit?.Stop();
        var current = session;
        var target = this.target;
        var released = Stopwatch.StartNew();
        var automatic = autoRecording;
        autoRecording = false;
        var tooShort = DateTime.Now - pressedAt < MinimumHold;
        // A quick tap is the normal Caps Lock (not in the AI panel, where Caps Lock is for talking).
        if (tooShort && target == Target.Paste && !automatic && Settings.Shared.TalkKey == TalkKey.CapsLock)
        {
            CapsLock.Toggle();
            tapToggledAt = DateTime.Now;
        }
        if (!tooShort)
        {
            SetStatus("Processing");
            if (target == Target.Paste) hud.ShowTranscribing(); else conversation.StartTranscribing();
        }
        previewStop?.Cancel();
        var speaking = preview;
        var samples = await recorder.Stop(); // first, so a late stop can't end the next recording
        try { await speaking; } catch { }
        // Leaving the conversation mid-turn abandons it; nothing may be sent or pasted afterwards.
        if (session != current) return;
        if (tooShort) { Finish(null); return; }
        try
        {
            var result = await pipeline.Process(samples, settings.VocabularyTerms, settings.BypassCleanup,
                t => target == Target.Conversation && !CommandRouter.IsCommand(t));
            if (session != current) return;
            var held = (DateTime.Now - pressedAt).TotalSeconds;
            // Asking for the microphone's name is slow, so it never holds up the text.
            _ = Task.Run(() => Log.Info($"recorded {samples.Length / (double)AudioRecorder.SampleRate:0.00} s from {AudioRecorder.CurrentName}, peak {AudioRecorder.Peak(samples):0.0000}, heard {result.Raw.Length} chars, cleaned {result.Text.Length} chars{(result.Fallback != null ? $" [{result.Fallback}]" : "")}"));
            if (target == Target.Paste && VoiceShortcuts.IsScratch(result.Raw)) { Scratch(); return; }
            var saved = target == Target.Paste ? VoiceShortcuts.Snippet(result.Raw, settings.Snippets) : null;
            // Cleanup may empty a bare "uh, okay", which can still answer a question.
            if (saved == null && result.Text.Length == 0 && !(target == Target.Conversation && result.Raw.Length > 0))
            {
                if (automatic) { Finish(null); return; }
                var why = AudioRecorder.Diagnose(samples, held);
                if (why != null && target == Target.Conversation) { Finish(null); conversation.CancelTurn(new SayException(why)); return; }
                Finish(why ?? "Heard sound but no words. Speak a little closer to the microphone, or pick another in Settings.");
                return;
            }
            if (target == Target.Conversation)
            {
                Finish(null);
                conversation.Hear(result.Text, result.Raw);
                return;
            }
            var front = ForegroundApp.Current();
            var text = await Spaced(saved ?? result.Text, front);
            if (session != current) return;
            await paster.Paste(text);
            NotePasted(text, front);
            var seconds = samples.Length / (double)AudioRecorder.SampleRate;
            state.LastTiming = $"{seconds:0.0} s of speech: {released.Elapsed.TotalMilliseconds:0} ms total (speech {result.SttMs:0}, cleanup {result.CleanupMs:0})";
            Log.Info(state.LastTiming + (result.Fallback != null ? $" [{result.Fallback}]" : ""));
            Finish(null, pasted: true);
        }
        catch (Exception e)
        {
            if (session != current) return;
            Log.Error("dictation failed: " + e);
            Fail(e);
        }
    }

    // Hands-free dictation

    /// The talk key tapped twice: hands-free dictation on or off. In the AI panel the key is for talking to it.
    async void DoubleTalkKey()
    {
        // The first tap switched Caps Lock; switch it back.
        if (DateTime.Now - tapToggledAt < TimeSpan.FromSeconds(1)) CapsLock.Toggle();
        tapToggledAt = default;
        if (dictating) { StopDictating("Hands-free dictation off"); return; }
        if (conversation.IsOpen) return;
        if (phase == Phase.Recording) CancelDictation(); // what the second tap began
        // Its microphone has to be closed first, and a dictation still being typed comes first too.
        await recorder.Stop();
        while (phase == Phase.Processing) await Task.Delay(20);
        StartDictating();
    }

    void StartDictating()
    {
        if (dictating || conversation.IsOpen || phase != Phase.Idle) return;
        if (!speechReady)
        {
            hud.ShowNotice(speechError == null ? $"Speech model: {state.SpeechStatus}" : "Speech model failed to load. See Settings.");
            return;
        }
        wake.Yield();
        readyUntil?.Stop();
        dictating = true;
        dictationTurn = false;
        target = Target.Paste;
        phase = Phase.Recording;
        var current = ++session;
        SetStatus("Listening");
        hud.StaysListening = () => recorder.Level;
        hud.ShowListening(hud.StaysListening);
        recorder.Start(error =>
        {
            if (error == null || session != current || !dictating) return;
            StopDictating(error.Message);
        });
        if (!dictating) return;
        System.Media.SystemSounds.Asterisk.Play();
        dictation.IdleLimit = 120;
        MusicDip.Down();
        dictation.Start();
    }

    /// What was said up to now is still typed.
    async void StopDictating(string? notice)
    {
        if (!dictating) return;
        var midSentence = dictation.IsHearing;
        dictation.Stop();
        _ = MusicDip.Up();
        dictating = dictationTurn = false;
        hud.StaysListening = null;
        phase = Phase.Idle;
        if (notice != null) hud.ShowNotice(notice); else hud.Hide();
        RefreshStatus();
        var rest = recorder.Stop();
        if (midSentence) typing = TypeAfter(typing, await rest);
    }

    void TypeWhatWasSaid()
    {
        dictationTurn = false; // the loop starts on the next sentence at once
        typing = TypeAfter(typing, recorder.Take());
    }

    async Task TypeAfter(Task before, float[] samples)
    {
        await before;
        try
        {
            var result = await pipeline.Process(samples, settings.VocabularyTerms, settings.BypassCleanup, _ => false);
            if (VoiceShortcuts.IsScratch(result.Raw)) { hud.ShowNotice(Scratched()); return; }
            var saved = VoiceShortcuts.Snippet(result.Raw, settings.Snippets);
            if (saved == null && result.Text.Length == 0) return;
            var front = ForegroundApp.Current();
            var text = await Spaced(saved ?? result.Text, front);
            await paster.Paste(text);
            NotePasted(text, front);
        }
        catch (Exception e)
        {
            Log.Error("dictation failed: " + e);
            hud.ShowNotice(e is SayException ? e.Message : "Something went wrong: " + e.Message);
        }
    }

    void NotePasted(string text, ForegroundApp? front)
    {
        if (front == null) return;
        if (text.Length > 0 && !char.IsWhiteSpace(text[^1])) keys.NotePasted(front.Pid);
        lastPaste = (front.Pid, text.Length, keys.Inputs);
    }

    /// Takes back the last paste, but only if nothing has been typed or clicked since.
    void Scratch() => Finish(Scratched());

    string Scratched()
    {
        var front = ForegroundApp.Current();
        if (lastPaste is not { } last || front == null || front.Pid != last.pid || keys.Inputs != last.mark)
            return "Nothing to remove: you've typed, clicked or changed apps since";
        lastPaste = null;
        // Ctrl+Z means something else in a terminal, so erase the characters there.
        if (ActionPolicy.Terminals.Contains(front.Process))
            for (var i = 0; i < last.length; i++) InputInjector.Tap(Native.VK_BACK);
        else InputInjector.Press(new Shortcut(["ctrl"], "z"));
        return "Removed";
    }

    /// Adds a space in front when the cursor sits right after existing text.
    async Task<string> Spaced(string text, ForegroundApp? front)
    {
        if (front == null) return text;
        var before = await SmartSpace.ReadQuickly(front.IsBrowser || front.IsChromium);
        return SmartSpace.Prefix(text, before, keys.LastInputIn(front.Pid)) + text;
    }

    void Fail(Exception error)
    {
        var message = error is SayException ? error.Message : "Something went wrong: " + error.Message;
        if (target == Target.Conversation)
        {
            Finish(null);
            conversation.CancelTurn(new SayException(message));
        }
        else Finish(message);
    }

    void Finish(string? notice, bool pasted = false)
    {
        previewStop?.Cancel();
        if (phase == Phase.Recording) _ = recorder.Stop();
        holdLimit?.Stop();
        phase = Phase.Idle;
        if (target == Target.Conversation) conversation.CancelTurn();
        if (notice != null) hud.ShowNotice(notice); else hud.Hide();
        if (!pasted) { RefreshStatus(); return; }
        SetStatus("Ready, pasted");
        readyUntil?.Stop();
        readyUntil = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.5) };
        readyUntil.Tick += (_, _) => { readyUntil?.Stop(); RefreshStatus(); };
        readyUntil.Start();
    }

    // Conversation

    void ToggleConversation()
    {
        if (conversation.IsOpen) ExitConversation(); else EnterConversation();
    }

    void EnterConversation()
    {
        if (conversation.IsOpen) return;
        StopDictating(null);
        keys.ConversationOpen = true;
        panel.Show();
        conversation.Open();
    }

    // Name and interruptions

    void SetUpListeners()
    {
        List<string> Vocabulary() => [.. settings.VocabularyTerms, settings.AssistantName];
        wake.Name = () => settings.AssistantName;
        wake.MayListen = () => speechReady && phase == Phase.Idle && !handsFree.IsOn && !conversation.IsSpeaking
            && conversation.Current is ConversationModel.Status.Ready or ConversationModel.Status.Confirming && DateTime.Now > conversation.QuietUntil && !screenAsleep;
        wake.Transcribe = samples => pipeline.Listen(samples, Vocabulary());
        wake.OnHeardName = () => { if (phase == Phase.Idle) hud.ShowNotice("Listening..."); };
        wake.OnWake = Called;
        interrupter.IsSpeaking = () => conversation.IsSpeaking && handsFree.IsOn;
        interrupter.SpokenText = () => conversation.SpokenText;
        interrupter.Name = () => settings.AssistantName;
        interrupter.Transcribe = samples => pipeline.Listen(samples, Vocabulary());
        interrupter.OnInterrupt = conversation.Interrupt;
        void Wake() { if (settings.WakeWord) wake.Start(); else wake.Stop(); }
        void Interrupt() { if (settings.Interrupting) interrupter.Start(); else interrupter.Stop(); }
        settings.Watch(nameof(Settings.WakeWord), Wake);
        settings.Watch(nameof(Settings.Interrupting), Interrupt);
        Wake();
        Interrupt();
    }

    /// Someone said the name. It buys one request: the next one needs the name again.
    async void Called(string rest)
    {
        if (phase != Phase.Idle || handsFree.IsOn) return;
        if (!conversation.IsOpen) startedByName = true;
        System.Media.SystemSounds.Asterisk.Play();
        EnterConversation();
        CloseWhenQuiet(++nameCalls);
        if (rest.Length == 0)
        {
            oneTurn = true;
            conversation.HandsFree = true;
            handsFree.IdleLimit = 8;
            handsFree.Start();
            return;
        }
        var text = settings.BypassCleanup ? rest : await pipeline.Polish(rest);
        if (conversation.IsOpen) conversation.Hear(text, rest);
    }

    /// A panel the name opened closes by itself after a quiet minute, so follow-ups still have the context.
    async void CloseWhenQuiet(int call)
    {
        while (call == nameCalls)
        {
            await Task.Delay(TimeSpan.FromSeconds(60));
            if (call != nameCalls || !startedByName || !conversation.IsOpen) return;
            if (phase == Phase.Idle && !handsFree.IsOn && conversation.Current is ConversationModel.Status.Ready && !conversation.IsSpeaking)
            {
                ExitConversation();
                return;
            }
        }
    }

    // Hands-free

    /// With the panel open, Ctrl tapped twice switches hands-free on or off and leaves the panel as it is.
    void DoubleControl()
    {
        if (!conversation.IsOpen) return;
        startedByName = false;
        ToggleHandsFree();
        if (handsFree.IsOn) System.Media.SystemSounds.Asterisk.Play();
    }

    void ToggleHandsFree()
    {
        if (handsFree.IsOn) { StopHandsFree(null); return; }
        if (!speechReady) { hud.ShowNotice($"Speech model: {state.SpeechStatus}"); return; }
        EnterConversation();
        conversation.HandsFree = true;
        startedByName = false;
        handsFree.IdleLimit = 120;
        handsFree.Start();
    }

    void StopHandsFree(string? notice)
    {
        if (!handsFree.IsOn) return;
        handsFree.Stop();
        _ = MusicDip.Up();
        oneTurn = false;
        conversation.HandsFree = false;
        if (notice != null) hud.ShowNotice(notice);
        RefreshStatus();
    }

    void HandsFreeWentQuiet()
    {
        if (conversation.TaskRunning) { handsFree.StillHere(); return; } // a long task isn't silence
        if (oneTurn) { StopHandsFree(null); return; } // back to waiting for the name
        StopHandsFree(handsFree.IdleLimit > 60 ? "Hands-free off: nothing heard for 2 minutes" : null);
    }

    void BeginHandsFreeTurn()
    {
        if (phase != Phase.Idle || !conversation.IsOpen) return;
        MusicDip.Down();
        target = Target.Conversation;
        phase = Phase.Recording;
        autoRecording = true;
        var current = ++session;
        pressedAt = DateTime.Now;
        SetStatus("Listening");
        conversation.WaitForSpeech();
        if (!conversation.TaskRunning) StartPreview(current); // the panel is hidden during a task
        recorder.Start(error =>
        {
            if (error == null || session != current || phase != Phase.Recording) return;
            StopHandsFree(error.Message);
        });
    }

    void AbandonHandsFreeTurn()
    {
        if (!autoRecording) return;
        _ = VolumeDip.Up();
        autoRecording = false;
        session++;
        previewStop?.Cancel();
        _ = recorder.Stop();
        phase = Phase.Idle;
        conversation.ListeningStopped();
        RefreshStatus();
    }

    /// Also notices when something else took over, such as a click on Confirm.
    double? HandsFreeLoudness()
    {
        switch (conversation.Current)
        {
            case ConversationModel.Status.Listening: break;
            case ConversationModel.Status.Acting when conversation.HearsTask && !conversation.IsSpeaking: break;
            case ConversationModel.Status.Ready or ConversationModel.Status.Confirming: conversation.WaitForSpeech(); break; // a card opened or closed under the open microphone
            default: AbandonHandsFreeTurn(); return null;
        }
        return recorder.TakeLoudness();
    }

    void SyncPanel()
    {
        keys.Confirming = conversation.IsOpen && conversation.Pending != null;
        if (!conversation.IsOpen) return;
        var show = !conversation.TaskRunning || conversation.Pending != null;
        if (show && !panel.IsVisible) panel.Show();
        else if (!show && panel.IsVisible) panel.Hide();
    }

    void ExitConversation()
    {
        if (!conversation.IsOpen) return;
        StopHandsFree(null);
        keys.ConversationOpen = false;
        if (target == Target.Conversation && phase != Phase.Idle)
        {
            session++; // whatever this turn was doing is now stale
            holdLimit?.Stop();
            previewStop?.Cancel();
            if (phase == Phase.Recording) _ = recorder.Stop();
            phase = Phase.Idle;
        }
        conversation.Close();
        panel.Hide();
        RefreshStatus();
    }

    // Status and tray

    void RefreshStatus()
    {
        if (phase != Phase.Idle) return;
        if (speechError != null) SetStatus(speechError);
        else if (!speechReady) SetStatus($"Speech model: {state.SpeechStatus}");
        else SetStatus($"Idle, hold {Hotkeys.Name} to talk");
    }

    void SetStatus(string text)
    {
        state.Status = text;
        var kind = text switch
        {
            "Listening" => TrayIcons.Kind.Listening,
            "Processing" => TrayIcons.Kind.Busy,
            _ when text == "Ready, pasted" || text == $"Idle, hold {Hotkeys.Name} to talk" => TrayIcons.Kind.Ready,
            _ when speechError != null => TrayIcons.Kind.Problem,
            _ => TrayIcons.Kind.Loading,
        };
        tray.Icon = TrayIcons.For(kind);
        var tip = "Capsay: " + text;
        tray.Text = tip.Length > 63 ? tip[..62] + "…" : tip;
    }

    void SetUpTray()
    {
        tray.Icon = TrayIcons.For(TrayIcons.Kind.Loading);
        tray.Text = "Capsay";
        tray.Visible = true;
        var menu = new Forms.ContextMenuStrip();
        menu.Opening += (_, _) => BuildMenu(menu);
        BuildMenu(menu);
        tray.ContextMenuStrip = menu;
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) ShowSettings(); };
    }

    void BuildMenu(Forms.ContextMenuStrip menu)
    {
        menu.Items.Clear();
        menu.Items.Add(new Forms.ToolStripMenuItem(state.Status) { Enabled = false });
        if (state.LastTiming.Length > 0) menu.Items.Add(new Forms.ToolStripMenuItem(state.LastTiming) { Enabled = false });
        menu.Items.Add(new Forms.ToolStripSeparator());
        Item(conversation.IsOpen ? $"Close Ask AI (Shift + {Hotkeys.Name})" : $"Ask AI (Shift + {Hotkeys.Name})", false, ToggleConversation);
        Item($"Hands-Free (Ctrl + Shift + {Hotkeys.Name})", handsFree.IsOn, ToggleHandsFree);
        Item($"Hands-Free Dictation (tap {Hotkeys.Name} twice)", dictating, () =>
        {
            if (dictating) { StopDictating("Hands-free dictation off"); return; }
            ExitConversation();
            StartDictating();
        });
        Item($"Listen for \"Hey {settings.AssistantName}\"", settings.WakeWord, () => settings.WakeWord = !settings.WakeWord);
        Item("PC Control", settings.PcControl, () => settings.PcControl = !settings.PcControl);
        Item("Speak AI Replies", conversation.SpeakReplies, () => conversation.SpeakReplies = !conversation.SpeakReplies);
        menu.Items.Add(new Forms.ToolStripSeparator());
        Item("Skip Cleanup (Fastest)", settings.BypassCleanup, () => settings.BypassCleanup = !settings.BypassCleanup);
        menu.Items.Add(new Forms.ToolStripSeparator());
        Item("Show Tour", false, ShowTour);
        Item("Send Feedback...", false, SendFeedback);
        Item("Settings...", false, ShowSettings);
        Item($"Check for updates... ({Updater.Current})", false, () => _ = Updater.Check(s => tray.Text = s.Length > 0 ? s : "Capsay"));
        Item("Quit Capsay", false, () => Application.Current.Shutdown());

        void Item(string title, bool on, Action action)
        {
            var item = new Forms.ToolStripMenuItem(title) { Checked = on };
            item.Click += (_, _) => Ui(action);
            menu.Items.Add(item);
        }
    }

    TourWindow? tourWindow;

    public void ShowTour()
    {
        if (tourWindow == null)
        {
            tourWindow = new TourWindow();
            tourWindow.Closed += (_, _) => tourWindow = null;
            tourWindow.Show();
        }
        tourWindow.Activate();
    }

    FeedbackWindow? feedbackWindow;

    void SendFeedback()
    {
        if (feedbackWindow == null)
        {
            feedbackWindow = new FeedbackWindow();
            feedbackWindow.Closed += (_, _) => feedbackWindow = null;
            feedbackWindow.Show();
        }
        feedbackWindow.Activate();
    }

    public void ShowSettings()
    {
        if (settingsWindow == null)
        {
            settingsWindow = new SettingsWindow();
            settingsWindow.Closed += (_, _) => settingsWindow = null;
            settingsWindow.Show();
        }
        if (settingsWindow.WindowState == WindowState.Minimized) settingsWindow.WindowState = WindowState.Normal;
        settingsWindow.Activate();
    }
}

/// The tray icon: a small keycap with a light that shows what Capsay is doing.
static class TrayIcons
{
    public enum Kind { Ready, Listening, Busy, Loading, Problem }
    static readonly Dictionary<Kind, System.Drawing.Icon> Cache = [];

    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr handle);

    public static System.Drawing.Icon For(Kind kind)
    {
        if (Cache.TryGetValue(kind, out var cached)) return cached;
        const int size = 32;
        using var bitmap = new System.Drawing.Bitmap(size, size);
        using (var g = System.Drawing.Graphics.FromImage(bitmap))
        {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            g.Clear(System.Drawing.Color.Transparent);
            using var path = Rounded(new System.Drawing.RectangleF(3, 4, 26, 24), 6);
            using var fill = new System.Drawing.SolidBrush(System.Drawing.Color.FromArgb(255, 0xF3, 0xF1, 0xEC));
            using var edge = new System.Drawing.Pen(System.Drawing.Color.FromArgb(255, 0x2A, 0x28, 0x25), 2);
            g.FillPath(fill, path);
            g.DrawPath(edge, path);
            var light = kind switch
            {
                Kind.Listening => System.Drawing.Color.FromArgb(0xFF, 0x4B, 0x3A),
                Kind.Busy => System.Drawing.Color.FromArgb(0xF2, 0xA6, 0x3B),
                Kind.Ready => System.Drawing.Color.FromArgb(0x3F, 0xB9, 0x5A),
                Kind.Problem => System.Drawing.Color.FromArgb(0xD9, 0x30, 0x25),
                _ => System.Drawing.Color.FromArgb(0x9A, 0x96, 0x8E),
            };
            using var dot = new System.Drawing.SolidBrush(light);
            g.FillEllipse(dot, 8, 9, 7, 7);
            using var bar = new System.Drawing.SolidBrush(System.Drawing.Color.FromArgb(255, 0x2A, 0x28, 0x25));
            g.FillRectangle(bar, 8, 20, 16, 3);
        }
        var handle = bitmap.GetHicon();
        var icon = (System.Drawing.Icon)System.Drawing.Icon.FromHandle(handle).Clone();
        DestroyIcon(handle);
        Cache[kind] = icon;
        return icon;
    }

    static System.Drawing.Drawing2D.GraphicsPath Rounded(System.Drawing.RectangleF r, float radius)
    {
        var path = new System.Drawing.Drawing2D.GraphicsPath();
        var d = radius * 2;
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }
}
