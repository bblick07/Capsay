namespace Capsay;

enum RadioKind { WiFi, Bluetooth }

/// Battery, Wi-Fi, Bluetooth and brightness, through the tools every Linux desktop has.
static class LinuxDevices
{
    public static string Battery()
    {
        var bat = Directory.Exists("/sys/class/power_supply") ? Directory.GetDirectories("/sys/class/power_supply", "BAT*").FirstOrDefault() : null;
        if (bat == null) return "This computer has no battery.";
        string Read(string f) { try { return File.ReadAllText(Path.Combine(bat, f)).Trim(); } catch { return ""; } }
        var percent = Read("capacity");
        var status = Read("status");
        var left = "";
        var upower = Sh.Run("upower", "-i", "/org/freedesktop/UPower/devices/DisplayDevice");
        if (System.Text.RegularExpressions.Regex.Match(upower.Out, @"time to empty:\s+([\d.,]+ \w+)") is { Success: true } m) left = $", about {m.Groups[1].Value} left";
        return status switch
        {
            "Charging" => $"{percent}%, charging.",
            "Full" or "Not charging" => $"{percent}%, plugged in.",
            _ => $"{percent}%{(left.Length > 0 ? left : ", on battery")}.",
        };
    }

    public static Task SetRadio(bool wifi, bool on, string name)
    {
        var ok = wifi
            ? Sh.Run("nmcli", "radio", "wifi", on ? "on" : "off").Ok
            : Sh.Run("bluetoothctl", "power", on ? "on" : "off", "--timeout", "4").Ok || Sh.Run("rfkill", on ? "unblock" : "block", "bluetooth").Ok;
        if (!ok) throw new SayException($"Capsay couldn't change {name}.");
        return Task.CompletedTask;
    }

    /// Laptop screens; external monitors take brightness from their own buttons.
    public static string SetBrightness(int? value, int step)
    {
        if (Sh.Has("brightnessctl"))
        {
            var info = Sh.Run("brightnessctl", "-m").Out.Split(',');
            int current = info.Length > 3 && int.TryParse(info[3].TrimEnd('%'), out var c) ? c : 50;
            var target = Math.Clamp(value ?? current + step, 1, 100);
            if (Sh.Run("brightnessctl", "set", $"{target}%").Ok) return $"Brightness {target}%";
        }
        // GNOME's own setting, when brightnessctl isn't there or isn't allowed.
        var now = Sh.Run("gdbus", "call", "--session", "--dest", "org.gnome.SettingsDaemon.Power", "--object-path", "/org/gnome/SettingsDaemon/Power",
            "--method", "org.freedesktop.DBus.Properties.Get", "org.gnome.SettingsDaemon.Power.Screen", "Brightness");
        if (now.Ok && System.Text.RegularExpressions.Regex.Match(now.Out, @"(\d+)") is { Success: true } m)
        {
            var target = Math.Clamp(value ?? int.Parse(m.Groups[1].Value) + step, 1, 100);
            if (Sh.Run("gdbus", "call", "--session", "--dest", "org.gnome.SettingsDaemon.Power", "--object-path", "/org/gnome/SettingsDaemon/Power",
                    "--method", "org.freedesktop.DBus.Properties.Set", "org.gnome.SettingsDaemon.Power.Screen", "Brightness", $"<int32 {target}>").Ok)
                return $"Brightness {target}%";
        }
        throw new SayException("This screen's brightness can't be set from Capsay. Use the keyboard's brightness keys.");
    }

    /// Shows a file in the file manager without opening it.
    public static void ShowInFolder(string path)
    {
        var uri = new Uri(path).AbsoluteUri;
        if (Sh.Run("gdbus", "call", "--session", "--dest", "org.freedesktop.FileManager1", "--object-path", "/org/freedesktop/FileManager1",
                "--method", "org.freedesktop.FileManager1.ShowItems", $"['{uri.Replace("'", "%27")}']", "").Ok) return;
        Sh.Launch("xdg-open", Path.GetDirectoryName(path)!);
    }
}
