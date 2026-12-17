namespace Capsay;

/// The clipboard, through wl-clipboard on Wayland and xclip on X11.
static class ClipboardTool
{
    static bool Wayland => Sh.IsWayland && Sh.Has("wl-copy");

    public static string? Problem => Wayland || Sh.Has("xclip") ? null
        : "Pasting needs wl-clipboard or xclip. Run install.sh in the Capsay folder.";

    public static List<string> Types()
    {
        var r = Wayland ? Sh.Run("wl-paste", "--list-types") : Sh.Run("xclip", "-selection", "clipboard", "-o", "-t", "TARGETS");
        return r.Ok ? r.Out.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList() : [];
    }

    public static byte[]? Get(string type)
    {
        var path = Path.GetTempFileName();
        try
        {
            var r = Wayland ? Sh.Run("sh", "-c", "wl-paste --no-newline -t \"$1\" > \"$2\"", "sh", type, path)
                            : Sh.Run("sh", "-c", "xclip -selection clipboard -o -t \"$1\" > \"$2\"", "sh", type, path);
            return r.Ok ? File.ReadAllBytes(path) : null;
        }
        catch { return null; }
        finally { try { File.Delete(path); } catch { } }
    }

    public static string? GetText() => Get("text/plain;charset=utf-8") is { } b ? System.Text.Encoding.UTF8.GetString(b) : Get("UTF8_STRING") is { } u ? System.Text.Encoding.UTF8.GetString(u) : null;

    public static bool Set(string type, byte[] data)
    {
        var r = Wayland ? Sh.Run("wl-copy", ["-t", type], 3000, inputBytes: data)
                        : Sh.Run("xclip", ["-selection", "clipboard", "-i", "-t", type], 3000, inputBytes: data);
        return r.Ok;
    }

    public static bool SetText(string text) =>
        Wayland ? Sh.Run("wl-copy", [], 3000, input: text).Ok : Sh.Run("xclip", ["-selection", "clipboard", "-i"], 3000, input: text).Ok;

    public static void Clear()
    {
        if (Wayland) Sh.Run("wl-copy", "--clear");
        else Sh.Run("xclip", ["-selection", "clipboard", "-i"], 2000, input: "");
    }
}

/// The WPF Clipboard calls the shared code makes (Spotify reads a copied playlist link).
static class Clipboard
{
    public static string GetText() => ClipboardTool.GetText() ?? "";
    public static void SetText(string text) => ClipboardTool.SetText(text);
}
