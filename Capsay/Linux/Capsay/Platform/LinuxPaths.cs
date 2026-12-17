namespace Capsay;

static class LinuxPaths
{
    /// The person's Documents folder, by the desktop's own setting.
    public static string Documents
    {
        get
        {
            var r = Sh.Run("xdg-user-dir", "DOCUMENTS");
            var dir = r.Ok ? r.Out.Trim() : "";
            if (dir.Length == 0 || !Directory.Exists(dir)) dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Documents");
            Directory.CreateDirectory(dir);
            return dir;
        }
    }
}
