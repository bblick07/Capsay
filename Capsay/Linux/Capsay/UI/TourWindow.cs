using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;

namespace Capsay;

/// The guided tour of every feature, shown on first launch and from the tray menu.
sealed class TourWindow : Window
{
    int index;
    readonly StackPanel body = new();
    readonly Border back, next;

    public TourWindow()
    {
        Title = "Capsay Tour";
        Width = 520;
        Height = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Capsay.Theme.Brush(Capsay.Theme.Surface);
        FontFamily = Capsay.Theme.Font;
        back = Capsay.Theme.Button("Back", () => Show(index - 1));
        next = Capsay.Theme.Button("Next", () => { if (index == TourSteps.All.Length - 1) Close(); else Show(index + 1); }, true);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Capsay.Theme.Button("Skip Tour", Close));
        buttons.Children.Add(back);
        buttons.Children.Add(next);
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
        Add($"{index + 1} of {TourSteps.All.Length}", 12, Capsay.Theme.Muted);
        Add(step.Title, 22, Capsay.Theme.Ink);
        Add(step.Text, 14, Capsay.Theme.Ink);
        if (step.Say.Length > 0) Add("Try saying:", 14, Capsay.Theme.Accent);
        foreach (var line in step.Say) Add($"“{line}”", 14, Capsay.Theme.Muted);
        if (step.Practice)
        {
            var box = new TextBox { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 80, Margin = new Thickness(0, 8, 0, 0) };
            body.Children.Add(box);
            box.AttachedToVisualTree += (_, _) => box.Focus();
        }
        back.IsEnabled = index > 0;
        ((TextBlock)next.Child!).Text = index == TourSteps.All.Length - 1 ? "Finish" : "Next";
    }

    void Add(string text, double size, Color color) =>
        body.Children.Add(new TextBlock { Text = text, FontSize = size, Foreground = Capsay.Theme.Brush(color), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10) });
}
