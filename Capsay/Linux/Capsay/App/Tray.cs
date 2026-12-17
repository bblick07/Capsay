using Avalonia.Controls;
using SkiaSharp;

namespace Capsay;

/// The tray icon and its menu (StatusNotifierItem: GNOME with the AppIndicator extension, which
/// Ubuntu has, KDE, Cinnamon, XFCE). Clicking it opens the menu, rebuilt each time it opens.
sealed class Tray : IDisposable
{
    readonly TrayIcon icon = new();
    readonly NativeMenu menu = new();
    public Action<Menu> Build = _ => { };

    public sealed class Menu(NativeMenu native)
    {
        public void Label(string text) => native.Items.Add(new NativeMenuItem(text.Length > 70 ? text[..69] + "…" : text) { IsEnabled = false });
        public void Separator() => native.Items.Add(new NativeMenuItemSeparator());
        public void Item(string title, bool? on, Action action)
        {
            var item = new NativeMenuItem(title);
            if (on is bool b) { item.ToggleType = NativeMenuItemToggleType.CheckBox; item.IsChecked = b; }
            item.Click += (_, _) => System.Windows.Application.Current.Dispatcher.BeginInvoke(action);
            native.Items.Add(item);
        }
    }

    public Tray()
    {
        icon.Menu = menu;
        menu.NeedsUpdate += (_, _) => Rebuild();
        Rebuild();
        TrayIcon.SetIcons(Avalonia.Application.Current!, new Avalonia.Controls.TrayIcons { icon });
    }

    void Rebuild()
    {
        menu.Items.Clear();
        Build(new Menu(menu));
    }

    public void Show(KeycapIcons.Kind kind, string tip)
    {
        icon.Icon = KeycapIcons.For(kind);
        Tip(tip);
        icon.IsVisible = true;
        Rebuild();
    }

    public void Tip(string text) => icon.ToolTipText = text.Length > 100 ? text[..99] + "…" : text;

    /// A desktop notification.
    public void Notify(string title, string text) => Task.Run(() => Sh.Run("notify-send", "--app-name=Capsay", "-i", Path.Combine(Paths.AppDir, "capsay.png"), title, text));

    public void Dispose() => icon.IsVisible = false;
}

/// The tray icon: a small keycap with a light that shows what Capsay is doing.
static class KeycapIcons
{
    public enum Kind { Ready, Listening, Busy, Loading, Problem }
    static readonly Dictionary<Kind, WindowIcon> Cache = [];

    public static WindowIcon For(Kind kind)
    {
        if (Cache.TryGetValue(kind, out var cached)) return cached;
        const int size = 64;
        using var surface = SKSurface.Create(new SKImageInfo(size, size, SKColorType.Rgba8888, SKAlphaType.Premul));
        var c = surface.Canvas;
        c.Clear(SKColors.Transparent);
        using var fill = new SKPaint { Color = new SKColor(0xF3, 0xF1, 0xEC), IsAntialias = true };
        using var edge = new SKPaint { Color = new SKColor(0x2A, 0x28, 0x25), IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = 4 };
        var key = new SKRoundRect(SKRect.Create(6, 8, 52, 48), 12);
        c.DrawRoundRect(key, fill);
        c.DrawRoundRect(key, edge);
        var light = kind switch
        {
            Kind.Listening => new SKColor(0xFF, 0x4B, 0x3A),
            Kind.Busy => new SKColor(0xF2, 0xA6, 0x3B),
            Kind.Ready => new SKColor(0x3F, 0xB9, 0x5A),
            Kind.Problem => new SKColor(0xD9, 0x30, 0x25),
            _ => new SKColor(0x9A, 0x96, 0x8E),
        };
        using var dot = new SKPaint { Color = light, IsAntialias = true };
        c.DrawCircle(23, 25, 7, dot);
        using var bar = new SKPaint { Color = new SKColor(0x2A, 0x28, 0x25) };
        c.DrawRect(SKRect.Create(16, 40, 32, 6), bar);
        using var image = surface.Snapshot();
        using var png = image.Encode(SKEncodedImageFormat.Png, 100);
        var icon = new WindowIcon(new MemoryStream(png.ToArray()));
        Cache[kind] = icon;
        return icon;
    }
}
