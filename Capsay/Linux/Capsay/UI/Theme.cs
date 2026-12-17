using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Capsay;

/// Colors, fonts and small building blocks shared by Capsay's windows.
static class Theme
{
    public static readonly FontFamily Font = new("Ubuntu, Cantarell, Noto Sans, DejaVu Sans, sans-serif");

    public static readonly Color Ink = Color.FromRgb(0xF3, 0xF1, 0xEC);
    public static readonly Color Muted = Color.FromRgb(0xA8, 0xA4, 0x9C);
    public static readonly Color Surface = Color.FromRgb(0x1C, 0x1B, 0x19);
    public static readonly Color Raised = Color.FromRgb(0x2A, 0x28, 0x25);
    public static readonly Color Line = Color.FromRgb(0x3A, 0x37, 0x33);
    public static readonly Color Accent = Color.FromRgb(0xF2, 0xA6, 0x3B);
    public static readonly Color Listening = Color.FromRgb(0xFF, 0x6B, 0x5A);
    public static readonly Color Good = Color.FromRgb(0x7B, 0xC9, 0x8A);
    public static readonly Color Bad = Color.FromRgb(0xFF, 0x8A, 0x7A);
    public static readonly Color Blue = Color.FromRgb(0x3D, 0xB8, 0xF5);
    public static readonly Color Glass = Color.FromRgb(0x14, 0x19, 0x22);

    public static SolidColorBrush Brush(Color c, double opacity = 1) => new(Color.FromArgb((byte)(opacity * 255), c.R, c.G, c.B));

    public static BoxShadows Shadow => BoxShadows.Parse("0 4 24 0 #73000000");

    public static TextBlock Label(string text, double size = 13, Color? color = null, FontWeight? weight = null) => new()
    {
        Text = text, FontFamily = Font, FontSize = size, Foreground = Brush(color ?? Ink), FontWeight = weight ?? FontWeight.Normal,
        TextWrapping = TextWrapping.Wrap,
    };

    /// Icons drawn as paths: Linux has no one icon font everywhere.
    public static class Icons
    {
        public const string Pointer = "M3,2 L3,17 L7,13.4 L9.8,19.5 L12.4,18.3 L9.7,12.3 L15,12.3 Z";
        public const string Speaker = "M2,7.5 L6,7.5 L11,3.5 L11,16.5 L6,12.5 L2,12.5 Z M14,7 C15.5,8.5 15.5,11.5 14,13 M16.5,4.5 C19.5,7.5 19.5,12.5 16.5,15.5";
        public const string Mic = "M10,2.5 C11.7,2.5 13,3.8 13,5.5 L13,10 C13,11.7 11.7,13 10,13 C8.3,13 7,11.7 7,10 L7,5.5 C7,3.8 8.3,2.5 10,2.5 Z M4.5,9.5 C4.5,12.5 7,15 10,15 C13,15 15.5,12.5 15.5,9.5 M10,15 L10,18";
        public const string Trash = "M3.5,5.5 L16.5,5.5 M8,5.5 L8,3 L12,3 L12,5.5 M5.5,5.5 L6.5,17.5 L13.5,17.5 L14.5,5.5";
        public const string Close = "M5,5 L15,15 M15,5 L5,15";
        public const string Pause = "M6,4 L8.6,4 L8.6,16 L6,16 Z M11.4,4 L14,4 L14,16 L11.4,16 Z";
        public const string Play = "M6,3.5 L16,10 L6,16.5 Z";
        public const string Stop = "M5,5 L15,5 L15,15 L5,15 Z";
        public const string Check = "M4.5,10.5 L8.5,14.5 L15.5,6";
        public const string Alert = "M10,3.5 L10,12 M10,15 L10,16.5";
    }

    public static readonly HashSet<string> Filled = [Icons.Pause, Icons.Play, Icons.Stop, Icons.Pointer];

    public static Avalonia.Controls.Shapes.Path Icon(string data, double size, Color color)
    {
        var filled = Filled.Contains(data);
        return new Avalonia.Controls.Shapes.Path
        {
            Data = Geometry.Parse(data), Width = size, Height = size, Stretch = Stretch.Uniform,
            Fill = filled ? Brush(color) : null, Stroke = filled ? null : Brush(color), StrokeThickness = filled ? 0 : 1.6,
            StrokeLineCap = PenLineCap.Round, StrokeJoin = PenLineJoin.Round, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
    }

    /// A flat clickable pill. Built from a Border so the theme's own hover colors don't apply.
    public static Border Button(string text, Action click, bool primary = false, string? tip = null)
    {
        var normal = primary ? Brush(Accent) : Brush(Raised);
        var hover = primary ? Brush(Color.FromRgb(0xFF, 0xB8, 0x55)) : Brush(Line);
        var border = new Border
        {
            CornerRadius = new CornerRadius(8), Padding = new Thickness(12, 6, 12, 6), Background = normal, Cursor = new Cursor(StandardCursorType.Hand),
            Child = Label(text, 13, primary ? Color.FromRgb(0x1A, 0x14, 0x0C) : Ink, primary ? FontWeight.SemiBold : FontWeight.Normal),
        };
        if (tip != null) ToolTip.SetTip(border, tip);
        Clickable(border, click, b => b.Background = hover, b => b.Background = normal);
        return border;
    }

    static void Clickable(Border border, Action click, Action<Border> enter, Action<Border> leave)
    {
        border.PointerEntered += (_, _) => enter(border);
        border.PointerExited += (_, _) => leave(border);
        border.PointerReleased += (_, e) => { if (e.InitialPressMouseButton == MouseButton.Left) click(); };
    }

    /// A round icon button. `lit` paints it as switched on.
    public static (Border Button, Action<bool> Lit) Circle(string icon, string title, Action click)
    {
        var path = Icon(icon, 16, Ink);
        var border = new Border
        {
            CornerRadius = new CornerRadius(19), Width = 38, Height = 38, Child = path, BorderThickness = new Thickness(1), BoxShadow = Shadow,
            Cursor = new Cursor(StandardCursorType.Hand), Margin = new Thickness(8, 0, 0, 0),
        };
        ToolTip.SetTip(border, title);
        bool on = false, over = false;
        void Paint()
        {
            border.Background = on ? Brush(Blue, over ? 1 : 0.92) : Brush(over ? Line : Glass, 0.94);
            border.BorderBrush = Brush(Colors.White, on ? 0.45 : 0.16);
            var ink = Brush(on ? Glass : Ink);
            if (path.Fill != null) path.Fill = ink; else path.Stroke = ink;
        }
        Clickable(border, click, _ => { over = true; Paint(); }, _ => { over = false; Paint(); });
        Paint();
        return (border, value => { on = value; Paint(); });
    }
}
