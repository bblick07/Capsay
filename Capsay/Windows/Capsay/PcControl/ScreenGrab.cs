using System.Runtime.InteropServices;
using System.Windows;
using Drawing = System.Drawing;
using Imaging = System.Drawing.Imaging;

namespace Capsay;

/// A picture of the screen for a model that can see. Taken only when asked about the screen or
/// during a task, sent only to Ollama on this PC, and never saved. All rects are physical screen
/// pixels, the same as UI Automation gives them (Capsay is per-monitor DPI aware).
static class ScreenGrab
{
    /// Windows needs no permission to read the screen.
    public static bool Allowed => true;

    const uint WDA_EXCLUDEFROMCAPTURE = 0x11;
    [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint affinity);

    /// Keeps one of Capsay's own windows (the panel, the task overlay) out of every picture,
    /// on Windows 10 2004 and later.
    public static void Exclude(Window window)
    {
        void Apply()
        {
            var handle = new System.Windows.Interop.WindowInteropHelper(window).Handle;
            if (handle != IntPtr.Zero) SetWindowDisplayAffinity(handle, WDA_EXCLUDEFROMCAPTURE);
        }
        if (new System.Windows.Interop.WindowInteropHelper(window).Handle != IntPtr.Zero) Apply();
        else window.SourceInitialized += (_, _) => Apply();
    }

    /// The monitor showing `area`, else the one under the pointer.
    public static Rect Display(Rect? area)
    {
        Drawing.Point point;
        if (area is { } a && a.Width > 0) point = new Drawing.Point((int)(a.X + a.Width / 2), (int)(a.Y + a.Height / 2));
        else { Native.GetCursorPos(out var p); point = new Drawing.Point(p.X, p.Y); }
        var b = System.Windows.Forms.Screen.FromPoint(point).Bounds;
        return new Rect(b.X, b.Y, b.Width, b.Height);
    }

    static Drawing.Bitmap Capture(Rect source, int width, int height)
    {
        var full = new Drawing.Bitmap(Math.Max(1, (int)source.Width), Math.Max(1, (int)source.Height), Imaging.PixelFormat.Format24bppRgb);
        using (var g = Drawing.Graphics.FromImage(full))
            g.CopyFromScreen((int)source.X, (int)source.Y, 0, 0, full.Size, Drawing.CopyPixelOperation.SourceCopy);
        if (width == full.Width && height == full.Height) return full;
        var small = new Drawing.Bitmap(Math.Max(1, width), Math.Max(1, height), Imaging.PixelFormat.Format24bppRgb);
        using (var g = Drawing.Graphics.FromImage(small))
        {
            g.InterpolationMode = width < full.Width / 4 ? Drawing.Drawing2D.InterpolationMode.Bilinear : Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
            g.DrawImage(full, 0, 0, width, height);
        }
        full.Dispose();
        return small;
    }

    /// The display showing `area`, as base64 JPEG at most `width` pixels wide. Each mark is drawn
    /// as a numbered yellow box, so a model can point at a control by its number.
    public static string Jpeg(Rect? area = null, IReadOnlyList<(int Number, Rect Box)>? marks = null, int width = 768)
    {
        var display = Display(area);
        var scale = Math.Min(1, width / display.Width);
        using var image = Capture(display, (int)(display.Width * scale), (int)(display.Height * scale));
        if (marks is { Count: > 0 }) Draw(image, marks, display, scale);
        using var stream = new MemoryStream();
        var jpeg = Imaging.ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == Imaging.ImageFormat.Jpeg.Guid);
        using var options = new Imaging.EncoderParameters(1);
        options.Param[0] = new Imaging.EncoderParameter(Imaging.Encoder.Quality, 75L);
        image.Save(stream, jpeg, options);
        return Convert.ToBase64String(stream.ToArray());
    }

    static void Draw(Drawing.Bitmap image, IReadOnlyList<(int Number, Rect Box)> marks, Rect display, double scale)
    {
        using var g = Drawing.Graphics.FromImage(image);
        using var pen = new Drawing.Pen(Drawing.Color.Gold, 1.5f);
        using var fill = new Drawing.SolidBrush(Drawing.Color.Gold);
        using var font = new Drawing.Font("Segoe UI", 8, Drawing.FontStyle.Bold, Drawing.GraphicsUnit.Pixel);
        g.TextRenderingHint = Drawing.Text.TextRenderingHint.AntiAliasGridFit;
        foreach (var (number, box) in marks)
        {
            var r = new Drawing.RectangleF((float)((box.X - display.X) * scale), (float)((box.Y - display.Y) * scale), (float)(box.Width * scale), (float)(box.Height * scale));
            g.DrawRectangle(pen, r.X, r.Y, r.Width, r.Height);
            var label = number.ToString();
            var size = g.MeasureString(label, font);
            var tag = new Drawing.RectangleF(r.X, Math.Max(0, r.Y - size.Height), size.Width + 2, size.Height);
            g.FillRectangle(fill, tag);
            g.DrawString(label, font, Drawing.Brushes.Black, tag.X + 1, tag.Y);
        }
    }

    /// A coarse grey grid of `area`, for telling whether the screen is still changing. Tiny, so
    /// each look costs a few milliseconds.
    public static byte[]? Grid(Rect area, int columns = 48, int rows = 30)
    {
        if (area.Width <= 4 || area.Height <= 4) return null;
        try
        {
            using var image = Capture(area, columns, rows);
            var data = image.LockBits(new Drawing.Rectangle(0, 0, columns, rows), Imaging.ImageLockMode.ReadOnly, Imaging.PixelFormat.Format24bppRgb);
            try
            {
                var bytes = new byte[data.Stride * rows];
                Marshal.Copy(data.Scan0, bytes, 0, bytes.Length);
                var grey = new byte[columns * rows];
                for (int y = 0; y < rows; y++)
                    for (int x = 0; x < columns; x++)
                    {
                        int i = y * data.Stride + x * 3;
                        grey[y * columns + x] = (byte)((bytes[i] * 29 + bytes[i + 1] * 150 + bytes[i + 2] * 77) >> 8);
                    }
                return grey;
            }
            finally { image.UnlockBits(data); }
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

    /// Lines of text on screen with where they are, read by Windows' own text recognition (no AI
    /// model). For windows that show little through UI Automation: games, canvases, remote screens.
    public static async Task<List<(string Text, Rect Box)>> RecognizeText(Rect area)
    {
        var found = new List<(string, Rect)>();
        if (area.Width <= 4 || area.Height <= 4) return found;
        try
        {
            var engine = Windows.Media.Ocr.OcrEngine.TryCreateFromUserProfileLanguages();
            if (engine == null) return found;
            // Small print reads better a little enlarged, within what the engine accepts.
            var scale = Math.Min(2, Math.Min(2400 / area.Width, Windows.Media.Ocr.OcrEngine.MaxImageDimension / Math.Max(area.Width, area.Height)));
            using var image = Capture(area, (int)(area.Width * scale), (int)(area.Height * scale));
            using var stream = new MemoryStream();
            image.Save(stream, Imaging.ImageFormat.Bmp);
            stream.Position = 0;
            var decoder = await Windows.Graphics.Imaging.BitmapDecoder.CreateAsync(stream.AsRandomAccessStream());
            using var bitmap = await decoder.GetSoftwareBitmapAsync(Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8, Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied);
            var result = await engine.RecognizeAsync(bitmap);
            foreach (var line in result.Lines)
            {
                if (string.IsNullOrWhiteSpace(line.Text) || line.Words.Count == 0) continue;
                double left = line.Words.Min(w => w.BoundingRect.X), top = line.Words.Min(w => w.BoundingRect.Y);
                double right = line.Words.Max(w => w.BoundingRect.X + w.BoundingRect.Width), bottom = line.Words.Max(w => w.BoundingRect.Y + w.BoundingRect.Height);
                found.Add((line.Text, new Rect(area.X + left / scale, area.Y + top / scale, (right - left) / scale, (bottom - top) / scale)));
            }
        }
        catch (Exception e) { Log.Error("text recognition failed: " + e.Message); }
        return found;
    }
}
