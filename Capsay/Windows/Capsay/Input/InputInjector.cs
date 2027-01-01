using System.Runtime.InteropServices;

namespace Capsay;

/// Synthetic keyboard and mouse input. Every event carries Capsay's tag, so its own hook
/// never mistakes it for something the user typed.
static class InputInjector
{
    public static readonly IntPtr Tag = new(0x43415053); // "CAPS"

    static Native.INPUT Key(ushort vk, bool up, bool extended = false) => new()
    {
        type = Native.INPUT_KEYBOARD,
        u = new Native.InputUnion { ki = new Native.KEYBDINPUT { wVk = vk, dwFlags = (up ? Native.KEYEVENTF_KEYUP : 0) | (extended ? Native.KEYEVENTF_EXTENDEDKEY : 0), dwExtraInfo = Tag } },
    };

    static Native.INPUT Unicode(char c, bool up) => new()
    {
        type = Native.INPUT_KEYBOARD,
        u = new Native.InputUnion { ki = new Native.KEYBDINPUT { wScan = c, dwFlags = Native.KEYEVENTF_UNICODE | (up ? Native.KEYEVENTF_KEYUP : 0), dwExtraInfo = Tag } },
    };

    static bool Send(params Native.INPUT[] inputs)
    {
        LastPosted = DateTime.UtcNow;
        return Native.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Native.INPUT>()) == inputs.Length;
    }

    static bool IsExtended(ushort vk) => vk is Native.VK_LEFT or Native.VK_RIGHT or Native.VK_UP or Native.VK_DOWN or Native.VK_PRIOR
        or Native.VK_NEXT or Native.VK_HOME or Native.VK_END or Native.VK_DELETE or 0x2D or Native.VK_RCONTROL or Native.VK_RMENU;

    /// Types text as characters, whatever the keyboard layout. A newline is Enter.
    public static async Task Type(string text, CancellationToken token = default)
    {
        ReleaseHeldModifiers();
        foreach (var chunk in text.Chunk(24))
        {
            InputHold.Check(token);
            var inputs = new List<Native.INPUT>();
            foreach (var c in chunk)
            {
                if (c == '\r') continue;
                if (c == '\n') { inputs.Add(Key(Native.VK_RETURN, false)); inputs.Add(Key(Native.VK_RETURN, true)); continue; }
                inputs.Add(Unicode(c, false));
                inputs.Add(Unicode(c, true));
            }
            Send([.. inputs]);
            await Task.Delay(12, token);
        }
    }

    /// Presses a shortcut: modifiers down in order, the key, then everything up in reverse.
    public static bool Press(Shortcut shortcut)
    {
        var vk = VirtualKey(shortcut.Key);
        if (vk == null) return false;
        ReleaseHeldModifiers();
        var mods = new List<ushort>();
        if (shortcut.Modifiers.Contains("ctrl")) mods.Add(Native.VK_LCONTROL);
        if (shortcut.Modifiers.Contains("alt")) mods.Add(Native.VK_LMENU);
        if (shortcut.Modifiers.Contains("shift")) mods.Add(Native.VK_LSHIFT);
        if (shortcut.Modifiers.Contains("win")) mods.Add(Native.VK_LWIN);
        var inputs = new List<Native.INPUT>();
        foreach (var m in mods) inputs.Add(Key(m, false));
        inputs.Add(Key(vk.Value, false, IsExtended(vk.Value)));
        inputs.Add(Key(vk.Value, true, IsExtended(vk.Value)));
        foreach (var m in Enumerable.Reverse(mods)) inputs.Add(Key(m, true));
        return Send([.. inputs]);
    }

    public static void Tap(ushort vk) => Send(Key(vk, false, IsExtended(vk)), Key(vk, true, IsExtended(vk)));

    /// A key the user is still holding (Shift from a chord) must not change what is typed.
    static void ReleaseHeldModifiers()
    {
        foreach (var vk in new[] { Native.VK_LSHIFT, Native.VK_RSHIFT, Native.VK_LCONTROL, Native.VK_RCONTROL, Native.VK_LMENU, Native.VK_RMENU })
            if ((Native.GetAsyncKeyState(vk) & 0x8000) != 0) Send(Key(vk, true));
    }

    public static ushort? VirtualKey(string key)
    {
        switch (key)
        {
            case "enter": return Native.VK_RETURN;
            case "escape": return Native.VK_ESCAPE;
            case "tab": return Native.VK_TAB;
            case "space": return Native.VK_SPACE;
            case "backspace": return Native.VK_BACK;
            case "delete": return Native.VK_DELETE;
            case "up": return Native.VK_UP;
            case "down": return Native.VK_DOWN;
            case "left": return Native.VK_LEFT;
            case "right": return Native.VK_RIGHT;
            case "pageup": return Native.VK_PRIOR;
            case "pagedown": return Native.VK_NEXT;
            case "home": return Native.VK_HOME;
            case "end": return Native.VK_END;
            case "f4": return 0x73;
            case "f5": return 0x74;
            case "f11": return 0x7A;
        }
        if (key.Length != 1) return null;
        var c = char.ToLowerInvariant(key[0]);
        if (c is >= 'a' and <= 'z') return (ushort)char.ToUpperInvariant(c);
        if (c is >= '0' and <= '9') return c;
        var scan = Native.VkKeyScan(c);
        return scan == -1 ? null : (ushort)(scan & 0xFF);
    }

    /// When Capsay last moved the pointer or typed, so a watcher can tell its input from the person's.
    public static DateTime LastPosted { get; private set; } = DateTime.MinValue;

    static void MoveTo(int x, int y)
    {
        LastPosted = DateTime.UtcNow;
        // Absolute moves are in 0..65535 over the whole virtual desktop.
        int left = Native.GetSystemMetrics(76), top = Native.GetSystemMetrics(77), width = Math.Max(1, Native.GetSystemMetrics(78) - 1), height = Math.Max(1, Native.GetSystemMetrics(79) - 1);
        var input = new Native.INPUT
        {
            type = Native.INPUT_MOUSE,
            u = new Native.InputUnion { mi = new Native.MOUSEINPUT
            {
                dx = (int)Math.Round((x - left) * 65535.0 / width), dy = (int)Math.Round((y - top) * 65535.0 / height),
                dwFlags = Native.MOUSEEVENTF_MOVE | Native.MOUSEEVENTF_ABSOLUTE | Native.MOUSEEVENTF_VIRTUALDESK, dwExtraInfo = Tag,
            } },
        };
        Send(input);
    }

    /// Capsay draws this cursor itself: it shows where it is working while the real pointer stays yours.
    public static Func<int, int, Task> ShowCursorAt = (_, _) => Task.CompletedTask;

    /// Scrolls whatever is under the point by about a screenful, then puts the pointer back.
    public static async Task Scroll(int x, int y, bool down)
    {
        await ShowCursorAt(x, y);
        await Borrowed(x, y, async () =>
        {
            for (int i = 0; i < 5; i++)
            {
                InputHold.Check();
                LastPosted = DateTime.UtcNow;
                Send(new Native.INPUT { type = Native.INPUT_MOUSE, u = new Native.InputUnion { mi = new Native.MOUSEINPUT { dwFlags = 0x0800, mouseData = unchecked((uint)(down ? -120 * 3 : 120 * 3)), dwExtraInfo = Tag } } });
                await Task.Delay(30);
            }
        });
    }

    /// Clicks at a point in physical screen pixels, for what can't be pressed directly.
    public static async Task Click(int x, int y)
    {
        await ShowCursorAt(x, y);
        InputHold.Check();
        await Borrowed(x, y, async () =>
        {
            InputHold.Check(); // the last moment to hold back: once the button is down it has to come up
            Send(new Native.INPUT { type = Native.INPUT_MOUSE, u = new Native.InputUnion { mi = new Native.MOUSEINPUT { dwFlags = Native.MOUSEEVENTF_LEFTDOWN, dwExtraInfo = Tag } } });
            await Task.Delay(30);
            Send(new Native.INPUT { type = Native.INPUT_MOUSE, u = new Native.InputUnion { mi = new Native.MOUSEINPUT { dwFlags = Native.MOUSEEVENTF_LEFTUP, dwExtraInfo = Tag } } });
        });
    }

    /// Windows has one pointer, so Capsay borrows it for a moment: it waits for the person to let go
    /// of the buttons, lets the action pass through Capsay's own windows so it can never land on them,
    /// and puts the pointer back where it was.
    static async Task Borrowed(int x, int y, Func<Task> act)
    {
        for (int i = 0; i < 100 && ((Native.GetAsyncKeyState(0x01) | Native.GetAsyncKeyState(0x02)) & 0x8000) != 0; i++) await Task.Delay(50);
        using var passing = OwnWindows.PassThrough();
        await Task.Delay(20);
        Native.GetCursorPos(out var home);
        try
        {
            MoveTo(x, y);
            Native.SetCursorPos(x, y); // exactly there, whatever rounding did
            await Task.Delay(20);
            if (Native.ProcessOf(Native.GetAncestor(Native.WindowFromPoint(new Native.POINT { X = x, Y = y }), Native.GA_ROOT)) == Environment.ProcessId)
                throw new SayException("That's under Capsay's own window, so I didn't click it.");
            await act();
            await Task.Delay(20);
        }
        finally
        {
            LastPosted = DateTime.UtcNow;
            Native.SetCursorPos(home.X, home.Y);
        }
    }
}
