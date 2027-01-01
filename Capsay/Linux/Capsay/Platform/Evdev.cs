using System.Runtime.InteropServices;

namespace Capsay;

/// Linux input devices: reading keyboards and mice (/dev/input/event*) and a virtual keyboard
/// (/dev/uinput) that Capsay writes to. Works on X11 and Wayland alike. Needs the person to be in
/// the `input` group and allowed to use uinput, which install.sh sets up.
static unsafe class Evdev
{
    [DllImport("libc", SetLastError = true)] static extern int open(string path, int flags);
    [DllImport("libc", SetLastError = true)] public static extern int close(int fd);
    [DllImport("libc", SetLastError = true)] static extern nint read(int fd, void* buffer, nint count);
    [DllImport("libc", SetLastError = true)] static extern nint write(int fd, void* buffer, nint count);
    [DllImport("libc", SetLastError = true)] static extern int ioctl(int fd, nuint request, int value);
    [DllImport("libc", SetLastError = true, EntryPoint = "ioctl")] static extern int ioctlp(int fd, nuint request, void* value);

    const int O_RDONLY = 0, O_WRONLY = 1, O_RDWR = 2, O_NONBLOCK = 0x800, O_CLOEXEC = 0x80000;
    public const ushort EV_SYN = 0, EV_KEY = 1, EV_REL = 2, EV_MSC = 4, EV_LED = 0x11;
    public const ushort REL_X = 0, REL_Y = 1, REL_WHEEL = 8, LED_CAPSL = 1;

    public const ushort KEY_ESC = 1, KEY_BACKSPACE = 14, KEY_TAB = 15, KEY_ENTER = 28, KEY_LEFTCTRL = 29, KEY_LEFTSHIFT = 42, KEY_RIGHTSHIFT = 54,
        KEY_LEFTALT = 56, KEY_SPACE = 57, KEY_CAPSLOCK = 58, KEY_F4 = 62, KEY_F5 = 63, KEY_F11 = 87, KEY_KPENTER = 96, KEY_RIGHTCTRL = 97, KEY_RIGHTALT = 100,
        KEY_HOME = 102, KEY_UP = 103, KEY_PAGEUP = 104, KEY_LEFT = 105, KEY_RIGHT = 106, KEY_END = 107, KEY_DOWN = 108, KEY_PAGEDOWN = 109,
        KEY_INSERT = 110, KEY_DELETE = 111, KEY_MUTE = 113, KEY_VOLUMEDOWN = 114, KEY_VOLUMEUP = 115, KEY_LEFTMETA = 125, KEY_RIGHTMETA = 126,
        KEY_NEXTSONG = 163, KEY_PLAYPAUSE = 164, KEY_PREVIOUSSONG = 165, KEY_A = 30, BTN_LEFT = 0x110, BTN_RIGHT = 0x111, BTN_MIDDLE = 0x112;

    [StructLayout(LayoutKind.Sequential)]
    public struct InputEvent { public long Seconds, Microseconds; public ushort Type, Code; public int Value; }

    static nuint Ioc(uint dir, char type, uint nr, uint size) => (nuint)((dir << 30) | (size << 16) | ((uint)type << 8) | nr);
    static nuint EVIOCGBIT(uint ev, uint len) => Ioc(2, 'E', 0x20 + ev, len);
    static nuint EVIOCGNAME(uint len) => Ioc(2, 'E', 0x06, len);
    static nuint EVIOCGLED(uint len) => Ioc(2, 'E', 0x19, len);
    static readonly nuint EVIOCGRAB = Ioc(1, 'E', 0x90, 4);
    static readonly nuint UI_SET_EVBIT = Ioc(1, 'U', 100, 4), UI_SET_KEYBIT = Ioc(1, 'U', 101, 4), UI_SET_RELBIT = Ioc(1, 'U', 102, 4), UI_SET_LEDBIT = Ioc(1, 'U', 105, 4);
    static readonly nuint UI_DEV_SETUP = Ioc(1, 'U', 3, 92), UI_DEV_CREATE = Ioc(0, 'U', 1, 0), UI_DEV_DESTROY = Ioc(0, 'U', 2, 0);

    public sealed record Device(string Path, string Name, int Fd, bool Keyboard, bool Mouse);

    static bool Bit(byte* bits, int n) => (bits[n / 8] & (1 << (n % 8))) != 0;

    public static string Name(int fd)
    {
        var buffer = stackalloc byte[256];
        var n = ioctlp(fd, EVIOCGNAME(256), buffer);
        return n > 0 ? Marshal.PtrToStringUTF8((IntPtr)buffer) ?? "" : "";
    }

    /// Every keyboard and mouse, opened for reading. Capsay's own virtual keyboard is left out.
    public static List<Device> Open(out string? problem)
    {
        problem = null;
        var found = new List<Device>();
        string[] paths;
        try { paths = Directory.GetFiles("/dev/input", "event*"); } catch { problem = "Capsay can't see /dev/input."; return found; }
        int denied = 0;
        var keys = stackalloc byte[96];
        var rels = stackalloc byte[4];
        foreach (var path in paths.OrderBy(p => p, StringComparer.Ordinal))
        {
            var fd = open(path, O_RDONLY | O_CLOEXEC);
            if (fd < 0) { denied++; continue; }
            new Span<byte>(keys, 96).Clear();
            new Span<byte>(rels, 4).Clear();
            ioctlp(fd, EVIOCGBIT(EV_KEY, 96), keys);
            ioctlp(fd, EVIOCGBIT(EV_REL, 4), rels);
            var name = Name(fd);
            bool keyboard = Bit(keys, KEY_A) && Bit(keys, KEY_CAPSLOCK) && Bit(keys, KEY_SPACE);
            bool mouse = Bit(keys, BTN_LEFT) && (Bit(rels, REL_X) || Bit(rels, REL_WHEEL)) || Bit(keys, BTN_LEFT) && name.Contains("Touchpad", StringComparison.OrdinalIgnoreCase);
            if (name.StartsWith("Capsay", StringComparison.Ordinal) || !keyboard && !mouse) { close(fd); continue; }
            found.Add(new Device(path, name, fd, keyboard, mouse));
        }
        if (!found.Any(d => d.Keyboard))
            problem = denied > 0
                ? "Capsay isn't allowed to read the keyboard. Run install.sh in the Capsay folder, then log out and back in."
                : "Capsay found no keyboard.";
        return found;
    }

    /// Takes a keyboard for Capsay alone: its keys reach apps only through Capsay's virtual keyboard.
    public static bool Grab(int fd, bool on) => ioctl(fd, EVIOCGRAB, on ? 1 : 0) == 0;

    public static bool LedOn(int fd, int led)
    {
        var bits = stackalloc byte[8];
        new Span<byte>(bits, 8).Clear();
        return ioctlp(fd, EVIOCGLED(8), bits) >= 0 && Bit(bits, led);
    }

    /// Blocks until events arrive. Returns how many were read, or -1 when the device is gone.
    public static int Read(int fd, InputEvent[] events)
    {
        fixed (InputEvent* p = events)
        {
            var n = read(fd, p, sizeof(InputEvent) * events.Length);
            return n < 0 ? -1 : (int)(n / sizeof(InputEvent));
        }
    }

    public static void Write(int fd, ushort type, ushort code, int value)
    {
        var e = new InputEvent { Type = type, Code = code, Value = value };
        write(fd, &e, sizeof(InputEvent));
    }

    public static void Sync(int fd) => Write(fd, EV_SYN, 0, 0);

    /// Capsay's virtual keyboard, which every key the person types (bar Caps Lock) and every key
    /// Capsay presses goes through. Returns -1 when uinput isn't allowed.
    public static int CreateKeyboard()
    {
        var fd = open("/dev/uinput", O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) return -1;
        ioctl(fd, UI_SET_EVBIT, EV_KEY);
        ioctl(fd, UI_SET_EVBIT, EV_SYN);
        ioctl(fd, UI_SET_EVBIT, EV_MSC);
        ioctl(fd, UI_SET_EVBIT, EV_LED);
        ioctl(fd, UI_SET_EVBIT, EV_REL);
        for (int k = 1; k < 256; k++) ioctl(fd, UI_SET_KEYBIT, k);
        foreach (var b in new[] { BTN_LEFT, BTN_RIGHT, BTN_MIDDLE }) ioctl(fd, UI_SET_KEYBIT, b);
        ioctl(fd, UI_SET_RELBIT, REL_WHEEL);
        for (int l = 0; l < 3; l++) ioctl(fd, UI_SET_LEDBIT, l);
        var setup = stackalloc byte[92];
        new Span<byte>(setup, 92).Clear();
        *(ushort*)setup = 0x06; // BUS_VIRTUAL
        *(ushort*)(setup + 2) = 0x4341;
        *(ushort*)(setup + 4) = 0x5053;
        *(ushort*)(setup + 6) = 1;
        var name = "Capsay virtual keyboard"u8;
        name.CopyTo(new Span<byte>(setup + 8, 79));
        if (ioctlp(fd, UI_DEV_SETUP, setup) < 0 || ioctl(fd, UI_DEV_CREATE, 0) < 0) { close(fd); return -1; }
        Thread.Sleep(150); // the desktop needs a moment to pick up a new keyboard
        return fd;
    }

    public static void Destroy(int fd)
    {
        if (fd < 0) return;
        ioctl(fd, UI_DEV_DESTROY, 0);
        close(fd);
    }
}
