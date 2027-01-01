namespace Capsay;

/// Keys and clicks Capsay sends. Keys go through Capsay's virtual keyboard, so they work on X11
/// and Wayland alike. Clicks at a point need X11 (Wayland doesn't let apps move the pointer);
/// most clicks don't need one, since controls are pressed directly through accessibility.
static class InputInjector
{
    public static readonly IntPtr Tag = new(0x43415053); // "CAPS"

    /// When Capsay last moved the pointer or typed, so a watcher can tell its input from the person's.
    public static DateTime LastPosted { get; private set; } = DateTime.MinValue;

    static ushort? Evdev(ushort vk) => vk switch
    {
        Native.VK_BACK => Capsay.Evdev.KEY_BACKSPACE, Native.VK_TAB => Capsay.Evdev.KEY_TAB, Native.VK_RETURN => Capsay.Evdev.KEY_ENTER,
        Native.VK_SHIFT or Native.VK_LSHIFT => Capsay.Evdev.KEY_LEFTSHIFT, Native.VK_RSHIFT => Capsay.Evdev.KEY_RIGHTSHIFT,
        Native.VK_CONTROL or Native.VK_LCONTROL => Capsay.Evdev.KEY_LEFTCTRL, Native.VK_RCONTROL => Capsay.Evdev.KEY_RIGHTCTRL,
        Native.VK_MENU or Native.VK_LMENU => Capsay.Evdev.KEY_LEFTALT, Native.VK_RMENU => Capsay.Evdev.KEY_RIGHTALT,
        Native.VK_CAPITAL => Capsay.Evdev.KEY_CAPSLOCK, Native.VK_ESCAPE => Capsay.Evdev.KEY_ESC, Native.VK_SPACE => Capsay.Evdev.KEY_SPACE,
        Native.VK_PRIOR => Capsay.Evdev.KEY_PAGEUP, Native.VK_NEXT => Capsay.Evdev.KEY_PAGEDOWN, Native.VK_END => Capsay.Evdev.KEY_END,
        Native.VK_HOME => Capsay.Evdev.KEY_HOME, Native.VK_LEFT => Capsay.Evdev.KEY_LEFT, Native.VK_UP => Capsay.Evdev.KEY_UP,
        Native.VK_RIGHT => Capsay.Evdev.KEY_RIGHT, Native.VK_DOWN => Capsay.Evdev.KEY_DOWN, Native.VK_DELETE => Capsay.Evdev.KEY_DELETE,
        Native.VK_LWIN => Capsay.Evdev.KEY_LEFTMETA, Native.VK_RWIN => Capsay.Evdev.KEY_RIGHTMETA,
        Native.VK_VOLUME_MUTE => Capsay.Evdev.KEY_MUTE, Native.VK_VOLUME_DOWN => Capsay.Evdev.KEY_VOLUMEDOWN, Native.VK_VOLUME_UP => Capsay.Evdev.KEY_VOLUMEUP,
        Native.VK_MEDIA_NEXT_TRACK => Capsay.Evdev.KEY_NEXTSONG, Native.VK_MEDIA_PREV_TRACK => Capsay.Evdev.KEY_PREVIOUSSONG,
        Native.VK_MEDIA_PLAY_PAUSE => Capsay.Evdev.KEY_PLAYPAUSE,
        0x73 => Capsay.Evdev.KEY_F4, 0x74 => Capsay.Evdev.KEY_F5, 0x7A => Capsay.Evdev.KEY_F11, 0x2D => Capsay.Evdev.KEY_INSERT,
        Native.VK_OEM_4 => 26, Native.VK_OEM_6 => 27, Native.VK_OEM_PLUS => 13, Native.VK_OEM_MINUS => 12, Native.VK_OEM_COMMA => 51, Native.VK_OEM_3 => 41,
        0xBE => 52, 0xBF => 53, 0xBA => 39, 0xDE => 40, 0xDC => 43,
        >= '0' and <= '9' => (ushort)(vk == '0' ? 11 : vk - '1' + 2),
        >= 'A' and <= 'Z' => Letter((char)vk),
        _ => null,
    };

    // US positions, unless X11 says where the letter is on this layout.
    static readonly string Rows = "qwertyuiop|asdfghjkl|zxcvbnm";
    static ushort Letter(char c)
    {
        c = char.ToLowerInvariant(c);
        if (X11.EvdevCode(c.ToString()) is var code and > 0) return (ushort)code;
        var i = Rows.IndexOf(c);
        return (ushort)(i < 10 ? 16 + i : i < 20 ? 30 + i - 11 : 44 + i - 21);
    }

    static void Key(ushort vk, bool down)
    {
        if (Evdev(vk) is { } code) KeyMonitor.Emit(code, down ? 1 : 0);
    }

    public static bool Ready => KeyMonitor.VirtualKeyboard >= 0;

    /// Types text. It goes through the clipboard, so every character and keyboard layout works;
    /// a newline is Enter.
    public static async Task Type(string text, CancellationToken token = default)
    {
        ReleaseHeldModifiers();
        LastPosted = DateTime.UtcNow;
        var paste = new PasteManager();
        var lines = text.Replace("\r", "").Split('\n');
        for (int i = 0; i < lines.Length; i++)
        {
            InputHold.Check(token);
            if (i > 0) { Tap(Native.VK_RETURN); await Task.Delay(30, token); }
            if (lines[i].Length > 0) await paste.Paste(lines[i]);
            LastPosted = DateTime.UtcNow;
        }
    }

    /// Presses a shortcut: modifiers down in order, the key, then everything up in reverse.
    public static bool Press(Shortcut shortcut)
    {
        var vk = VirtualKey(shortcut.Key);
        if (vk == null || !Ready || Evdev(vk.Value) == null) return false;
        ReleaseHeldModifiers();
        LastPosted = DateTime.UtcNow;
        var mods = new List<ushort>();
        if (shortcut.Modifiers.Contains("ctrl")) mods.Add(Native.VK_LCONTROL);
        if (shortcut.Modifiers.Contains("alt")) mods.Add(Native.VK_LMENU);
        if (shortcut.Modifiers.Contains("shift")) mods.Add(Native.VK_LSHIFT);
        if (shortcut.Modifiers.Contains("win")) mods.Add(Native.VK_LWIN);
        foreach (var m in mods) Key(m, true);
        Key(vk.Value, true);
        Key(vk.Value, false);
        foreach (var m in Enumerable.Reverse(mods)) Key(m, false);
        return true;
    }

    public static void Tap(ushort vk)
    {
        LastPosted = DateTime.UtcNow;
        Key(vk, true);
        Key(vk, false);
    }

    /// A key the person is still holding (Shift from a chord) must not change what is typed.
    static void ReleaseHeldModifiers()
    {
        foreach (var vk in new[] { Native.VK_LSHIFT, Native.VK_RSHIFT, Native.VK_LCONTROL, Native.VK_RCONTROL, Native.VK_LMENU, Native.VK_RMENU })
            if (KeyMonitor.IsDown(vk)) Key(vk, false);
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
        return c switch
        {
            '[' => Native.VK_OEM_4, ']' => Native.VK_OEM_6, '=' or '+' => Native.VK_OEM_PLUS, '-' => Native.VK_OEM_MINUS, ',' => Native.VK_OEM_COMMA,
            '`' => Native.VK_OEM_3, '.' => 0xBE, '/' => 0xBF, ';' => 0xBA, '\'' => 0xDE, '\\' => 0xDC, _ => null,
        };
    }

    /// Capsay draws this cursor itself: it shows where it is working while the real pointer stays yours.
    public static Func<int, int, Task> ShowCursorAt = (_, _) => Task.CompletedTask;

    static void NeedsX11()
    {
        if (!X11.Available) throw new SayException("Clicking at a spot needs an X11 session (choose \"Ubuntu on Xorg\" at the login screen). Buttons that can be pressed directly still work.");
    }

    /// Scrolls whatever is under the point by about a screenful, then puts the pointer back.
    public static async Task Scroll(int x, int y, bool down)
    {
        if (!X11.Available)
        {
            // The wheel goes to whatever is under the pointer; Page Up and Down need no pointer.
            Tap(down ? Native.VK_NEXT : Native.VK_PRIOR);
            return;
        }
        await ShowCursorAt(x, y);
        await Borrowed(x, y, async () =>
        {
            for (int i = 0; i < 5; i++)
            {
                InputHold.Check();
                LastPosted = DateTime.UtcNow;
                X11.Button(down ? 5u : 4u, true);
                X11.Button(down ? 5u : 4u, false);
                await Task.Delay(30);
            }
        });
    }

    /// Clicks at a point in screen pixels, for what can't be pressed directly.
    public static async Task Click(int x, int y)
    {
        NeedsX11();
        await ShowCursorAt(x, y);
        InputHold.Check();
        await Borrowed(x, y, async () =>
        {
            InputHold.Check(); // the last moment to hold back: once the button is down it has to come up
            X11.Button(1, true);
            await Task.Delay(30);
            X11.Button(1, false);
        });
    }

    /// There's one pointer, so Capsay borrows it for a moment: it waits for the person to let go
    /// of the buttons, lets the action pass through Capsay's own windows so it can never land on
    /// them, and puts the pointer back where it was.
    static async Task Borrowed(int x, int y, Func<Task> act)
    {
        for (int i = 0; i < 100 && (KeyMonitor.IsDown(0x01) || KeyMonitor.IsDown(0x02)); i++) await Task.Delay(50);
        using var passing = OwnWindows.PassThrough();
        await Task.Delay(20);
        var (homeX, homeY) = X11.Pointer();
        try
        {
            LastPosted = DateTime.UtcNow;
            X11.MovePointer(x, y);
            await Task.Delay(30);
            LastPosted = DateTime.UtcNow;
            await act();
            await Task.Delay(20);
        }
        finally
        {
            LastPosted = DateTime.UtcNow;
            X11.MovePointer(homeX, homeY);
        }
    }
}
