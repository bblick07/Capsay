using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;

namespace Capsay;

/// The feedback form, opened from the tray menu.
sealed class FeedbackWindow : Window
{
    readonly List<string> files = [];
    readonly TextBox message = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 130 };
    readonly TextBox email = new();
    readonly TextBlock list = Line("", Capsay.Theme.Muted), note = Line("", Capsay.Theme.Accent);
    bool sending;

    public FeedbackWindow()
    {
        Title = "Send Feedback";
        Width = 500;
        Height = 520;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Capsay.Theme.Brush(Capsay.Theme.Surface);
        FontFamily = Capsay.Theme.Font;
        var body = new StackPanel { Margin = new Thickness(24) };
        body.Children.Add(Line("What happened, or what would you like?", Capsay.Theme.Ink));
        body.Children.Add(message);
        body.Children.Add(Line("Your email, if you'd like a reply (optional)", Capsay.Theme.Ink));
        body.Children.Add(email);
        var attach = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 12, 0, 0) };
        attach.Children.Add(Capsay.Theme.Button("Add Screenshot or Video (optional)", () => _ = Pick()));
        attach.Children.Add(Capsay.Theme.Button("Remove Files", () => { files.Clear(); ShowFiles(); }));
        body.Children.Add(attach);
        body.Children.Add(list);
        body.Children.Add(Line("This is sent to Capsay's developer over the internet, only when you press Send.", Capsay.Theme.Muted));
        body.Children.Add(note);
        body.Children.Add(Capsay.Theme.Button("Send", () => _ = Submit(), true));
        Content = new ScrollViewer { Content = body };
    }

    static TextBlock Line(string text, Color color) =>
        new() { Text = text, Foreground = Capsay.Theme.Brush(color), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 10, 0, 6) };

    void ShowFiles() => list.Text = string.Join("\n", files.Select(f => Path.GetFileName(f)));

    async Task Pick()
    {
        var picked = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            AllowMultiple = true,
            FileTypeFilter = [new FilePickerFileType("Images and video") { Patterns = FeedbackSender.Extensions.Select(x => "*." + x).ToArray() }],
        });
        Add(picked.Select(f => f.TryGetLocalPath()).OfType<string>());
    }

    void Add(IEnumerable<string> picked)
    {
        var all = files.Union(picked).ToList();
        if (!FeedbackSender.Fits(all)) { note.Text = "Attach up to 5 files, 15 MB in total."; return; }
        files.Clear();
        files.AddRange(all);
        note.Text = "";
        ShowFiles();
    }

    async Task Submit()
    {
        if (sending || string.IsNullOrWhiteSpace(message.Text)) return;
        sending = true;
        note.Text = "Sending...";
        var sent = await FeedbackSender.Send(message.Text, email.Text ?? "", files.ToList(), "Windows");
        sending = false;
        note.Text = sent ? "Thank you, your feedback was sent." : "That didn't send. Check your internet connection and try again.";
        if (!sent) return;
        message.Text = "";
        files.Clear();
        ShowFiles();
    }
}
