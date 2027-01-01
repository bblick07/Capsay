using System.Text.RegularExpressions;

namespace Capsay;

/// Everyday wordings, matched as the whole sentence, so nothing here is a guess.
/// Anything not listed goes on to the other rules and the model as before.
static class PhraseBook
{
    public static PcAction? Match(string utterance) => Table.GetValueOrDefault(Tidy(utterance));

    /// "Fix the grammar", "make that shorter": asks to change text, by these words. The model, left to
    /// choose, said it had done it without touching anything.
    public static bool IsEdit(string utterance) { var text = Tidy(utterance); return Edits.Any(p => Regex.IsMatch(text, p)); }
    static readonly string[] Edits =
    [
        @"^(?:fix|correct|check) (?:(?:the|my) )?(?:grammar|spelling|punctuation|typos)(?: (?:(?:in|of|on) )?(?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed)))?$",
        @"^(?:proofread|rewrite|reword|rephrase|fix|correct) (?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed))$",
        @"^(?:make|rewrite|reword|rephrase) (?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed)) (?:(?:to )?(?:sound|be) )?(?:(?:more|less|a bit|a little) )*(?:professional|formal|casual|friendly|friendlier|polite|politer|concise|clear|clearer|shorter|longer|simpler|confident|natural)$",
        @"^translate (?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed)) (?:in)?to [a-z]+$",
        @"^(?:turn|change|convert|make|put|format) (?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))? (?:(?:in)?to |as )?(?:an? )?(?:bullet(?:ed)?(?: points?| list)?|(?:numbered )?list|table|poem|haiku|email|question|paragraph|full sentences?|all caps|uppercase|lowercase|title case)$",
    ];

    /// Without the politeness around a request.
    public static string Tidy(string utterance)
    {
        var s = utterance.ToLowerInvariant().Replace("’", "'").Trim();
        s = Regex.Replace(s, @"[.!?]+$", "");
        s = Regex.Replace(s, @"^(?:(?:ok|okay|now|please|hey|um|uh|and|so|can you|could you|would you|will you|go ahead and|i want you to|i need you to)[, ]+)+", "");
        return Regex.Replace(s, @"(?:[, ]+(?:please|for me|real quick|right now|thanks|thank you))+$", "");
    }

    static readonly Dictionary<string, PcAction> Table = Build();

    static Dictionary<string, PcAction> Build()
    {
        var table = new Dictionary<string, PcAction>();
        void Add(PcAction action, params string[] phrases) { foreach (var p in phrases) table[p] = action; }
        void Keys(string[] k, params string[] phrases) { if (Shortcut.Parse(k) is { } s) Add(new PcAction.Press(s), phrases); }
        Keys(["ctrl", "w"], "close it out", "close this out", "close that out");
        Keys(["ctrl", "shift", "t"], "bring back the tab i just closed", "bring back that tab", "bring the tab back", "reopen the closed tab", "undo close tab");
        Keys(["alt", "left"], "take me back", "previous page", "go to the previous page", "back a page", "go back one");
        Keys(["ctrl", "r"], "reload", "refresh this page", "reload this page", "refresh this", "refresh the tab");
        Keys(["pagedown"], "scroll down a bit", "scroll down a little", "scroll down more", "scroll down some", "page down", "go down the page");
        Keys(["pageup"], "scroll up a bit", "scroll up a little", "scroll up more", "scroll up some", "page up", "go up the page");
        Keys(["ctrl", "home"], "scroll to the top", "go to the top", "scroll all the way up", "back to the top");
        Keys(["ctrl", "end"], "scroll to the bottom", "go to the end", "scroll to the end", "go to the bottom", "scroll all the way down");
        Keys(["ctrl", "="], "zoom in", "make the text bigger", "make it bigger", "make this bigger");
        Keys(["ctrl", "-"], "zoom out", "make the text smaller", "make it smaller", "make this smaller");
        Keys(["f11"], "full screen", "fullscreen", "make this full screen", "go full screen", "enter full screen", "exit full screen", "leave full screen", "get out of full screen");
        Keys(["win", "down"], "minimize", "minimize this", "minimize the window", "minimize this window");
        Keys(["alt", "tab"], "switch apps", "switch app", "switch windows");
        Keys(["ctrl", "tab"], "go to the next tab", "switch to the next tab", "the next tab");
        Keys(["ctrl", "shift", "tab"], "previous tab", "go to the previous tab", "switch to the previous tab", "last tab over");
        Keys(["ctrl", "v"], "paste that here", "paste here", "paste it here", "paste that");
        Keys(["ctrl", "y"], "redo", "redo that");
        Keys(["ctrl", "p"], "print this", "print this page", "print", "save this as a pdf", "save this page as a pdf", "save as pdf", "save it as a pdf");
        Keys(["ctrl", "f"], "find on this page", "search this page", "find on page");
        Keys(["escape"], "hit escape", "escape");
        foreach (var folder in new[] { "Downloads", "Documents", "Pictures" })
            Add(new PcAction.OpenApp(folder), new[] { "show me my", "show my", "open my", "show me the", "open up my" }.SelectMany(w => new[] { $"{w} {folder.ToLowerInvariant()}", $"{w} {folder.ToLowerInvariant()} folder" }).ToArray());
        Add(new PcAction.System(new SystemCommand.Pause()), "stop", "stop it", "stop playing");
        Keys(["ctrl", "win", "right"], "next desktop", "switch desktops", "switch to my other desktop", "go to my other desktop", "go to the next desktop");
        Keys(["ctrl", "win", "left"], "previous desktop", "go to the previous desktop");
        Keys(["win", "d"], "show my desktop", "show me my desktop", "go to my desktop");
        Keys(["right"], "next slide", "go to the next slide", "next photo", "next picture", "next image");
        Keys(["left"], "previous slide", "go back a slide", "last slide", "go to the previous slide", "previous photo", "previous picture", "previous image");
        foreach (var (key, word, verb) in new[] { ("b", "bold", "bold"), ("i", "italic", "italicize"), ("u", "underlined", "underline") })
        {
            Keys(["ctrl", key], new[] { "this", "that", "it", "the text" }.Select(w => $"make {w} {word}").ToArray());
            Keys(["ctrl", key], new[] { "this", "that", "it" }.Select(w => $"{verb} {w}").ToArray());
        }
        Keys(["win", "l"], "lock my computer", "lock the screen", "lock my pc", "lock the computer");
        Keys(["win", "shift", "s"], "take a screenshot", "screenshot this", "take a screen shot", "screenshot");
        Add(new PcAction.System(new SystemCommand.VolumeStep(12)), "louder", "make it louder", "turn the volume up a little", "turn it up a little", "turn it up a bit");
        Add(new PcAction.System(new SystemCommand.VolumeStep(-12)), "quieter", "make it quieter", "turn the volume down a little", "turn it down a little", "turn it down a bit");
        Add(new PcAction.System(new SystemCommand.Mute(true)), "mute the volume", "mute it", "mute the video", "mute this", "mute this tab", "mute the tab");
        Add(new PcAction.System(new SystemCommand.Pause()), "pause this", "pause it please", "stop the music", "pause the song", "stop the song");
        Add(new PcAction.System(new SystemCommand.Play()), "play", "unpause this", "resume the song");
        Add(new PcAction.System(new SystemCommand.Next()), "go to the next song", "play the next song", "next one");
        Add(new PcAction.System(new SystemCommand.Previous()), "last song", "play the previous song", "go to the previous song", "play the last song", "go back a song");
        Add(new PcAction.System(new SystemCommand.DarkMode(false)), "turn dark mode off", "disable dark mode");
        Add(new PcAction.System(new SystemCommand.TileLeft()), "put this on the left side", "move this window to the left", "move this to the left", "snap this left");
        Add(new PcAction.System(new SystemCommand.TileRight()), "put this on the right side", "move this window to the right", "move this to the right", "snap this right");
        Add(new PcAction.Click("Skip"), "skip ad", "skip the ad", "skip this ad");
        Add(new PcAction.Click("like this video"), "like this video", "like the video");
        Add(new PcAction.Click("Subscribe"), "subscribe to this channel", "subscribe to this");
        return table;
    }
}
