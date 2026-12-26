using System.Security.Cryptography;
using System.Text;

namespace Capsay;

/// The AI server's API key, never in settings.json. It is kept under the server's host, so a key
/// entered for one server is never sent to another.
static class ServerKey
{
    /// False when this system can't encrypt it and the user hasn't agreed to store it readable.
    public static bool Set(string key, string host, bool allowPlain = false)
    {
        key = key.Trim();
#if LINUX
        string[] id = ["service", "capsay", "host", host];
        var file = FileFor(host);
        File.Delete(file);
        if (key.Length == 0) { if (Sh.Has("secret-tool")) Sh.Run("secret-tool", ["clear", .. id]); Session.Remove(host); return true; }
        if (Sh.Has("secret-tool") && Sh.Run("secret-tool", ["store", "--label=Capsay AI server key", .. id], 30000, key).Ok) return true;
        Session[host] = key; // used until Capsay quits, unless stored below
        if (!allowPlain) return false;
        File.WriteAllText(file, "");
        File.SetUnixFileMode(file, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        File.WriteAllText(file, key);
        return true;
#else
        var file = FileFor(host);
        if (key.Length == 0) File.Delete(file);
        else File.WriteAllBytes(file, ProtectedData.Protect(Encoding.UTF8.GetBytes(key), null, DataProtectionScope.CurrentUser));
        return true;
#endif
    }

    public static string Get(string host)
    {
        try
        {
#if LINUX
            if (Session.TryGetValue(host, out var held)) return held;
            if (Sh.Has("secret-tool") && Sh.Run("secret-tool", "lookup", "service", "capsay", "host", host) is { Ok: true } found) return found.Out.Trim();
            return File.Exists(FileFor(host)) ? File.ReadAllText(FileFor(host)).Trim() : "";
#else
            return File.Exists(FileFor(host))
                ? Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(FileFor(host)), null, DataProtectionScope.CurrentUser)) : "";
#endif
        }
        catch (Exception e) { Log.Error("server key read failed: " + e.GetType().Name); return ""; }
    }

    static string FileFor(string host) => Path.Combine(Paths.Roaming, "serverkey-" + Convert.ToHexString(Encoding.UTF8.GetBytes(host)));

#if LINUX
    static readonly Dictionary<string, string> Session = [];
#endif

    /// Versions up to 5.0.1 kept the key in settings.json.
    public static void Migrate()
    {
        var old = Settings.Shared.ServerKey;
        if (old.Length == 0 || LocalServer.Base is not { } address) return;
        try { if (Set(old, LocalServer.Account(address))) Settings.Shared.ServerKey = ""; }
        catch (Exception e) { Log.Error("server key move failed: " + e.GetType().Name); }
    }
}
