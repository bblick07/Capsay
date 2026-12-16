using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Capsay;

/// Where Capsay keeps its files: %APPDATA%\Capsay for settings and memory, %LOCALAPPDATA%\Capsay for models.
static class Paths
{
    public static readonly string Roaming = Ensure(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Capsay"));
    public static readonly string Local = Ensure(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Capsay"));
    public static readonly string DefaultModels = Ensure(Path.Combine(Local, "Models"));

    /// The folder picked in Settings, else %LOCALAPPDATA%\Capsay\Models.
    public static string Models
    {
        get
        {
            var chosen = CustomModels.Clean(Settings.Shared.ModelsFolder);
            if (chosen.Length == 0) return DefaultModels;
            try { return Ensure(chosen); }
            catch (Exception e) { Log.Error("models folder unusable, using the default: " + e.Message); return DefaultModels; }
        }
    }
    public static string AppDir => AppContext.BaseDirectory;

    static string Ensure(string path) { Directory.CreateDirectory(path); return path; }
}

/// A small rolling log in %LOCALAPPDATA%\Capsay\capsay.log. Never holds what was said.
static class Log
{
    static readonly object Gate = new();
    static readonly string File = Path.Combine(Paths.Local, "capsay.log");

    public static void Info(string message) => Write("info", message);
    public static void Error(string message) => Write("error", message);

    static void Write(string level, string message)
    {
        Debug.WriteLine($"[{level}] {message}");
        try
        {
            lock (Gate)
            {
                var info = new FileInfo(File);
                if (info.Exists && info.Length > 2_000_000) info.Delete();
                System.IO.File.AppendAllText(File, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} [{level}] {message}{Environment.NewLine}");
            }
        }
        catch { }
    }
}

static class Text
{
    /// Lowercase words only: punctuation never matters to someone speaking.
    public static string Normalize(string text)
    {
        var lower = text.ToLowerInvariant().Replace("’", "'").Replace("'", "");
        var sb = new StringBuilder(lower.Length);
        foreach (var c in lower) sb.Append(char.IsLetterOrDigit(c) ? c : ' ');
        return string.Join(' ', sb.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries));
    }

    /// Letters and digits only, lowercased.
    public static string Key(string s)
    {
        var sb = new StringBuilder();
        foreach (var c in s.ToLowerInvariant()) if (char.IsLetterOrDigit(c)) sb.Append(c);
        return sb.ToString();
    }

    public static bool Has(string text, string pattern, RegexOptions options = RegexOptions.None) =>
        Regex.IsMatch(text, pattern, options);

    public static string Replace(string text, string pattern, string with, RegexOptions options = RegexOptions.None) =>
        Regex.Replace(text, pattern, with, options);

    /// Groups of a whole-string, case-insensitive match; null when it does not match.
    public static string[]? Match(string text, string pattern)
    {
        var m = Regex.Match(text, "^(?i:" + pattern + ")$");
        if (!m.Success) return null;
        return m.Groups.Cast<Group>().Select(g => g.Success ? g.Value : "").ToArray();
    }

    /// First capture group of a case-insensitive match anywhere; null when it does not match.
    public static string? Capture(string text, string pattern)
    {
        var m = Regex.Match(text, pattern, RegexOptions.IgnoreCase);
        return m.Success && m.Groups.Count > 1 && m.Groups[1].Success ? m.Groups[1].Value : null;
    }

    public static string Capital(string s) => s.Length == 0 ? s : char.ToUpper(s[0], CultureInfo.CurrentCulture) + s[1..];

    public static string Brief(string text)
    {
        var one = text.Replace("\n", " ");
        return one.Length > 60 ? one[..59] + "…" : one;
    }

    public static string Collapse(string s) => string.Join(' ', s.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    public static string TrimChars(string s, string chars) => s.Trim(chars.ToCharArray());
}

static class Format
{
    public static string Time(DateTime d) => d.ToString("t", CultureInfo.CurrentCulture);
    public static string LongDate(DateTime d) => d.ToString("dddd, MMMM d, yyyy", CultureInfo.CurrentCulture);
    public static string Day(DateTime d) => d.ToString("dddd, MMMM d", CultureInfo.CurrentCulture);
    public static string ShortDay(DateTime d) => d.ToString("dddd, MMM d", CultureInfo.CurrentCulture);
}

/// A user-facing failure: its message is what Capsay says.
class SayException(string message) : Exception(message);
