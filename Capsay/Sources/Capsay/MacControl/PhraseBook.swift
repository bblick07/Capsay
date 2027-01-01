import Foundation

/// Everyday wordings, matched as the whole sentence, so nothing here is a guess.
/// Anything not listed goes on to the other rules and the model as before.
enum PhraseBook {
    static func match(_ utterance: String) -> MacAction? { table[tidy(utterance)] }

    /// "Fix the grammar", "make that shorter": asks to change text, by these words. The model, left to
    /// choose, said it had done it without touching anything.
    static func isEdit(_ utterance: String) -> Bool {
        let text = tidy(utterance)
        return edits.contains { text.range(of: $0, options: .regularExpression) != nil }
    }
    private static let edits = [
        #"^(?:turn|change|convert|make|put|format) (?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))? (?:(?:in)?to |as )?(?:an? )?(?:bullet(?:ed)?(?: points?| list)?|(?:numbered )?list|table|poem|haiku|email|question|paragraph|full sentences?|all caps|uppercase|lowercase|title case)$"#,
        #"^(?:fix|correct|check) (?:(?:the|my) )?(?:grammar|spelling|punctuation|typos)(?: (?:(?:in|of|on) )?(?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed)))?$"#,
        #"^(?:proofread|rewrite|reword|rephrase|fix|correct) (?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed))$"#,
        #"^(?:make|rewrite|reword|rephrase) (?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed)) (?:(?:to )?(?:sound|be) )?(?:(?:more|less|a bit|a little) )*(?:professional|formal|casual|friendly|friendlier|polite|politer|concise|clear|clearer|shorter|longer|simpler|confident|natural)$"#,
        #"^translate (?:(?:this|that|it)(?: (?:text|sentence|paragraph|email|message|selection))?|(?:the|my) (?:selected text|selection|text|sentence|paragraph|email|message)|what i(?: just)? (?:wrote|typed)) (?:in)?to [a-z]+$"#,
    ]

    /// Without the politeness around a request.
    static func tidy(_ utterance: String) -> String {
        var s = utterance.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^(?:(?:ok|okay|now|please|hey|um|uh|and|so|can you|could you|would you|will you|go ahead and|i want you to|i need you to)[, ]+)+"#, with: "", options: .regularExpression)
        return s.replacingOccurrences(of: #"(?:[, ]+(?:please|for me|real quick|right now|thanks|thank you))+$"#, with: "", options: .regularExpression)
    }

    private static let table: [String: MacAction] = {
        var table: [String: MacAction] = [:]
        func add(_ action: MacAction, _ phrases: [String]) { for p in phrases { table[p] = action } }
        func keys(_ k: [String], _ phrases: [String]) { if let s = Shortcut(k) { add(.shortcut(s), phrases) } }
        keys(["cmd", "w"], ["close it out", "close this out", "close that out"])
        keys(["cmd", "shift", "t"], ["bring back the tab i just closed", "bring back that tab", "bring the tab back", "reopen the closed tab", "undo close tab"])
        keys(["cmd", "["], ["take me back", "previous page", "go to the previous page", "back a page", "go back one"])
        keys(["cmd", "r"], ["reload", "refresh this page", "reload this page", "refresh this", "refresh the tab"])
        keys(["pagedown"], ["scroll down a bit", "scroll down a little", "scroll down more", "scroll down some", "page down", "go down the page"])
        keys(["pageup"], ["scroll up a bit", "scroll up a little", "scroll up more", "scroll up some", "page up", "go up the page"])
        keys(["cmd", "up"], ["scroll to the top", "go to the top", "scroll all the way up", "back to the top"])
        keys(["cmd", "down"], ["scroll to the bottom", "go to the end", "scroll to the end", "go to the bottom", "scroll all the way down"])
        keys(["cmd", "="], ["zoom in", "make the text bigger", "make it bigger", "make this bigger"])
        keys(["cmd", "-"], ["zoom out", "make the text smaller", "make it smaller", "make this smaller"])
        keys(["ctrl", "cmd", "f"], ["full screen", "fullscreen", "make this full screen", "go full screen", "enter full screen", "exit full screen", "leave full screen", "get out of full screen"])
        keys(["cmd", "m"], ["minimize", "minimize this", "minimize the window", "minimize this window"])
        keys(["cmd", "tab"], ["switch apps", "switch app", "switch windows"])
        keys(["ctrl", "tab"], ["go to the next tab", "switch to the next tab", "the next tab"])
        keys(["ctrl", "shift", "tab"], ["previous tab", "go to the previous tab", "switch to the previous tab", "last tab over"])
        keys(["cmd", "v"], ["paste that here", "paste here", "paste it here", "paste that"])
        keys(["cmd", "shift", "z"], ["redo", "redo that"])
        for folder in ["Downloads", "Documents", "Pictures"] { add(.openApp(folder), ["show me my", "show my", "open my", "show me the", "open up my"].flatMap { ["\($0) \(folder.lowercased())", "\($0) \(folder.lowercased()) folder"] }) }
        add(.system(.pause), ["stop", "stop it", "stop playing"])
        keys(["ctrl", "right"], ["next desktop", "switch desktops", "switch to my other desktop", "go to my other desktop", "go to the next desktop"])
        keys(["ctrl", "left"], ["previous desktop", "go to the previous desktop"])
        add(.openApp("Desktop"), ["show my desktop", "show the desktop", "show me my desktop", "go to my desktop"])
        keys(["right"], ["next slide", "go to the next slide", "next photo", "next picture", "next image"])
        keys(["left"], ["previous slide", "go back a slide", "last slide", "go to the previous slide", "previous photo", "previous picture", "previous image"])
        for (key, word) in [("b", "bold"), ("i", "italic"), ("u", "underlined")] {
            keys(["cmd", key], ["this", "that", "it", "the text"].map { "make \($0) \(word)" } + ["this", "that", "it"].map { (word == "underlined" ? "underline" : word == "italic" ? "italicize" : word) + " \($0)" })
        }
        keys(["cmd", "p"], ["print this", "print this page", "print", "save this as a pdf", "save this page as a pdf", "save as pdf", "save it as a pdf"])
        keys(["cmd", "f"], ["find on this page", "search this page", "find on page"])
        keys(["escape"], ["hit escape", "escape"])
        keys(["cmd", "h"], ["hide this app", "hide this window"])
        keys(["ctrl", "cmd", "q"], ["lock my computer", "lock the screen", "lock my mac", "lock the computer"])
        keys(["cmd", "shift", "3"], ["take a screenshot", "screenshot this", "take a screen shot", "screenshot"])
        add(.system(.volumeStep(12)), ["louder", "make it louder", "turn the volume up a little", "turn it up a little", "turn it up a bit"])
        add(.system(.volumeStep(-12)), ["quieter", "make it quieter", "turn the volume down a little", "turn it down a little", "turn it down a bit"])
        add(.system(.mute(true)), ["mute the volume", "mute it", "mute the video", "mute this", "mute this tab", "mute the tab"])
        add(.system(.pause), ["pause this", "pause it please", "stop the music", "pause the song", "stop the song"])
        add(.system(.play), ["play", "unpause this", "resume the song"])
        add(.system(.next), ["go to the next song", "play the next song", "next one"])
        add(.system(.previous), ["last song", "play the previous song", "go to the previous song", "play the last song", "go back a song"])
        add(.system(.darkMode(false)), ["turn dark mode off", "disable dark mode"])
        add(.system(.tileLeft), ["put this on the left side", "move this window to the left", "move this to the left", "snap this left"])
        add(.system(.tileRight), ["put this on the right side", "move this window to the right", "move this to the right", "snap this right"])
        add(.click("Skip"), ["skip ad", "skip the ad", "skip this ad"])
        add(.click("like this video"), ["like this video", "like the video"])
        add(.click("Subscribe"), ["subscribe to this channel", "subscribe to this"])
        return table
    }()
}
