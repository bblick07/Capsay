using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace Capsay;

/// Sends feedback to the developer's Google script, which emails it. Only when Send is pressed.
static class FeedbackSender
{
    const string Endpoint = "https://script.google.com/macros/s/AKfycbxlWE1be6jAc0Tbkswudmi8Hxr6Wsv14PSXs6AAH3NLIX4RpJ-kMwz4_aiqZu98YRri/exec";
    public const long MaxBytes = 15_000_000;
    public const int MaxFiles = 5;
    public static readonly string[] Extensions = ["png", "jpg", "jpeg", "gif", "webp", "heic", "mp4", "mov", "mkv", "webm"];

    public static bool Fits(IReadOnlyCollection<string> files) => files.Count <= MaxFiles && files.Sum(f => new FileInfo(f).Length) <= MaxBytes;

    public static async Task<bool> Send(string message, string email, IEnumerable<string> files, string platform)
    {
        try
        {
            var attached = files.Select(f =>
            {
                var ext = Path.GetExtension(f).TrimStart('.').ToLowerInvariant();
                var type = ext is "mp4" or "mov" or "mkv" or "webm" ? "video/" + (ext == "mov" ? "quicktime" : ext) : "image/" + (ext == "jpg" ? "jpeg" : ext);
                return new { name = Path.GetFileName(f), type, data = Convert.ToBase64String(File.ReadAllBytes(f)) };
            }).ToArray();
            var json = JsonSerializer.Serialize(new { message, email, platform, version = Updater.Current.ToString(), files = attached });
            using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(2) };
            using var reply = await http.PostAsync(Endpoint, new StringContent(json, Encoding.UTF8, "application/json"));
            return await reply.Content.ReadAsStringAsync() == "ok";
        }
        catch (Exception e)
        {
            Log.Info("feedback didn't send: " + e.Message);
            return false;
        }
    }
}
