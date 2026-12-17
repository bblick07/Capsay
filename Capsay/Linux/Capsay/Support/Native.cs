namespace Capsay;

/// What the shared code calls Native. Window handles are X11 window ids; on a Wayland session
/// without XWayland they are the process id of the app in front, as AT-SPI reports it.
/// Key codes keep Windows' virtual-key numbers, which the input layer maps to evdev codes.
static class Native
{
    public const ushort VK_BACK = 0x08, VK_TAB = 0x09, VK_RETURN = 0x0D, VK_SHIFT = 0x10, VK_CONTROL = 0x11, VK_MENU = 0x12,
        VK_CAPITAL = 0x14, VK_ESCAPE = 0x1B, VK_SPACE = 0x20, VK_PRIOR = 0x21, VK_NEXT = 0x22, VK_END = 0x23, VK_HOME = 0x24,
        VK_LEFT = 0x25, VK_UP = 0x26, VK_RIGHT = 0x27, VK_DOWN = 0x28, VK_DELETE = 0x2E, VK_LWIN = 0x5B, VK_RWIN = 0x5C,
        VK_LSHIFT = 0xA0, VK_RSHIFT = 0xA1, VK_LCONTROL = 0xA2, VK_RCONTROL = 0xA3, VK_LMENU = 0xA4, VK_RMENU = 0xA5,
        VK_VOLUME_MUTE = 0xAD, VK_VOLUME_DOWN = 0xAE, VK_VOLUME_UP = 0xAF, VK_MEDIA_NEXT_TRACK = 0xB0, VK_MEDIA_PREV_TRACK = 0xB1,
        VK_MEDIA_PLAY_PAUSE = 0xB3, VK_OEM_4 = 0xDB, VK_OEM_6 = 0xDD, VK_OEM_PLUS = 0xBB, VK_OEM_MINUS = 0xBD, VK_OEM_COMMA = 0xBC,
        VK_OEM_3 = 0xC0;
    public const uint GA_ROOT = 2;

    public struct POINT { public int X, Y; }
    public struct RECT { public int Left, Top, Right, Bottom; public readonly int Width => Right - Left; public readonly int Height => Bottom - Top; }

    /// Installed memory in bytes.
    public static ulong PhysicalMemory
    {
        get
        {
            try
            {
                var line = File.ReadLines("/proc/meminfo").First(l => l.StartsWith("MemTotal:"));
                return ulong.Parse(line.Split(' ', StringSplitOptions.RemoveEmptyEntries)[1]) * 1024;
            }
            catch { return 0; }
        }
    }

    static bool UseX11 => X11.Available;

    public static IntPtr GetForegroundWindow()
    {
        if (UseX11 && X11.Active() is var w and > 0) return (IntPtr)w;
        return AtSpi.ActiveApp() is { } app ? (IntPtr)app.Pid : IntPtr.Zero;
    }

    static bool IsPidHandle(IntPtr h) => !UseX11 && h != IntPtr.Zero;

    public static uint ProcessOf(IntPtr h) => IsPidHandle(h) ? (uint)h : X11.Pid((nuint)h);

    public static string TitleOf(IntPtr h) => IsPidHandle(h) ? AtSpi.ActiveApp() is { } a && a.Pid == (uint)h ? a.Title : "" : X11.Title((nuint)h);

    public static RECT FrameOf(IntPtr h)
    {
        if (!IsPidHandle(h)) return X11.Frame((nuint)h);
        return AtSpi.ActiveApp() is { } a && a.Pid == (uint)h ? a.Frame : default;
    }

    public static bool IsWindow(IntPtr h)
    {
        if (h == IntPtr.Zero) return false;
        if (!IsPidHandle(h)) return X11.Exists((nuint)h);
        try { using var p = System.Diagnostics.Process.GetProcessById((int)h); return !p.HasExited; } catch { return false; }
    }

    public static bool GetCursorPos(out POINT p)
    {
        var (x, y) = X11.Pointer();
        p = new POINT { X = x, Y = y };
        return UseX11;
    }

    public static bool SetCursorPos(int x, int y)
    {
        if (!UseX11) return false;
        X11.MovePointer(x, y);
        return true;
    }

    public static IntPtr WindowFromPoint(POINT p) => UseX11 ? (IntPtr)X11.At(p.X, p.Y) : IntPtr.Zero;
    public static IntPtr GetAncestor(IntPtr h, uint flags) => h;

    /// Whether a key is held now: bit 0x8000, as on Windows.
    public static short GetAsyncKeyState(int vk) => KeyMonitor.IsDown(vk) ? unchecked((short)0x8000) : (short)0;
}
