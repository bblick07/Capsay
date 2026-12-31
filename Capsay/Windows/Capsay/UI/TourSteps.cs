namespace Capsay;

/// What the guided tour says, shared by Windows and Linux.
static class TourSteps
{
    public sealed record Step(string Title, string Text, string[] Say, bool Practice = false);

    public static Step[] All =>
    [
        new("Welcome to Capsay", $"Capsay turns {Hotkeys.Name} into a voice key. It lives in the system tray.{(Settings.Shared.TalkKey == TalkKey.CapsLock ? " A quick tap on it still works as usual." : "")} The first time, give the models a few minutes to download; Settings shows progress.", []),
        new("Type with your voice", $"Click in the box below, hold {Hotkeys.Name}, talk, and let go. Corrections and \"um\"s are cleaned up.", ["Let's meet at three, actually make it four."], true),
        new("Fix and reuse", "Say \"scratch that\" right after dictating to remove it. In Settings you can save snippets, then say a snippet's name to type it.", ["Scratch that", "my email"], true),
        new("Ask AI", $"Press Shift + {Hotkeys.Name} to open the chat, then hold {Hotkeys.Name} to talk. Ask anything, or ask about what's on your screen. Esc closes it.", ["Why is the sky blue?", "Summarize this page."]),
        new("Voice commands", "In the chat, tell your computer what to do. This needs PC Control, which you can switch on in the tray menu.", ["Open the browser", "Volume down", "Set a timer for ten minutes", "Play a cooking video"]),
        new("Screen tasks", "Capsay can work through a website or app step by step. Press Esc twice to stop. It asks before sending, buying or deleting, so you can answer \"yes\" or \"no\" out loud. It can make mistakes, so watch it.", ["Go to Wikipedia and look up the Eiffel Tower."]),
        new("Hands-free and wake word", $"Tap {Hotkeys.Name} twice to type hands-free: just talk, and tap it twice again to stop. For the AI, press Ctrl + Shift + {Hotkeys.Name} to keep listening without holding a key. Or turn on \"Listen for Hey Jarvis\" in the tray menu and just say the name before each request.", ["Jarvis, what time is it?"]),
        new("You're ready", "Open this tour again any time from the tray menu (Show Tour). Settings lets you change models, voice, vocabulary and more. By default, the speech and AI models run on your computer.", []),
    ];
}
