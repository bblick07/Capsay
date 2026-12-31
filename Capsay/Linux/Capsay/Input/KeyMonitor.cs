using System.Diagnostics;
using System.Windows.Threading;

namespace Capsay;

/// The real Caps Lock. Capsay's virtual keyboard sends it, so the desktop toggles the lock and its light.
static class CapsLock
{
    public static bool IsOn => KeyMonitor.CapsLed;
    public static void Toggle() => InputInjector.Tap(Native.VK_CAPITAL);
}

/// What was last typed in an app, when it does not reveal its text. Never the text itself.
enum LastInput { Text, Space, Other }

/// Reads every keyboard and mouse directly. Keyboards are grabbed, so their keys reach apps only
/// through Capsay's virtual keyboard: Caps Lock is held back there and never toggles while Capsay
/// runs. If Capsay quits or crashes, Linux gives the keyboards back at once.
sealed class KeyMonitor
{
    public Action? OnPress, OnRelease, OnCancel, OnToggleConversation, OnToggleHandsFree, OnDoubleTap, OnDoubleControl, OnEscape;
    public volatile bool Confirming;
    public Action? OnConfirm;
    bool swallowEnterUp;
    public Action<string>? OnTakeover;
    public volatile bool WatchInput;
    public volatile bool ConversationOpen;

    /// Why the keyboard couldn't be read, for Settings; null when it works.
    public string? Problem { get; private set; }

    readonly Dispatcher ui = Dispatcher.CurrentDispatcher;
    readonly KeyStateMachine machine = new();
    readonly DoubleTap doubleTap = new();
    readonly Stopwatch clock = Stopwatch.StartNew();
    readonly Dictionary<uint, LastInput> lastInput = [];
    readonly object gate = new();
    readonly List<Evdev.Device> devices = [];
    readonly List<Thread> threads = [];
    double clickedAt = -1;
    bool talkDown, escDown, capsPassThrough;
    volatile bool running;

    static readonly HashSet<ushort> Held = [];
    static int virtualFd = -1;
    public static volatile bool CapsLed;
    /// Capsay's virtual keyboard, for InputInjector. -1 when it couldn't be made.
    public static int VirtualKeyboard => virtualFd;
    static readonly object WriteGate = new();

    public bool IsRunning => running;

    /// Whether a key is held, by its Windows virtual-key number (as the shared code asks).
    public static bool IsDown(int vk)
    {
        ushort[] codes = vk switch
        {
            Native.VK_SHIFT => [Evdev.KEY_LEFTSHIFT, Evdev.KEY_RIGHTSHIFT],
            Native.VK_LSHIFT => [Evdev.KEY_LEFTSHIFT],
            Native.VK_RSHIFT => [Evdev.KEY_RIGHTSHIFT],
            Native.VK_CONTROL => [Evdev.KEY_LEFTCTRL, Evdev.KEY_RIGHTCTRL],
            Native.VK_LCONTROL => [Evdev.KEY_LEFTCTRL],
            Native.VK_RCONTROL => [Evdev.KEY_RIGHTCTRL],
            Native.VK_MENU => [Evdev.KEY_LEFTALT, Evdev.KEY_RIGHTALT],
            Native.VK_LMENU => [Evdev.KEY_LEFTALT],
            Native.VK_RMENU => [Evdev.KEY_RIGHTALT],
            Native.VK_LWIN => [Evdev.KEY_LEFTMETA],
            Native.VK_RWIN => [Evdev.KEY_RIGHTMETA],
            0x01 => [Evdev.BTN_LEFT],
            0x02 => [Evdev.BTN_RIGHT],
            _ => [],
        };
        lock (Held) return codes.Any(Held.Contains);
    }

    /// Writes one key event (and a sync) to the virtual keyboard.
    public static void Emit(ushort code, int value)
    {
        if (virtualFd < 0) return;
        lock (WriteGate)
        {
            Evdev.Write(virtualFd, Evdev.EV_KEY, code, value);
            Evdev.Sync(virtualFd);
        }
    }

    public void Start()
    {
        if (running) return;
        virtualFd = Evdev.CreateKeyboard();
        if (virtualFd < 0)
        {
            Problem = "Capsay isn't allowed to make its virtual keyboard. Run install.sh in the Capsay folder, then log out and back in.";
            Log.Error(Problem);
            return;
        }
        devices.AddRange(Evdev.Open(out var problem));
        Problem = problem;
        if (!devices.Any(d => d.Keyboard)) { if (Problem != null) Log.Error(Problem); Evdev.Destroy(virtualFd); virtualFd = -1; return; }
        running = true;
        foreach (var d in devices)
        {
            if (d.Keyboard && !Evdev.Grab(d.Fd, true)) Log.Error($"couldn't take {d.Name}");
            var t = new Thread(() => Pump(d)) { IsBackground = true, Name = "Capsay " + d.Name, Priority = ThreadPriority.Highest };
            threads.Add(t);
            t.Start();
        }
        var leds = new Thread(MirrorLeds) { IsBackground = true, Name = "Capsay lights" };
        leds.Start();
        // Caps Lock starts off, as on the Mac. A quick tap turns it back on (CapsLock.Toggle).
        CapsLed = devices.Any(d => d.Keyboard && Evdev.LedOn(d.Fd, Evdev.LED_CAPSL));
        if (CapsLed && Settings.Shared.TalkKey == TalkKey.CapsLock) InputInjector.Tap(Native.VK_CAPITAL);
        Log.Info($"keyboard: {string.Join(", ", devices.Where(d => d.Keyboard).Select(d => d.Name))}");
    }

    public void Stop()
    {
        if (!running) return;
        running = false;
        foreach (var d in devices)
        {
            if (d.Keyboard) Evdev.Grab(d.Fd, false);
            Evdev.close(d.Fd); // wakes the reading thread
        }
        devices.Clear();
        Evdev.Destroy(virtualFd);
        virtualFd = -1;
        lock (Held) Held.Clear();
        if (machine.Reset() == KeyStateMachine.Action.Release) Post(OnRelease);
    }

    public void Reset()
    {
        if (machine.Reset() == KeyStateMachine.Action.Release) Post(OnRelease);
    }

    public LastInput LastInputIn(uint pid) { lock (gate) return lastInput.TryGetValue(pid, out var v) ? v : LastInput.Other; }
    long inputs;
    /// Counts keys and clicks, so "scratch that" can tell whether anything happened since a paste.
    public long Inputs => Interlocked.Read(ref inputs);
    public void NotePasted(uint pid) { lock (gate) lastInput[pid] = LastInput.Text; }

    /// The keyboard lights the desktop sets on the virtual keyboard, shown on the real ones.
    void MirrorLeds()
    {
        var events = new Evdev.InputEvent[16];
        while (running && virtualFd >= 0)
        {
            var n = Evdev.Read(virtualFd, events);
            if (n <= 0) { Thread.Sleep(100); continue; }
            for (int i = 0; i < n; i++)
            {
                if (events[i].Type != Evdev.EV_LED) continue;
                if (events[i].Code == Evdev.LED_CAPSL) CapsLed = events[i].Value != 0;
                foreach (var d in devices.Where(d => d.Keyboard))
                {
                    Evdev.Write(d.Fd, Evdev.EV_LED, events[i].Code, events[i].Value);
                    Evdev.Sync(d.Fd);
                }
            }
        }
    }

    void Pump(Evdev.Device device)
    {
        var events = new Evdev.InputEvent[64];
        while (running)
        {
            var n = Evdev.Read(device.Fd, events);
            if (n < 0) break; // unplugged or stopped
            for (int i = 0; i < n; i++)
            {
                var e = events[i];
                if (e.Type != Evdev.EV_KEY)
                {
                    if (device.Mouse && e.Type == Evdev.EV_REL && e.Code == Evdev.REL_WHEEL) Mouse(true);
                    continue; // the virtual keyboard makes its own syncs; mice aren't grabbed
                }
                bool forward;
                try { forward = Key(device, e.Code, e.Value); }
                catch (Exception ex) { Log.Error("key: " + ex.Message); forward = true; }
                if (forward && device.Keyboard) Emit(e.Code, e.Value);
            }
        }
    }

    /// Handles one key; true when it should reach the app in front.
    bool Key(Evdev.Device device, ushort code, int value)
    {
        bool down = value != 0, repeat = value == 2;
        lock (Held) { if (value == 0) Held.Remove(code); else Held.Add(code); }
        if (code is Evdev.BTN_LEFT or Evdev.BTN_RIGHT or Evdev.BTN_MIDDLE)
        {
            if (down && !repeat)
            {
                clickedAt = clock.Elapsed.TotalSeconds;
                Interlocked.Increment(ref inputs);
                lock (gate) lastInput.Clear();
                Mouse(false);
            }
            return true;
        }
        if (!device.Keyboard) return true;

        // Enter approves the card. Its key-up is held back too, so the app in front sees neither.
        if (code is Evdev.KEY_ENTER or Evdev.KEY_KPENTER)
        {
            if (down && !repeat && Confirming && !IsDown(Native.VK_SHIFT) && !IsDown(Native.VK_CONTROL) && !IsDown(Native.VK_MENU) && !IsDown(Native.VK_LWIN) && !IsDown(Native.VK_RWIN))
            {
                Confirming = false;
                swallowEnterUp = true;
                Post(OnConfirm);
                return false;
            }
            if (!down && swallowEnterUp) { swallowEnterUp = false; return false; }
        }

        // Alt + Caps Lock is the real Caps Lock, for typing capitals.
        if (code == Evdev.KEY_CAPSLOCK && (capsPassThrough || (down && !talkDown && IsDown(Native.VK_MENU))))
        {
            capsPassThrough = down;
            return true;
        }

        if (code == TalkCode || code == Evdev.KEY_ESC)
        {
            // The talk key itself doesn't count as a held Ctrl or Alt.
            bool shift = IsDown(Native.VK_SHIFT), control = IsDown(Native.VK_LCONTROL) || (TalkCode != Evdev.KEY_RIGHTCTRL && IsDown(Native.VK_RCONTROL));
            bool other = IsDown(Native.VK_LMENU) || (TalkCode != Evdev.KEY_RIGHTALT && IsDown(Native.VK_RMENU)) || IsDown(Native.VK_LWIN) || IsDown(Native.VK_RWIN) || control;
            bool isTalk = code == TalkCode;
            bool again = repeat || (down && (isTalk ? talkDown : escDown));
            if (isTalk) talkDown = down; else escDown = down;
            var outcome = machine.Handle(isTalk ? KeyStateMachine.Key.Trigger : KeyStateMachine.Key.Escape, down, again, shift, control, other, ConversationOpen, clock.Elapsed.TotalSeconds);
            doubleTap.Reset();
            switch (outcome.Action)
            {
                case KeyStateMachine.Action.Press: Post(OnPress); break;
                case KeyStateMachine.Action.Release: Post(OnRelease); break;
                case KeyStateMachine.Action.ToggleConversation: Post(OnToggleConversation); break;
                case KeyStateMachine.Action.ToggleHandsFree: Post(OnToggleHandsFree); break;
                case KeyStateMachine.Action.DoubleTap: Post(OnDoubleTap); break;
                case KeyStateMachine.Action.Escape: Post(OnEscape); break;
            }
            return !outcome.Consume;
        }

        if (down && !repeat && WatchInput && (DateTime.UtcNow - InputInjector.LastPosted).TotalSeconds > 0.4)
            Post(() => OnTakeover?.Invoke("keys"));

        if (code is Evdev.KEY_LEFTSHIFT or Evdev.KEY_RIGHTSHIFT)
        {
            if (down && !repeat)
                foreach (var action in machine.ShiftDown(IsDown(Native.VK_CONTROL), clock.Elapsed.TotalSeconds))
                    Post(action == KeyStateMachine.Action.Cancel ? OnCancel : action == KeyStateMachine.Action.ToggleHandsFree ? OnToggleHandsFree : OnToggleConversation);
        }
        else if (down) machine.Typed();

        if (IsTap(code))
        {
            if (!repeat)
            {
                var tap = Settings.Shared.TapKey;
                bool alone = (tap == TapKey.Shift || !IsDown(Native.VK_SHIFT)) && (tap == TapKey.Alt || !IsDown(Native.VK_MENU))
                    && (tap == TapKey.Ctrl || !IsDown(Native.VK_CONTROL)) && !IsDown(Native.VK_LWIN) && !IsDown(Native.VK_RWIN);
                if (doubleTap.Control(down, alone, clock.Elapsed.TotalSeconds, clickedAt)) Post(OnDoubleControl);
            }
        }
        else if (down && !repeat)
        {
            doubleTap.Reset();
            Track(code);
        }
        return true;
    }

    static ushort TalkCode => Settings.Shared.TalkKey switch
    {
        TalkKey.RightCtrl => Evdev.KEY_RIGHTCTRL,
        TalkKey.RightAlt => Evdev.KEY_RIGHTALT,
        TalkKey.F8 => 66,
        TalkKey.F9 => 67,
        _ => Evdev.KEY_CAPSLOCK,
    };

    static bool IsTap(ushort code) => Settings.Shared.TapKey switch
    {
        TapKey.Ctrl => code is Evdev.KEY_LEFTCTRL or Evdev.KEY_RIGHTCTRL,
        TapKey.Alt => code is Evdev.KEY_LEFTALT or Evdev.KEY_RIGHTALT,
        TapKey.Shift => code is Evdev.KEY_LEFTSHIFT or Evdev.KEY_RIGHTSHIFT,
        _ => false,
    };

    void Track(ushort code)
    {
        Interlocked.Increment(ref inputs);
        var shortcut = IsDown(Native.VK_CONTROL) || IsDown(Native.VK_MENU) || IsDown(Native.VK_LWIN) || IsDown(Native.VK_RWIN);
        LastInput kind;
        if (code is Evdev.KEY_SPACE or Evdev.KEY_ENTER or Evdev.KEY_TAB or Evdev.KEY_KPENTER) kind = LastInput.Space;
        else if (!shortcut && code is >= 2 and <= 13 or >= 16 and <= 27 or >= 30 and <= 41 or >= 43 and <= 53) kind = LastInput.Text;
        else if (code is Evdev.KEY_LEFTSHIFT or Evdev.KEY_RIGHTSHIFT) return;
        else kind = LastInput.Other;
        if (shortcut && kind == LastInput.Text) kind = LastInput.Other;
        lock (gate) lastInput[AppWatcher.FrontPid] = kind;
    }

    /// A click or scroll pauses a task. Moving the mouse doesn't, and clicks on Capsay's own
    /// buttons don't count.
    void Mouse(bool scroll)
    {
        if (!WatchInput || (DateTime.UtcNow - InputInjector.LastPosted).TotalSeconds < 0.4) return;
        if (!scroll && Native.GetCursorPos(out var p) && OwnWindows.Hit(p.X, p.Y)) return;
        Post(() => OnTakeover?.Invoke("mouse"));
    }

    void Post(Action? action)
    {
        if (action != null) ui.BeginInvoke(action);
    }
}
