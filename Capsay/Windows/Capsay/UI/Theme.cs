using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;

namespace Capsay;

/// Colors, fonts and small building blocks shared by Capsay's windows.
static class Theme
{
    public static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI");
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static readonly Color Ink = Color.FromRgb(0xF3, 0xF1, 0xEC);
    public static readonly Color Muted = Color.FromRgb(0xA8, 0xA4, 0x9C);
    public static readonly Color Surface = Color.FromRgb(0x1C, 0x1B, 0x19);
    public static readonly Color Raised = Color.FromRgb(0x2A, 0x28, 0x25);
    public static readonly Color Line = Color.FromRgb(0x3A, 0x37, 0x33);
    public static readonly Color Accent = Color.FromRgb(0xF2, 0xA6, 0x3B);   // warm amber: the Caps Lock light
    public static readonly Color Listening = Color.FromRgb(0xFF, 0x6B, 0x5A);
    public static readonly Color Good = Color.FromRgb(0x7B, 0xC9, 0x8A);
    public static readonly Color Bad = Color.FromRgb(0xFF, 0x8A, 0x7A);
    public static readonly Color Blue = Color.FromRgb(0x3D, 0xB8, 0xF5);      // the logo's sound waves
    public static readonly Color Glass = Color.FromRgb(0x14, 0x19, 0x22);

    public static SolidColorBrush Brush(Color c, double opacity = 1) => new(Color.FromArgb((byte)(opacity * 255), c.R, c.G, c.B));

    public static DropShadowEffect Shadow => new() { BlurRadius = 24, ShadowDepth = 4, Opacity = 0.45, Color = Colors.Black };

    public static TextBlock Label(string text, double size = 13, Color? color = null, FontWeight? weight = null) => new()
    {
        Text = text, FontFamily = Font, FontSize = size, Foreground = Brush(color ?? Ink), FontWeight = weight ?? FontWeights.Normal,
        TextWrapping = TextWrapping.Wrap,
    };

    public static TextBlock Glyph(string code, double size = 14, Color? color = null) => new()
    {
        Text = code, FontFamily = Icons, FontSize = size, Foreground = Brush(color ?? Ink), VerticalAlignment = VerticalAlignment.Center,
    };

    /// A flat button with a hover state.
    public static Button Button(object content, Action click, bool primary = false, string? tip = null)
    {
        var normal = primary ? Brush(Accent) : Brush(Raised);
        var hover = primary ? Brush(Color.FromRgb(0xFF, 0xB8, 0x55)) : Brush(Line);
        var border = new Border
        {
            CornerRadius = new CornerRadius(8), Padding = new Thickness(12, 6, 12, 6), Background = normal,
            Child = content is string s ? Label(s, 13, primary ? Color.FromRgb(0x1A, 0x14, 0x0C) : Ink, primary ? FontWeights.SemiBold : FontWeights.Normal) : (UIElement)content,
        };
        var template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
        var button = new Button { Content = border, Template = template, Cursor = Cursors.Hand, Focusable = false, ToolTip = tip };
        if (tip != null) AutomationPropertiesName(button, tip);
        button.MouseEnter += (_, _) => border.Background = hover;
        button.MouseLeave += (_, _) => border.Background = normal;
        button.Click += (_, _) => click();
        return button;
    }

    public static Button IconButton(string glyph, string title, Action click)
    {
        var border = new Border { CornerRadius = new CornerRadius(6), Width = 28, Height = 28, Background = Brushes.Transparent, Child = Glyph(glyph, 13, Muted) };
        ((TextBlock)border.Child).HorizontalAlignment = HorizontalAlignment.Center;
        var template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
        var button = new Button { Content = border, Template = template, Cursor = Cursors.Hand, Focusable = false, ToolTip = title };
        AutomationPropertiesName(button, title);
        button.MouseEnter += (_, _) => border.Background = Brush(Line);
        button.MouseLeave += (_, _) => border.Background = Brushes.Transparent;
        button.Click += (_, _) => click();
        return button;
    }

    /// A round icon button. `lit` paints it as switched on.
    public static (Button Button, Action<bool> Lit) Circle(string glyph, string title, Action click)
    {
        var icon = Glyph(glyph, 14, Ink);
        icon.HorizontalAlignment = HorizontalAlignment.Center;
        var border = new Border { CornerRadius = new CornerRadius(19), Width = 38, Height = 38, Child = icon, BorderThickness = new Thickness(1), Effect = Shadow };
        var template = new ControlTemplate(typeof(Button)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
        var button = new Button { Content = border, Template = template, Cursor = Cursors.Hand, Focusable = false, ToolTip = title, Margin = new Thickness(8, 0, 0, 0) };
        AutomationPropertiesName(button, title);
        bool on = false;
        void Paint(bool hover)
        {
            border.Background = on ? Brush(Blue, hover ? 1 : 0.92) : Brush(hover ? Line : Glass, 0.94);
            border.BorderBrush = Brush(Colors.White, on ? 0.45 : 0.16);
            icon.Foreground = Brush(on ? Glass : Ink);
        }
        button.MouseEnter += (_, _) => Paint(true);
        button.MouseLeave += (_, _) => Paint(false);
        button.Click += (_, _) => click();
        Paint(false);
        return (button, value => { on = value; Paint(button.IsMouseOver); });
    }

    /// A pill that switches on and off.
    public static ToggleButton Toggle(string glyph, string title, bool on, Action<bool> changed)
    {
        var icon = Glyph(glyph, 12);
        var text = Label(title, 12);
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Children = { icon, text } };
        text.Margin = new Thickness(6, 0, 0, 0);
        var border = new Border { CornerRadius = new CornerRadius(12), Padding = new Thickness(10, 4, 10, 4), Child = panel, BorderThickness = new Thickness(1) };
        var template = new ControlTemplate(typeof(ToggleButton)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) };
        var toggle = new ToggleButton { Content = border, Template = template, IsChecked = on, Cursor = Cursors.Hand, Focusable = false };
        AutomationPropertiesName(toggle, title);
        void Paint()
        {
            var active = toggle.IsChecked == true;
            border.Background = active ? Brush(Accent, 0.18) : Brushes.Transparent;
            border.BorderBrush = active ? Brush(Accent, 0.7) : Brush(Line);
            icon.Foreground = text.Foreground = Brush(active ? Accent : Muted);
        }
        toggle.Checked += (_, _) => { Paint(); changed(true); };
        toggle.Unchecked += (_, _) => { Paint(); changed(false); };
        Paint();
        return toggle;
    }

    static void AutomationPropertiesName(DependencyObject o, string name) => System.Windows.Automation.AutomationProperties.SetName(o, name);
}
