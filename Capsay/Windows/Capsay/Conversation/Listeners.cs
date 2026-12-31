using System.Windows.Threading;

namespace Capsay;

/// Keeps a conversation going without the key: listen, notice the end of a sentence,
/// answer, listen again. The microphone is closed while Capsay thinks, acts or speaks,
/// so it never hears itself.
sealed class HandsFreeLoop
{
    public Func<bool> CanListen = () => false;   // the conversation is ready for a turn
    public Func<bool> IsSpeaking = () => false;  // a reply is being read aloud
    public Func<bool> IsAnswering = () => false; // a yes-or-no card is up
    public Func<bool> IsRecording = () => false; // a hands-free recording is open
    public Action Begin = () => { }, Finish = () => { }, Abandon = () => { }, SpeechBegan = () => { }, Trim = () => { }, Idle = () => { };
    public Func<double?> Loudness = () => null;

    const double Tick = 0.05;
    /// Seconds without speech before it switches itself off.
    public double IdleLimit = 120;
    DispatcherTimer? timer;
    SpeechEndpointer endpointer = new();
    double settle, waiting, sinceTrim;
    double? roomFloor;

    public bool IsOn => timer != null;
    /// Someone is in the middle of saying something.
    public bool IsHearing => IsOn && IsRecording() && endpointer.Current == SpeechEndpointer.State.Speaking;

    public void Start()
    {
        if (timer != null) return;
        settle = 0; waiting = 0; roomFloor = null;
        timer = new DispatcherTimer(DispatcherPriority.Normal) { Interval = TimeSpan.FromSeconds(Tick) };
        timer.Tick += (_, _) => Step(Tick);
        timer.Start();
    }

    public void StillHere() => waiting = 0;

    public void Stop()
    {
        timer?.Stop();
        timer = null;
        if (IsRecording()) Abandon();
    }

    void Step(double dt)
    {
        if (!IsRecording())
        {
            // Let the tail of a spoken reply fade. Otherwise listen at once: people answer quickly.
            settle = IsSpeaking() ? 0.3 : Math.Max(0, settle - dt);
            if (CanListen() && settle == 0)
            {
                endpointer = new SpeechEndpointer(roomFloor, IsAnswering());
                sinceTrim = 0;
                Begin();
            }
            return;
        }
        if (Loudness() is not double rms) return; // microphone still opening
        var before = endpointer.Current;
        switch (endpointer.Update(rms, dt))
        {
            case SpeechEndpointer.State.Waiting:
                waiting += dt;
                roomFloor = endpointer.Floor;
                sinceTrim += dt;
                if (sinceTrim >= 1) { sinceTrim = 0; Trim(); }
                if (waiting >= IdleLimit) Idle();
                break;
            case SpeechEndpointer.State.Speaking:
                waiting = 0;
                if (before == SpeechEndpointer.State.Waiting) SpeechBegan();
                break;
            case SpeechEndpointer.State.Ended:
                waiting = 0;
                Finish();
                break;
        }
    }
}

/// Listens for the name with the speech model that is already loaded, so it costs no extra
/// memory. Only stretches of speech are transcribed, on this PC; anything that does not
/// start with the name is dropped at once and never stored, logged or sent.
sealed class WakeListener
{
    const double Tick = 0.05, Longest = 12.0; // a call to the assistant is short; longer is conversation

    public Func<string> Name = () => "Jarvis";
    /// False while something else is using the microphone or Capsay is speaking.
    public Func<bool> MayListen = () => false;
    public Func<float[], Task<string>> Transcribe = _ => Task.FromResult("");
    /// Called with whatever followed the name.
    public Action<string> OnWake = _ => { };
    /// Called as soon as the name is heard, while the person is still talking.
    public Action OnHeardName = () => { };
    Task? peek;
    bool peeked;

    readonly AudioRecorder recorder = new();
    DispatcherTimer? timer;
    SpeechEndpointer endpointer = new();
    double? roomFloor;
    bool open, checking;
    double speech, sinceTrim;

    public bool IsOn => timer != null;

    public void Start()
    {
        if (timer != null) return;
        timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(Tick) };
        timer.Tick += (_, _) => Step();
        timer.Start();
    }

    public void Stop()
    {
        timer?.Stop();
        timer = null;
        Close();
    }

    /// Frees the microphone right away, for a dictation that is about to start.
    public void Yield() => Close();

    void Close()
    {
        if (!open) return;
        open = false;
        _ = recorder.Stop();
    }

    void Step()
    {
        if (checking) return;
        if (!MayListen()) { Close(); return; }
        if (!open)
        {
            open = true;
            Begin();
            recorder.Start(error => { if (error != null) open = false; });
            return;
        }
        if (recorder.TakeLoudness() is not double rms) return;
        switch (endpointer.Update(rms, Tick))
        {
            case SpeechEndpointer.State.Waiting:
                speech = 0;
                roomFloor = endpointer.Floor;
                sinceTrim += Tick;
                if (sinceTrim >= 1) { sinceTrim = 0; recorder.KeepLast(1.0); }
                break;
            case SpeechEndpointer.State.Speaking:
                speech += Tick;
                // Don't wait for the sentence to end to show it was heard.
                if (!peeked && speech >= 0.6) { peeked = true; peek = Peek(); }
                if (speech > Longest) { Begin(); recorder.KeepLast(0.2); } // not talking to us
                break;
            case SpeechEndpointer.State.Ended:
                Check();
                break;
        }
    }

    void Begin()
    {
        endpointer = new SpeechEndpointer(roomFloor, answering: true);
        speech = 0;
        sinceTrim = 0;
        peeked = false;
    }

    async Task Peek()
    {
        var samples = recorder.Snapshot();
        if (samples.Length <= 4000) return;
        var heard = await Transcribe(samples);
        if (timer != null && open && WakePhrase.Match(heard, Name()) != null) OnHeardName();
    }

    async void Check()
    {
        checking = true;
        try
        {
            if (peek != null) await peek; // one transcription at a time
            var samples = await recorder.Stop();
            open = false;
            if (timer == null || !MayListen()) return;
            var heard = await Transcribe(samples);
            if (timer == null || WakePhrase.Match(heard, Name()) is not string rest) return;
            OnWake(rest);
        }
        finally { checking = false; }
    }
}

/// While a reply is being read aloud, listens for someone cutting in.
///
/// Without headphones the microphone also hears the reply, so only a clear stop word that
/// is not part of the reply counts. With headphones anything said counts.
sealed class InterruptListener
{
    public Func<bool> IsSpeaking = () => false;
    public Func<string> SpokenText = () => "";
    public Func<string> Name = () => "Jarvis";
    public Func<float[], Task<string>> Transcribe = _ => Task.FromResult("");
    public Action OnInterrupt = () => { };

    readonly AudioRecorder recorder = new();
    CancellationTokenSource? cts;

    public bool IsOn => cts != null;

    public void Start()
    {
        if (cts != null) return;
        cts = new CancellationTokenSource();
        var token = cts.Token;
        _ = Loop(token);
    }

    public void Stop()
    {
        cts?.Cancel();
        cts = null;
        _ = recorder.Stop();
    }

    async Task Loop(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            try { await Task.Delay(150, token); } catch { return; }
            if (IsSpeaking()) await Watch(token);
        }
    }

    async Task Watch(CancellationToken token)
    {
        var started = false;
        recorder.Start(e => started = e == null);
        if (!started) return;
        var headphones = AudioOutput.IsPrivate;
        while (IsSpeaking() && !token.IsCancellationRequested)
        {
            try { await Task.Delay(700, token); } catch { break; }
            if (!IsSpeaking()) break;
            recorder.KeepLast(2.4);
            var samples = recorder.Snapshot();
            if (samples.Length <= 8000) continue;
            var heard = await Transcribe(samples);
            if (Interrupts(heard, SpokenText(), Name(), headphones))
            {
                await recorder.Stop();
                OnInterrupt();
                return;
            }
        }
        await recorder.Stop();
    }

    static readonly HashSet<string> Stops = ["stop", "wait", "quiet", "enough", "cancel", "pause", "shush", "silence"];
    static readonly string[] Phrases = ["hold on", "shut up", "never mind", "hang on", "that's enough", "be quiet", "okay okay", "one second"];

    public static bool Interrupts(string heard, string spoken, string name, bool headphones)
    {
        var h = Text.Normalize(heard);
        var s = Text.Normalize(spoken);
        if (h.Length == 0) return false;
        var words = h.Split(' ');
        var own = s.Split(' ').ToHashSet();
        if (words.Any(w => Stops.Contains(w) && !own.Contains(w))) return true;
        if (Phrases.Select(Text.Normalize).Any(p => h.Contains(p) && !s.Contains(p))) return true;
        var called = Text.Normalize(name);
        if (called.Length > 0 && !own.Contains(called) && words.Contains(called)) return true;
        if (!headphones) return false;
        // Nothing of the reply reaches the microphone: two real words are someone talking.
        return words.Count(w => w.Length > 1 && w is not ("um" or "uh" or "hmm" or "mm")) >= 2;
    }
}
