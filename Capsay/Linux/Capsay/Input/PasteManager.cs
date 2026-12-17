namespace Capsay;

/// Pastes text into the focused app, then puts the clipboard back as it was.
sealed class PasteManager
{
    static readonly TimeSpan RestoreDelay = TimeSpan.FromMilliseconds(300);
    // What is kept of the clipboard, best first. Images and copied files survive; rich text keeps its plain text.
    static readonly string[] Kept = ["image/png", "text/uri-list", "x-special/gnome-copied-files", "text/plain;charset=utf-8", "UTF8_STRING", "text/plain"];

    (string Type, byte[] Data)? saved;
    string? written;

    public async Task Paste(string text)
    {
        if (ClipboardTool.Problem is { } problem) throw new SayException(problem);
        // A restore still waiting means the clipboard holds Capsay's own text: keep the older copy.
        var current = ClipboardTool.GetText();
        if (written == null || current != written) saved = await Task.Run(Snapshot);
        if (!await Task.Run(() => ClipboardTool.SetText(text))) throw new SayException("Capsay couldn't use the clipboard.");
        written = text;
        await Task.Delay(40);
        InputInjector.Press(new Shortcut(IsTerminal() ? ["ctrl", "shift"] : ["ctrl"], "v"));

        await Task.Delay(RestoreDelay);
        if (written != text) return;
        var keep = saved;
        written = null;
        // Something else was copied meanwhile: leave it alone.
        if (await Task.Run(ClipboardTool.GetText) != text) return;
        await Task.Run(() =>
        {
            if (keep is { } k) ClipboardTool.Set(k.Type, k.Data);
            else ClipboardTool.Clear();
        });
    }

    static (string, byte[])? Snapshot()
    {
        var types = ClipboardTool.Types();
        foreach (var type in Kept)
            if (types.Contains(type) && ClipboardTool.Get(type) is { Length: > 0 } data) return (type, data);
        return null;
    }

    /// Terminals paste with Ctrl+Shift+V.
    public static bool IsTerminal() => ForegroundApp.Current()?.Process is "gnome-terminal-server" or "konsole" or "kitty" or "alacritty"
        or "xterm" or "tilix" or "terminator" or "wezterm-gui" or "foot" or "xfce4-terminal" or "mate-terminal" or "lxterminal" or "ptyxis" or "kgx" or "ghostty";
}
