using System.Runtime.InteropServices;
using System.Windows;

namespace Capsay;

/// Pastes text into the focused app, then puts the clipboard back. Runs on the UI thread,
/// which owns the clipboard.
sealed class PasteManager
{
    static readonly TimeSpan RestoreDelay = TimeSpan.FromMilliseconds(250);

    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();

    (DataObject? items, uint sequence)? pendingRestore;

    public async Task Paste(string text)
    {
        // If the last restore has not run yet, the clipboard holds our own text: keep the older snapshot.
        DataObject? saved;
        if (pendingRestore is { } pending && pending.sequence == GetClipboardSequenceNumber()) saved = pending.items;
        else saved = Snapshot();

        var data = new DataObject();
        data.SetData(DataFormats.UnicodeText, text);
        // Windows' own conventions, so dictation stays out of clipboard history and cloud sync.
        data.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[4]));
        data.SetData("CanIncludeInClipboardHistory", new MemoryStream(new byte[4]));
        data.SetData("CanUploadToCloudClipboard", new MemoryStream(new byte[4]));
        if (!await Retry(() => Clipboard.SetDataObject(data, false))) throw new SayException("Another app is holding the clipboard.");
        var written = GetClipboardSequenceNumber();
        pendingRestore = (saved, written);

        InputInjector.Press(new Shortcut(["ctrl"], "v"));

        await Task.Delay(RestoreDelay);
        if (pendingRestore is not { } still || still.sequence != written) return;
        pendingRestore = null;
        // Something else was copied meanwhile: leave it alone.
        if (GetClipboardSequenceNumber() != written) return;
        await Retry(() =>
        {
            if (saved == null || saved.GetFormats(false).Length == 0) Clipboard.Clear();
            else Clipboard.SetDataObject(saved, true);
        });
    }

    /// The text selected in the app in front, read by copying it; the clipboard is put back.
    public async Task<string?> CopySelection()
    {
        var saved = Snapshot();
        var before = GetClipboardSequenceNumber();
        InputInjector.Press(new Shortcut(["ctrl"], "c"));
        for (int i = 0; i < 20 && GetClipboardSequenceNumber() == before; i++) await Task.Delay(25);
        if (GetClipboardSequenceNumber() == before) return null;
        string? text = null;
        await Retry(() => text = Clipboard.GetText());
        await Retry(() =>
        {
            if (saved == null || saved.GetFormats(false).Length == 0) Clipboard.Clear();
            else Clipboard.SetDataObject(saved, true);
        });
        return string.IsNullOrEmpty(text) ? null : text;
    }

    /// Copies every format that can be read, so images, files and rich text survive.
    static DataObject? Snapshot()
    {
        try
        {
            var current = Clipboard.GetDataObject();
            if (current == null) return null;
            var copy = new DataObject();
            foreach (var format in current.GetFormats(false))
            {
                try
                {
                    var value = current.GetData(format, false);
                    if (value != null) copy.SetData(format, value, false);
                }
                catch { } // some formats are rendered on demand by apps that have quit
            }
            return copy;
        }
        catch { return null; }
    }

    static async Task<bool> Retry(Action action)
    {
        for (int i = 0; i < 10; i++)
        {
            try { action(); return true; }
            catch (COMException) { await Task.Delay(30); }
            catch (ExternalException) { await Task.Delay(30); }
        }
        return false;
    }
}
