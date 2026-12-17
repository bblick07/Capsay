using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;

namespace Capsay;

/// Small questions and notices, in Capsay's own look.
static class Dialog
{
    /// Shows a message with buttons; returns the index of the one clicked (-1 when closed).
    public static Task<int> Show(string text, params string[] buttons)
    {
        var done = new TaskCompletionSource<int>();
        var window = new Window
        {
            Title = "Capsay", Width = 440, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterScreen,
            Background = Theme.Brush(Theme.Surface), FontFamily = Theme.Font, Topmost = true,
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Spacing = 8, Margin = new Thickness(0, 16, 0, 0) };
        for (int i = 0; i < buttons.Length; i++)
        {
            var index = i;
            row.Children.Add(Theme.Button(buttons[i], () => { done.TrySetResult(index); window.Close(); }, primary: i == 0));
        }
        window.Content = new StackPanel { Margin = new Thickness(20), Children = { Theme.Label(text, 13.5), row } };
        window.Closed += (_, _) => done.TrySetResult(-1);
        window.Show();
        window.Activate();
        return done.Task;
    }

    public static async Task<bool> Ask(string text, string yes, string no) => await Show(text, yes, no) == 0;

    public static Task Say(string text) => Show(text, "OK");
}

/// What the shared code calls MessageBox.
static class MessageBox
{
    public static void Show(string text, string title = "Capsay") => _ = Dialog.Say(text);
}
