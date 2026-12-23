namespace Capsay;

/// The key held to talk. With Shift it opens Ask AI; with Ctrl + Shift it is hands-free.
public enum TalkKey { CapsLock, RightCtrl, RightAlt, F8, F9 }

/// The key tapped twice, with Ask AI open, to switch hands-free.
public enum TapKey { Ctrl, Alt, Shift, Off }

static class Hotkeys
{
    public static string Title(TalkKey key) => key switch
    {
        TalkKey.RightCtrl => "Right Ctrl",
        TalkKey.RightAlt => "Right Alt",
        TalkKey.CapsLock => "Caps Lock",
        _ => key.ToString(),
    };

    /// The talk key's name, for hints and help text.
    public static string Name => Title(Settings.Shared.TalkKey);

    /// Windows virtual-key number of the talk key.
    public static int TalkVk => Settings.Shared.TalkKey switch
    {
        TalkKey.RightCtrl => 0xA3,
        TalkKey.RightAlt => 0xA5,
        TalkKey.F8 => 0x77,
        TalkKey.F9 => 0x78,
        _ => 0x14,
    };

    /// Whether this virtual key is the one tapped twice (either side).
    public static bool IsTap(int vk) => Settings.Shared.TapKey switch
    {
        TapKey.Ctrl => vk is 0x11 or 0xA2 or 0xA3,
        TapKey.Alt => vk is 0x12 or 0xA4 or 0xA5,
        TapKey.Shift => vk is 0x10 or 0xA0 or 0xA1,
        _ => false,
    };
}
