using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Threading;

namespace Capsay;

/// The real Caps Lock. The hook swallows the physical key; a tap Capsay sends itself is tagged
/// as injected, so it passes through and Windows toggles the lock and its light.
static class CapsLock
{
    public static bool IsOn => (Native.GetKeyState(Native.VK_CAPITAL) & 1) != 0;
    public static void Toggle() => InputInjector.Tap(Native.VK_CAPITAL);
}

/// What was last typed in an app, when it does not reveal its text. Never the text itself.
enum LastInput { Text, Space, Other }

/// A low-level keyboard hook on its own thread. Caps Lock is swallowed before Windows
/// toggles the lock, so its light and state never change while Capsay runs.
sealed class KeyMonitor
{
    public Action? OnPress, OnRelease, OnCancel, OnToggleConversation, OnToggleHandsFree, OnDoubleTap, OnDoubleControl, OnEscape;
    /// Enter approves the confirmation card. Set from the UI thread while one is showing.
    public volatile bool Confirming;
    public Action? OnConfirm;
    bool swallowEnterUp;
    /// While a task runs: the person took the mouse ("mouse") or started typing ("keys").
    public Action<string>? OnTakeover;
    /// Set from the UI thread while a task runs; read on the hook thread.
    public volatile bool WatchInput;
    /// Read from the hook thread; set from the UI thread.
    public volatile bool ConversationOpen;

    readonly Dispatcher ui = Dispatcher.CurrentDispatcher;
    readonly KeyStateMachine machine = new();
    readonly DoubleTap doubleTap = new();
    readonly Stopwatch clock = Stopwatch.StartNew();
    readonly Dictionary<uint, LastInput> lastInput = [];
    readonly object gate = new();
    Thread? thread;
    uint threadId;
    IntPtr keyboardHook, mouseHook;
    Native.HookProc? keyboardProc, mouseProc; // kept alive while hooked
    double clickedAt = -1;

    public bool IsRunning => thread != null;

    public void Start()
    {
        if (thread != null) return;
        var ready = new ManualResetEventSlim();
        thread = new Thread(() =>
        {
            threadId = Native.GetCurrentThreadId();
            keyboardProc = KeyboardHook;
            mouseProc = MouseHook;
            var module = Native.GetModuleHandle(null);
            keyboardHook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, keyboardProc, module, 0);
            mouseHook = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, mouseProc, module, 0);
            if (keyboardHook == IntPtr.Zero) Log.Error($"keyboard hook failed: {Marshal.GetLastWin32Error()}");
            ready.Set();
            while (Native.GetMessage(out _, IntPtr.Zero, 0, 0) > 0) { }
            Native.UnhookWindowsHookEx(keyboardHook);
            Native.UnhookWindowsHookEx(mouseHook);
            keyboardHook = mouseHook = IntPtr.Zero;
        }) { IsBackground = true, Name = "Capsay keys", Priority = ThreadPriority.Highest };
        thread.Start();
        ready.Wait(2000);
        // Caps Lock starts off, as on the Mac. A quick tap turns it back on (CapsLock.Toggle).
        if (Settings.Shared.TalkKey == TalkKey.CapsLock && (Native.GetKeyState(Native.VK_CAPITAL) & 1) != 0) InputInjector.Tap(Native.VK_CAPITAL);
    }

    public void Stop()
    {
        if (thread == null) return;
        Native.PostThreadMessage(threadId, Native.WM_QUIT, IntPtr.Zero, IntPtr.Zero);
        thread.Join(1000);
        thread = null;
        if (machine.Reset() == KeyStateMachine.Action.Release) Post(OnRelease);
    }

    /// For sleep or a locked screen, where the key-up never arrives.
    public void Reset()
    {
        if (machine.Reset() == KeyStateMachine.Action.Release) Post(OnRelease);
    }

    public LastInput LastInputIn(uint pid) { lock (gate) return lastInput.TryGetValue(pid, out var v) ? v : LastInput.Other; }

    long inputs;
    /// Counts keys and clicks, so "scratch that" can tell whether anything happened since a paste.
    public long Inputs => Interlocked.Read(ref inputs);
    public void NotePasted(uint pid) { lock (gate) lastInput[pid] = LastInput.Text; }

    static bool Down(int vk) => (Native.GetAsyncKeyState(vk) & 0x8000) != 0;

    IntPtr KeyboardHook(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code < 0) return Native.CallNextHookEx(keyboardHook, code, wParam, lParam);
        var info = Marshal.PtrToStructure<Native.KBDLLHOOKSTRUCT>(lParam);
        var message = (int)wParam;
        bool down = message is Native.WM_KEYDOWN or Native.WM_SYSKEYDOWN;
        bool injected = (info.flags & Native.LLKHF_INJECTED) != 0;
        var vk = (ushort)info.vkCode;

        // Enter approves the card. Its key-up is swallowed too, so the app in front sees neither.
        if (!injected && vk == Native.VK_RETURN)
        {
            if (down && Confirming && !Down(Native.VK_SHIFT) && !Down(Native.VK_CONTROL) && !Down(Native.VK_MENU) && !Down(Native.VK_LWIN) && !Down(Native.VK_RWIN))
            {
                Confirming = false;
                swallowEnterUp = true;
                Post(OnConfirm);
                return 1;
            }
            if (!down && swallowEnterUp) { swallowEnterUp = false; return 1; }
        }

        // Alt + Caps Lock is the real Caps Lock, for typing capitals.
        if (!injected && vk == Native.VK_CAPITAL && (capsPassThrough || (down && !talkDown && Down(Native.VK_MENU))))
        {
            capsPassThrough = down;
            return Native.CallNextHookEx(keyboardHook, code, wParam, lParam);
        }

        bool talk = vk == Hotkeys.TalkVk;
        if (!injected && (talk || vk == Native.VK_ESCAPE))
        {
            bool shift = Down(Native.VK_SHIFT), control = Down(Native.VK_CONTROL);
            bool other = Down(Native.VK_MENU) || Down(Native.VK_LWIN) || Down(Native.VK_RWIN) || control;
            bool repeat = down && talk ? talkDown : down && escDown;
            if (talk) talkDown = down; else escDown = down;
            var key = talk ? KeyStateMachine.Key.Trigger : KeyStateMachine.Key.Escape;
            var outcome = machine.Handle(key, down, repeat, shift, control, other, ConversationOpen, clock.Elapsed.TotalSeconds);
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
            if (outcome.Consume) return 1;
            return Native.CallNextHookEx(keyboardHook, code, wParam, lParam);
        }

        if (!injected && down && WatchInput && (DateTime.UtcNow - InputInjector.LastPosted).TotalSeconds > 0.4)
            Post(() => OnTakeover?.Invoke("keys"));

        if (!injected && vk is Native.VK_SHIFT or Native.VK_LSHIFT or Native.VK_RSHIFT)
        {
            if (down && !shiftHeld) Late(machine.ShiftDown(Down(Native.VK_CONTROL), clock.Elapsed.TotalSeconds));
            shiftHeld = down;
        }
        else if (!injected && down) machine.Typed();

        if (!injected)
        {
            if (Hotkeys.IsTap(vk))
            {
                var tap = Settings.Shared.TapKey;
                bool alone = (tap == TapKey.Shift || !Down(Native.VK_SHIFT)) && (tap == TapKey.Alt || !Down(Native.VK_MENU))
                    && (tap == TapKey.Ctrl || !Down(Native.VK_CONTROL)) && !Down(Native.VK_LWIN) && !Down(Native.VK_RWIN);
                if (down && tapHeld) { } // auto-repeat
                else if (doubleTap.Control(down, alone, clock.Elapsed.TotalSeconds, clickedAt)) Post(OnDoubleControl);
                tapHeld = down;
            }
            else if (down)
            {
                doubleTap.Reset();
                Track(vk);
            }
        }
        return Native.CallNextHookEx(keyboardHook, code, wParam, lParam);
    }

    bool talkDown, escDown, tapHeld, capsPassThrough, shiftHeld;

    void Late(KeyStateMachine.Action[] actions)
    {
        foreach (var action in actions)
            Post(action == KeyStateMachine.Action.Cancel ? OnCancel : action == KeyStateMachine.Action.ToggleHandsFree ? OnToggleHandsFree : OnToggleConversation);
    }

    void Track(ushort vk)
    {
        Interlocked.Increment(ref inputs);
        var shortcut = Down(Native.VK_CONTROL) || Down(Native.VK_MENU) || Down(Native.VK_LWIN) || Down(Native.VK_RWIN);
        LastInput kind;
        if (vk == Native.VK_SPACE || vk == Native.VK_RETURN || vk == Native.VK_TAB) kind = LastInput.Space;
        else if (!shortcut && (vk is >= 0x30 and <= 0x5A || vk is >= 0x60 and <= 0x6F || vk is >= 0xBA and <= 0xC0 || vk is >= 0xDB and <= 0xDF)) kind = LastInput.Text;
        else if (vk is Native.VK_SHIFT or Native.VK_LSHIFT or Native.VK_RSHIFT) return;
        else kind = LastInput.Other;
        var pid = Native.ProcessOf(Native.GetForegroundWindow());
        lock (gate) lastInput[pid] = kind;
    }

    IntPtr MouseHook(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && WatchInput) WatchMouse((int)wParam, Marshal.PtrToStructure<Native.MSLLHOOKSTRUCT>(lParam));
        if (code >= 0 && (int)wParam is Native.WM_LBUTTONDOWN or Native.WM_RBUTTONDOWN or Native.WM_MBUTTONDOWN)
        {
            clickedAt = clock.Elapsed.TotalSeconds;
            // The cursor may have moved anywhere: what was typed last no longer says what is before it.
            Interlocked.Increment(ref inputs);
            lock (gate) lastInput.Clear();
        }
        return Native.CallNextHookEx(mouseHook, code, wParam, lParam);
    }

    /// A click or scroll takes over. Moving the mouse doesn't: Capsay has its own cursor, so the
    /// person can keep pointing around. Clicks on Capsay's own buttons don't count either.
    void WatchMouse(int message, Native.MSLLHOOKSTRUCT info)
    {
        if (message is not (Native.WM_LBUTTONDOWN or Native.WM_RBUTTONDOWN or Native.WM_MBUTTONDOWN or Native.WM_MOUSEWHEEL)) return;
        var ours = (info.flags & Native.LLMHF_INJECTED) != 0 || info.dwExtraInfo == InputInjector.Tag
            || (DateTime.UtcNow - InputInjector.LastPosted).TotalSeconds < 0.4;
        if (ours || Native.ProcessOf(Native.GetAncestor(Native.WindowFromPoint(info.pt), Native.GA_ROOT)) == Environment.ProcessId) return;
        Post(() => OnTakeover?.Invoke("mouse"));
    }


    void Post(Action? action)
    {
        if (action != null) ui.BeginInvoke(action);
    }
}
