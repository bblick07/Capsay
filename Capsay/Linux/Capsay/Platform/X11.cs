using System.Runtime.InteropServices;
using System.Text;

namespace Capsay;

/// The X11 calls Capsay needs: which window is in front, where it is, moving the pointer and
/// reading the screen. On a Wayland session this reaches only apps running through XWayland.
static unsafe class X11
{
    const string Lib = "libX11.so.6", Tst = "libXtst.so.6", Ext = "libXext.so.6";
    [DllImport(Lib)] static extern int XInitThreads();
    [DllImport(Lib)] static extern IntPtr XOpenDisplay(IntPtr name);
    [DllImport(Lib)] static extern nuint XDefaultRootWindow(IntPtr d);
    [DllImport(Lib)] static extern int XDefaultScreen(IntPtr d);
    [DllImport(Lib)] static extern int XDisplayWidth(IntPtr d, int screen);
    [DllImport(Lib)] static extern int XDisplayHeight(IntPtr d, int screen);
    [DllImport(Lib)] static extern nuint XInternAtom(IntPtr d, string name, int onlyIfExists);
    [DllImport(Lib)] static extern int XGetWindowProperty(IntPtr d, nuint w, nuint property, nint offset, nint length, int delete, nuint type,
        out nuint actualType, out int actualFormat, out nuint items, out nuint after, out IntPtr data);
    [DllImport(Lib)] static extern int XFree(IntPtr data);
    [DllImport(Lib)] static extern int XGetGeometry(IntPtr d, nuint w, out nuint root, out int x, out int y, out uint width, out uint height, out uint border, out uint depth);
    [DllImport(Lib)] static extern int XTranslateCoordinates(IntPtr d, nuint from, nuint to, int x, int y, out int toX, out int toY, out nuint child);
    [DllImport(Lib)] static extern int XQueryPointer(IntPtr d, nuint w, out nuint root, out nuint child, out int rootX, out int rootY, out int winX, out int winY, out uint mask);
    [DllImport(Lib)] static extern int XWarpPointer(IntPtr d, nuint src, nuint dest, int sx, int sy, uint sw, uint sh, int dx, int dy);
    [DllImport(Lib)] static extern int XFlush(IntPtr d);
    [DllImport(Lib)] static extern int XSync(IntPtr d, int discard);
    [DllImport(Lib)] static extern int XSendEvent(IntPtr d, nuint w, int propagate, nint mask, byte* ev);
    [DllImport(Lib)] static extern IntPtr XGetImage(IntPtr d, nuint w, int x, int y, uint width, uint height, nuint planeMask, int format);
    [DllImport(Lib)] static extern byte XKeysymToKeycode(IntPtr d, nuint keysym);
    [DllImport(Lib)] static extern nuint XStringToKeysym(string name);
    [DllImport(Lib)] static extern int XMoveResizeWindow(IntPtr d, nuint w, int x, int y, uint width, uint height);
    [DllImport(Lib)] static extern int XQueryTree(IntPtr d, nuint w, out nuint root, out nuint parent, out IntPtr children, out uint count);
    [DllImport(Lib)] static extern IntPtr XSetErrorHandler(IntPtr handler);
    [DllImport(Tst)] static extern int XTestFakeButtonEvent(IntPtr d, uint button, int press, nuint delay);
    [DllImport(Tst)] static extern int XTestFakeMotionEvent(IntPtr d, int screen, int x, int y, nuint delay);
    [DllImport(Ext)] static extern void XShapeCombineRectangles(IntPtr d, nuint w, int kind, int x, int y, short* rects, int count, int op, int ordering);

    static readonly object Gate = new();
    static IntPtr display;
    static bool tried;
    static readonly Dictionary<string, nuint> Atoms = [];

    [UnmanagedCallersOnly(CallConvs = [typeof(System.Runtime.CompilerServices.CallConvCdecl)])]
    static int IgnoreErrors(IntPtr d, IntPtr e) => 0; // a window that closed mid-call is not a crash

    /// Capsay's own connection, opened once. Null when there's no X server.
    static IntPtr D
    {
        get
        {
            if (tried) return display;
            tried = true;
            if (Environment.GetEnvironmentVariable("DISPLAY") is not { Length: > 0 }) return IntPtr.Zero;
            try
            {
                XInitThreads();
                display = XOpenDisplay(IntPtr.Zero);
                if (display != IntPtr.Zero) XSetErrorHandler((IntPtr)(delegate* unmanaged[Cdecl]<IntPtr, IntPtr, int>)&IgnoreErrors);
            }
            catch (DllNotFoundException) { display = IntPtr.Zero; }
            return display;
        }
    }

    public static bool Available { get { lock (Gate) return D != IntPtr.Zero; } }
    static nuint Root => XDefaultRootWindow(D);

    static nuint Atom(string name)
    {
        if (Atoms.TryGetValue(name, out var a)) return a;
        return Atoms[name] = XInternAtom(D, name, 0);
    }

    static ulong[] Longs(nuint w, string property)
    {
        if (XGetWindowProperty(D, w, Atom(property), 0, 1024, 0, 0, out _, out var format, out var n, out _, out var data) != 0 || data == IntPtr.Zero) return [];
        try
        {
            if (format != 32) return [];
            var result = new ulong[(int)n];
            for (int i = 0; i < (int)n; i++) result[i] = (ulong)Marshal.ReadInt64(data, i * 8);
            return result;
        }
        finally { XFree(data); }
    }

    static string Text(nuint w, string property)
    {
        if (XGetWindowProperty(D, w, Atom(property), 0, 4096, 0, 0, out _, out var format, out var n, out _, out var data) != 0 || data == IntPtr.Zero) return "";
        try { return format == 8 ? Encoding.UTF8.GetString((byte*)data, (int)n) : ""; }
        finally { XFree(data); }
    }

    /// The window the window manager says is in front.
    public static nuint Active()
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return 0;
            var v = Longs(Root, "_NET_ACTIVE_WINDOW");
            return v.Length > 0 ? (nuint)v[0] : 0;
        }
    }

    public static uint Pid(nuint w)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero || w == 0) return 0;
            var v = Longs(w, "_NET_WM_PID");
            return v.Length > 0 ? (uint)v[0] : 0;
        }
    }

    public static string Title(nuint w)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero || w == 0) return "";
            var t = Text(w, "_NET_WM_NAME");
            return t.Length > 0 ? t : Text(w, "WM_NAME");
        }
    }

    public static bool Exists(nuint w)
    {
        lock (Gate) return D != IntPtr.Zero && w != 0 && XGetGeometry(D, w, out _, out _, out _, out _, out _, out _, out _) != 0;
    }

    /// The window's frame in screen pixels, including the title bar the window manager draws.
    public static Native.RECT Frame(nuint w)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero || w == 0 || XGetGeometry(D, w, out _, out _, out _, out var width, out var height, out _, out _) == 0) return default;
            XTranslateCoordinates(D, w, Root, 0, 0, out var x, out var y, out _);
            var extents = Longs(w, "_NET_FRAME_EXTENTS"); // left, right, top, bottom
            int l = 0, r = 0, t = 0, b = 0;
            if (extents.Length == 4) (l, r, t, b) = ((int)extents[0], (int)extents[1], (int)extents[2], (int)extents[3]);
            return new Native.RECT { Left = x - l, Top = y - t, Right = x + (int)width + r, Bottom = y + (int)height + b };
        }
    }

    /// Top-level windows, front first.
    public static List<nuint> Stacking()
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return [];
            var v = Longs(Root, "_NET_CLIENT_LIST_STACKING");
            return v.Reverse().Select(x => (nuint)x).ToList();
        }
    }

    /// The top-level window under a point, skipping Capsay's own when asked.
    public static nuint At(int x, int y, bool skipSelf = false)
    {
        foreach (var w in Stacking())
        {
            if (skipSelf && Pid(w) == Environment.ProcessId) continue;
            if (Longs(w, "_NET_WM_STATE").Contains(Atom("_NET_WM_STATE_HIDDEN"))) continue;
            var f = Frame(w);
            if (x >= f.Left && x < f.Right && y >= f.Top && y < f.Bottom) return w;
        }
        return 0;
    }

    static void Message(nuint w, string type, params long[] data)
    {
        var ev = stackalloc byte[192];
        new Span<byte>(ev, 192).Clear();
        *(int*)ev = 33; // ClientMessage
        *(int*)(ev + 16) = 1; // send_event
        *(IntPtr*)(ev + 24) = D;
        *(nuint*)(ev + 32) = w;
        *(nuint*)(ev + 40) = Atom(type);
        *(int*)(ev + 48) = 32;
        for (int i = 0; i < data.Length && i < 5; i++) *(long*)(ev + 56 + 8 * i) = data[i];
        XSendEvent(D, Root, 0, (1 << 20) | (1 << 19), ev); // SubstructureRedirect | SubstructureNotify
        XFlush(D);
    }

    public static void Activate(nuint w) { lock (Gate) if (D != IntPtr.Zero) Message(w, "_NET_ACTIVE_WINDOW", 2, 0, 0); }
    public static void Close(nuint w) { lock (Gate) if (D != IntPtr.Zero) Message(w, "_NET_CLOSE_WINDOW", 0, 2); }
    public static void Minimize(nuint w) { lock (Gate) if (D != IntPtr.Zero) Message(w, "WM_CHANGE_STATE", 3); }

    /// Turns maximized off, then sets the frame.
    public static void Place(nuint w, Native.RECT r)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return;
            Message(w, "_NET_WM_STATE", 0, (long)Atom("_NET_WM_STATE_MAXIMIZED_VERT"), (long)Atom("_NET_WM_STATE_MAXIMIZED_HORZ"), 1);
            var extents = Longs(w, "_NET_FRAME_EXTENTS");
            int l = 0, right = 0, t = 0, b = 0;
            if (extents.Length == 4) (l, right, t, b) = ((int)extents[0], (int)extents[1], (int)extents[2], (int)extents[3]);
            XMoveResizeWindow(D, w, r.Left, r.Top, (uint)Math.Max(50, r.Width - l - right), (uint)Math.Max(50, r.Height - t - b));
            XFlush(D);
        }
    }

    public static (int X, int Y) Pointer()
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return (0, 0);
            XQueryPointer(D, Root, out _, out _, out var x, out var y, out _, out _, out _);
            return (x, y);
        }
    }

    public static void MovePointer(int x, int y)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return;
            XTestFakeMotionEvent(D, -1, x, y, 0);
            XFlush(D);
        }
    }

    /// Button 1 left, 3 right; 4 and 5 scroll up and down.
    public static void Button(uint button, bool press)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return;
            XTestFakeButtonEvent(D, button, press ? 1 : 0, 0);
            XFlush(D);
        }
    }

    /// The evdev code for an X keysym on the current layout, or -1.
    public static int EvdevCode(string keysym)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return -1;
            var sym = XStringToKeysym(keysym);
            if (sym == 0) return -1;
            var code = XKeysymToKeycode(D, sym);
            return code >= 8 ? code - 8 : -1;
        }
    }

    public static (int Width, int Height) ScreenSize()
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero) return (0, 0);
            var s = XDefaultScreen(D);
            return (XDisplayWidth(D, s), XDisplayHeight(D, s));
        }
    }

    /// BGRA pixels of a part of the screen.
    public static byte[]? Capture(int x, int y, int width, int height, out int stride)
    {
        stride = 0;
        lock (Gate)
        {
            if (D == IntPtr.Zero || width <= 0 || height <= 0) return null;
            var image = XGetImage(D, Root, x, y, (uint)width, (uint)height, unchecked((nuint)ulong.MaxValue), 2 /* ZPixmap */);
            if (image == IntPtr.Zero) return null;
            try
            {
                var data = Marshal.ReadIntPtr(image, 16);
                stride = Marshal.ReadInt32(image, 44);
                var bits = Marshal.ReadInt32(image, 48);
                if (bits != 32) return null;
                var bytes = new byte[stride * height];
                Marshal.Copy(data, bytes, 0, bytes.Length);
                return bytes;
            }
            finally
            {
                var destroy = (delegate* unmanaged[Cdecl]<IntPtr, int>)Marshal.ReadIntPtr(image, 96);
                destroy(image);
            }
        }
    }

    /// Where a window takes clicks; an empty list makes it click-through everywhere.
    public static void InputShape(nuint w, IReadOnlyList<(int X, int Y, int Width, int Height)> areas)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero || w == 0) return;
            var rects = stackalloc short[Math.Max(1, areas.Count) * 4];
            for (int i = 0; i < areas.Count; i++)
            {
                rects[i * 4] = (short)areas[i].X; rects[i * 4 + 1] = (short)areas[i].Y;
                rects[i * 4 + 2] = (short)Math.Max(0, areas[i].Width); rects[i * 4 + 3] = (short)Math.Max(0, areas[i].Height);
            }
            try { XShapeCombineRectangles(D, w, 2 /* ShapeInput */, 0, 0, rects, areas.Count, 0 /* ShapeSet */, 0); } catch (DllNotFoundException) { }
            XFlush(D);
        }
    }

    /// Marks a window as a no-focus utility that stays on top and off the taskbar.
    public static void MakeOverlay(nuint w)
    {
        lock (Gate)
        {
            if (D == IntPtr.Zero || w == 0) return;
            Message(w, "_NET_WM_STATE", 1, (long)Atom("_NET_WM_STATE_SKIP_TASKBAR"), (long)Atom("_NET_WM_STATE_SKIP_PAGER"), 1);
            Message(w, "_NET_WM_STATE", 1, (long)Atom("_NET_WM_STATE_ABOVE"), 0, 1);
        }
    }
}
