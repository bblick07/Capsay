using System.Windows;
using SkiaSharp;

namespace Capsay;

/// A picture of the screen for a model that can see. Taken only when asked about the screen or
/// during a task, sent only to Ollama on this computer, and never saved. Needs X11: Wayland lets
/// an app read the screen only through a prompt each time.
static class ScreenGrab
{
    public static bool Allowed => X11.Available;

    /// Capsay's own windows are hidden for the moment a picture is taken.
    public static void Exclude(Avalonia.Controls.Window window) => OwnWindows.HideInPictures(window);

    /// The display showing `area`, else the one under the pointer.
    public static Rect Display(Rect? area)
    {
        int x, y;
        if (area is { } a && a.Width > 0) (x, y) = ((int)(a.X + a.Width / 2), (int)(a.Y + a.Height / 2));
        else (x, y) = X11.Pointer();
        var b = Monitors.At(x, y).Bounds;
        return new Rect(b.Left, b.Top, b.Width, b.Height);
    }

    static SKBitmap? Capture(Rect source, int width, int height)
    {
        var pixels = X11.Capture((int)source.X, (int)source.Y, (int)source.Width, (int)source.Height, out var stride);
        if (pixels == null) return null;
        var info = new SKImageInfo((int)source.Width, (int)source.Height, SKColorType.Bgra8888, SKAlphaType.Opaque);
        var full = new SKBitmap(info);
        unsafe
        {
            fixed (byte* p = pixels)
                for (int row = 0; row < info.Height; row++)
                    Buffer.MemoryCopy(p + row * stride, (byte*)full.GetPixels() + row * full.RowBytes, full.RowBytes, Math.Min(stride, full.RowBytes));
        }
        if (width == full.Width && height == full.Height) return full;
        var small = full.Resize(new SKImageInfo(Math.Max(1, width), Math.Max(1, height), SKColorType.Bgra8888, SKAlphaType.Opaque),
            width < full.Width / 4 ? SKFilterQuality.Low : SKFilterQuality.High);
        full.Dispose();
        return small;
    }

    /// The display showing `area`, as base64 JPEG at most `width` pixels wide. Each mark is drawn
    /// as a numbered yellow box, so a model can point at a control by its number.
    public static string Jpeg(Rect? area = null, IReadOnlyList<(int Number, Rect Box)>? marks = null, int width = 768)
    {
        if (!Allowed) throw new SayException("Looking at the screen needs an X11 session (choose \"Ubuntu on Xorg\" at the login screen).");
        var display = Display(area);
        var scale = Math.Min(1, width / display.Width);
        SKBitmap? image;
        using (OwnWindows.OutOfPicture())
            image = Capture(display, (int)(display.Width * scale), (int)(display.Height * scale));
        if (image == null) throw new SayException("Capsay couldn't read the screen.");
        using (image)
        {
            if (marks is { Count: > 0 }) Draw(image, marks, display, scale);
            using var data = image.Encode(SKEncodedImageFormat.Jpeg, 75);
            return Convert.ToBase64String(data.ToArray());
        }
    }

    static void Draw(SKBitmap image, IReadOnlyList<(int Number, Rect Box)> marks, Rect display, double scale)
    {
        using var canvas = new SKCanvas(image);
        using var pen = new SKPaint { Color = SKColors.Gold, StrokeWidth = 1.5f, Style = SKPaintStyle.Stroke, IsAntialias = true };
        using var fill = new SKPaint { Color = SKColors.Gold, Style = SKPaintStyle.Fill };
        using var ink = new SKPaint { Color = SKColors.Black, IsAntialias = true, TextSize = 9, Typeface = SKTypeface.FromFamilyName(null, SKFontStyle.Bold) };
        foreach (var (number, box) in marks)
        {
            var r = SKRect.Create((float)((box.X - display.X) * scale), (float)((box.Y - display.Y) * scale), (float)(box.Width * scale), (float)(box.Height * scale));
            canvas.DrawRect(r, pen);
            var label = number.ToString();
            var w = ink.MeasureText(label) + 2;
            var tag = SKRect.Create(r.Left, Math.Max(0, r.Top - 11), w, 11);
            canvas.DrawRect(tag, fill);
            canvas.DrawText(label, tag.Left + 1, tag.Bottom - 2, ink);
        }
    }

    /// A coarse grey grid of `area`, for telling whether the screen is still changing. The edges
    /// are left out, where Capsay's own glow moves.
    public static byte[]? Grid(Rect area, int columns = 48, int rows = 30)
    {
        area.Inflate(-24, -24);
        if (area.Width <= 4 || area.Height <= 4 || !Allowed) return null;
        try
        {
            using var image = Capture(area, columns, rows);
            if (image == null) return null;
            var grey = new byte[columns * rows];
            for (int y = 0; y < rows; y++)
                for (int x = 0; x < columns; x++)
                {
                    var c = image.GetPixel(x, y);
                    grey[y * columns + x] = (byte)((c.Blue * 29 + c.Green * 150 + c.Red * 77) >> 8);
                }
            return grey;
        }
        catch { return null; }
    }

    /// Share of grid cells that changed noticeably between two looks.
    public static double Change(byte[] a, byte[] b, int threshold = 14)
    {
        if (a.Length != b.Length || a.Length == 0) return 1;
        int changed = 0;
        for (int i = 0; i < a.Length; i++) if (Math.Abs(a[i] - b[i]) > threshold) changed++;
        return (double)changed / a.Length;
    }

    /// Lines of text on screen with where they are, read by Tesseract (no AI model) when it's
    /// installed. For windows that show little through accessibility: games, canvases, remote screens.
    public static async Task<List<(string Text, Rect Box)>> RecognizeText(Rect area)
    {
        var found = new List<(string, Rect)>();
        if (area.Width <= 4 || area.Height <= 4 || !Allowed || !Sh.Has("tesseract")) return found;
        try
        {
            var scale = Math.Min(2, 2400 / area.Width);
            byte[] png;
            using (OwnWindows.OutOfPicture())
            using (var image = Capture(area, (int)(area.Width * scale), (int)(area.Height * scale)))
            {
                if (image == null) return found;
                using var data = image.Encode(SKEncodedImageFormat.Png, 90);
                png = data.ToArray();
            }
            var r = await Task.Run(() => Sh.Run("tesseract", ["stdin", "stdout", "tsv"], 15000, inputBytes: png));
            if (!r.Ok) return found;
            var lines = new Dictionary<string, (List<string> Words, double L, double T, double R, double B)>();
            foreach (var row in r.Out.Split('\n').Skip(1))
            {
                var f = row.Split('\t');
                if (f.Length < 12 || f[0] != "5" || string.IsNullOrWhiteSpace(f[11])) continue;
                var key = $"{f[2]}.{f[3]}.{f[4]}";
                double l = double.Parse(f[6]), t = double.Parse(f[7]), w = double.Parse(f[8]), h = double.Parse(f[9]);
                if (!lines.TryGetValue(key, out var line)) line = ([], l, t, l + w, t + h);
                line.Words.Add(f[11]);
                lines[key] = (line.Words, Math.Min(line.L, l), Math.Min(line.T, t), Math.Max(line.R, l + w), Math.Max(line.B, t + h));
            }
            foreach (var line in lines.Values)
                found.Add((string.Join(" ", line.Words), new Rect(area.X + line.L / scale, area.Y + line.T / scale, (line.R - line.L) / scale, (line.B - line.T) / scale)));
        }
        catch (Exception e) { Log.Error("text recognition failed: " + e.Message); }
        return found;
    }
}
