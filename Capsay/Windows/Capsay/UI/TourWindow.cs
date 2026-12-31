using System.Windows;
using System.Windows.Controls;

namespace Capsay;

/// The guided tour of every feature, shown on first launch and from the tray menu.
sealed class TourWindow : Window
{
    int index;
    readonly StackPanel body = new();
    readonly Button back, next;

    public TourWindow()
    {
        Title = "Capsay Tour";
        Width = 520;
        Height = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Theme.Brush(Theme.Surface);
        FontFamily = Theme.Font;
        back = Theme.Button("Back", () => Show(index - 1));
        next = Theme.Button("Next", () => { if (index == TourSteps.All.Length - 1) Close(); else Show(index + 1); }, true);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Theme.Button("Skip Tour", Close));
        buttons.Children.Add(back);
        buttons.Children.Add(next);
        back.Margin = next.Margin = new Thickness(8, 0, 0, 0);
        var page = new DockPanel { Margin = new Thickness(24) };
        DockPanel.SetDock(buttons, Dock.Bottom);
        page.Children.Add(buttons);
        page.Children.Add(body);
        Content = page;
        Show(0);
    }

    void Show(int to)
    {
        index = Math.Clamp(to, 0, TourSteps.All.Length - 1);
        var step = TourSteps.All[index];
        body.Children.Clear();
        Add($"{index + 1} of {TourSteps.All.Length}", 12, Theme.Muted);
        Add(step.Title, 22, Theme.Ink);
        Add(step.Text, 14, Theme.Ink);
        if (step.Say.Length > 0) Add("Try saying:", 14, Theme.Accent);
        foreach (var line in step.Say) Add($"“{line}”", 14, Theme.Muted);
        if (step.Practice)
        {
            var box = new TextBox { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 80, Margin = new Thickness(0, 8, 0, 0) };
            body.Children.Add(box);
            box.Loaded += (_, _) => box.Focus();
        }
        back.IsEnabled = index > 0;
        back.Opacity = index > 0 ? 1 : 0.4;
        // The label inside, not Content: that is the whole button, background and all.
        ((TextBlock)((Border)next.Content).Child).Text = index == TourSteps.All.Length - 1 ? "Finish" : "Next";
    }

    void Add(string text, double size, System.Windows.Media.Color color) =>
        body.Children.Add(new TextBlock { Text = text, FontSize = size, Foreground = Theme.Brush(color), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10) });
}
