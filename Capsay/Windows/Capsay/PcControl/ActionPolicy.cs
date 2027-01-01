using System.Text.RegularExpressions;

namespace Capsay;

/// What is on screen at the moment a step is about to run.
sealed record ActionContext
{
    public string Process { get; init; } = "";       // executable name, lowercase, without .exe
    public string AppName { get; init; } = "";
    public bool IsBrowser { get; init; }               // Chromium, Firefox or Electron content
    public string? FocusedRole { get; init; }          // UI Automation control type of the focused element, if known
    public bool FocusedIsSearch { get; init; }         // the box calls itself a search
    public bool FocusedIsSecure { get; init; }         // password field
    public string ElementText { get; init; } = "";     // every label of the element about to be clicked
    public string? TaskGoal { get; init; }             // set while a task runs: the job the person asked for
    public bool KeepsFiles { get; init; }              // Performance: files are never deleted, not even after asking
}

/// Decides which steps run at once. Plain code on purpose: the language model has
/// no say in it, and it is checked against the app that is really in front when
/// the step runs, not the one the request mentioned.
static class ActionPolicy
{
    public abstract record Verdict
    {
        public sealed record Run : Verdict;
        public sealed record Confirm(string Question) : Verdict;
        public sealed record Refuse(string Why) : Verdict;
    }

    public static readonly HashSet<string> Terminals =
        ["windowsterminal", "wt", "cmd", "powershell", "pwsh", "conhost", "openconsole", "wezterm-gui", "alacritty", "mintty", "putty", "kitty", "hyper", "tabby", "warp", "wsl", "bash"];
    /// Editors with a built-in terminal, where Enter or a paste may run something.
    /// Notes and documents: a new line is only a new line, and what is in them is the person's.
    /// "64*" waits for its other half: clearing before "18/100=" threw the 64 away.
    public static bool IsOpenSum(string text) => text.TrimEnd() is { Length: > 0 } t && "+-*/(×÷−".Contains(t[^1]);

    /// A folder's or file's name in a list becomes a text box when it is clicked twice: typing there renames it.
    public static bool IsSomeonesName(string old, string mine, IEnumerable<string> parents, string goal) =>
        old.Length > 0 && old != mine && parents.Any(p => p is "tree" or "treeitem" or "list" or "listitem")
        && !Regex.IsMatch(goal, @"(?i)\b(?:renam\w*|names?|titles?|labels?|calls?|called)\b");

    public static readonly HashSet<string> Documents = ["notepad", "winword", "wordpad", "onenote", "gedit", "gnome-text-editor", "kate", "soffice.bin"];

    public enum Filling { Fresh, Replace, Append, Already, NeedsNew }
    /// What typing into a note or document does to the words already in it: only Capsay's own are ever replaced.
    public static Filling FillingFor(string text, string existing, string mine, string goal)
    {
        static string Bare(string s) => string.Concat(s.Where(char.IsLetterOrDigit)).ToLowerInvariant();
        string old = Bare(existing), fresh = Bare(text);
        if (old.Length == 0 && existing.Trim().Length == 0) return Filling.Fresh;
        if (fresh.Length > 0 && old.Contains(fresh)) return Filling.Already;
        if (old.Length > 0 && old == Bare(mine)) return fresh.Contains(old) ? Filling.Replace : Filling.Append;
        if (Regex.IsMatch(goal, @"(?i)\b(?:replace|rewrite|overwrite|start over|erase|clear)\b")) return Filling.Replace;
        return Regex.IsMatch(goal, @"(?i)\bnew\s+(?:\w+\s+)?(?:note|document|doc|page|file|letter|memo)\b") ? Filling.NeedsNew : Filling.Append;
    }

    public static readonly HashSet<string> Editors = ["code", "code - insiders", "cursor", "windsurf", "devenv", "idea64", "pycharm64", "webstorm64", "rider64", "clion64", "goland64", "zed", "sublime_text", "eclipse", "notepad++"];
    public static readonly HashSet<string> Messaging =
        ["outlook", "olk", "hxoutlook", "thunderbird", "slack", "discord", "whatsapp", "telegram", "signal", "teams", "ms-teams", "messenger", "zoom", "skype", "claude", "chatgpt", "phoneexperiencehost", "mail"];
    /// System prompts and Capsay itself are never operated.
    public static readonly HashSet<string> OffLimits = ["consent", "credentialuibroker", "logonui", "lockapp", "securityhealthsystray", "useraccountcontrolsettings", "capsay"];
    public static readonly HashSet<string> Sensitive =
        ["systemsettings", "control", "mmc", "regedit", "taskmgr", "1password", "bitwarden", "keepass", "keepassxc", "dashlane", "lastpass", "diskmgmt", "secpol", "gpedit", "windowssecurity", "securityhealthhost"];

    static readonly string[] RiskyWords =
    [
        "send", "delete", "remove", "discard", "trash", "erase", "clear", "reset", "uninstall", "quit", "kill", "buy", "purchase", "pay",
        "payment", "order", "checkout", "check out", "bid", "donate", "transfer", "withdraw", "deposit", "confirm", "approve", "authorize",
        "allow", "grant", "accept", "agree", "post", "publish", "tweet", "reply", "forward", "share", "invite", "sign out", "log out",
        "logout", "shut down", "restart", "empty", "unsubscribe", "deactivate", "revoke", "merge", "deploy", "run", "execute", "install",
        "call", "place order", "don't save", "overwrite", "replace", "yes", "format",
    ];

    /// Everyday shortcuts. Anything not listed asks first.
    static readonly HashSet<string> SafeShortcuts = Build();

    static HashSet<string> Build()
    {
        var s = new HashSet<string>
        {
            "escape", "tab", "shift+tab", "space", "up", "down", "left", "right", "pageup", "pagedown", "home", "end", "f5", "f11",
            "alt+tab", "alt+shift+tab", "ctrl+tab", "ctrl+shift+tab", "ctrl+shift+t", "ctrl+shift+n", "ctrl+shift+z", "ctrl+y",
            "ctrl+=", "ctrl+-", "ctrl+0", "alt+left", "alt+right", "ctrl+home", "ctrl+end", "ctrl+pageup", "ctrl+pagedown",
            "ctrl+shift+=", "win+left", "win+right", "win+up", "win+down", "win+d", "ctrl+win+left", "ctrl+win+right",
        };
        foreach (var key in "twlrnfgcazsmhbiu123456789") s.Add($"ctrl+{key}");
        // Not harmless everywhere: Ctrl-D bookmarks or deletes, Ctrl-K clears, Ctrl-O opens, Ctrl-X cuts, Ctrl-P prints.
        foreach (var key in "dkoxp") s.Remove($"ctrl+{key}");
        return s;
    }

    static bool IsSensitive(string process) => Sensitive.Contains(process);

#if LINUX
    public const string KeepsFiles = "I don't delete files, so I left them alone. You can do that in your file manager.";
#else
    public const string KeepsFiles = "I don't delete files, so I left them alone. You can do that in File Explorer.";
#endif
    static readonly HashSet<string> FileApps = ["explorer", "photos", "microsoft.photos", "nautilus", "org.gnome.nautilus", "dolphin", "thunar", "nemo", "pcmanfm", "pcmanfm-qt", "caja"];
    public static readonly HashSet<string> Calculators = ["calculatorapp", "calculator", "calc", "gnome-calculator", "kcalc", "mate-calc", "galculator", "qalculate-gtk"];

    /// A request to delete files, whatever the model makes of it. Questions about deleting aren't one.
    public static bool AsksToDeleteFiles(string text) =>
        !Regex.IsMatch(text, @"(?i)^\W*(?:how|why|what|when|where|who|did|does|is|are|should)\b")
        && Regex.IsMatch(text, @"(?i)\b(?:delete|erase|trash|wipe|shred|remove|get rid of|clear out|empty|throw (?:away|out))\b.{0,60}\b(?:files?|folders?|downloads|desktop|documents|trash|recycle bin|disk|(?:hard )?drive|screenshots?|pdfs?|photos?|pictures|pc|computer|laptop)\b(?! (?:tab|window|link|column|row|button))");

    /// Every way a step could delete a file: the key, a button or menu item, or a typed command.
    static bool DeletesFiles(PcAction action, ActionContext c)
    {
        var files = FileApps.Contains(c.Process);
        return action switch
        {
            PcAction.Press p => files && (p.Shortcut.Key == "delete" || p.Shortcut.Canonical == "ctrl+d") && !IsTextRole(c.FocusedRole),
            PcAction.Click click => files && Regex.IsMatch(click.Label + " " + c.ElementText, @"(?i)\b(?:delete|trash|bin|erase|empty)\b"),
            PcAction.TypeText t => (Terminals.Contains(c.Process) || Editors.Contains(c.Process))
                && Regex.IsMatch(t.Text, @"(?i)(?:^|[\s;&|(])(?:rm|rmdir|rd|del|erase|unlink|shred|trash|dd|format|remove-item|ri)\s|-delete\b|\bdelete\b.*\b(?:file|folder|item)"),
            _ => false,
        };
    }

    public static Verdict Decide(PcAction action, ActionContext c)
    {
        if (c.KeepsFiles && DeletesFiles(action, c)) return new Verdict.Refuse(KeepsFiles);
        switch (action)
        {
            case PcAction.OpenApp or PcAction.Browse:
                return new Verdict.Run();
            case PcAction.Message m:
                return m.Text.Length == 0 ? new Verdict.Run() : new Verdict.Confirm($"Text {m.To}: \"{Text.Brief(m.Text)}\"");
            case PcAction.System { Command: SystemCommand.Quit q }:
                return new Verdict.Confirm($"Quit {q.App}?");
            case PcAction.System:
                return new Verdict.Run();

            case PcAction.Click click:
            {
                if (OffLimits.Contains(c.Process)) return new Verdict.Refuse("I don't operate system prompts.");
                var shown = c.ElementText.Length == 0 ? click.Label : c.ElementText;
                if (IsSensitive(c.Process)) return new Verdict.Confirm($"Click \"{Text.Brief(shown)}\" in {c.AppName}?");
                // "Get" downloads an app, and is a purchase even when it's free.
                if (Stores.Contains(c.Process) && GetsApp(shown)) return new Verdict.Confirm($"Click \"{Text.Brief(shown)}\" in {c.AppName}? This gets an app.");
                // During a task, only clicks that spend money, delete, send or sign out ask, judged by the
                // button's own name. Hidden descriptions ("Order groceries" on a search box) don't count.
                if (c.TaskGoal is { } goal)
                    return NeedsAskingInTask(click.Label, goal) ? new Verdict.Confirm($"Click \"{Text.Brief(click.Label)}\" in {c.AppName}?") : new Verdict.Run();
                if (IsRisky(click.Label) || IsRisky(c.ElementText)) return new Verdict.Confirm($"Click \"{Text.Brief(shown)}\" in {c.AppName}?");
                return new Verdict.Run();
            }

            case PcAction.TypeText t:
                if (OffLimits.Contains(c.Process)) return new Verdict.Refuse("I don't type into system prompts.");
                if (c.FocusedIsSecure) return new Verdict.Refuse("I don't type into password fields.");
                if (Terminals.Contains(c.Process) || IsSensitive(c.Process)) return new Verdict.Confirm($"Type \"{Text.Brief(t.Text)}\" in {c.AppName}?");
                // In a note or a document a new line is only a new line.
                if (t.Text.Contains('\n') && !(c.Process is "notepad" or "winword" or "wordpad" or "gedit" or "gnome-text-editor" or "kate" or "soffice.bin" && IsTextRole(c.FocusedRole))) return new Verdict.Confirm($"Type several lines in {c.AppName}?");
                // With no text field focused, letters are shortcuts on many pages (# deletes mail in Gmail).
                if (c.IsBrowser && !IsTextRole(c.FocusedRole)) return new Verdict.Confirm($"No text field is selected. Type \"{Text.Brief(t.Text)}\" anyway?");
                return new Verdict.Run();

            case PcAction.Press p:
            {
                if (OffLimits.Contains(c.Process)) return new Verdict.Refuse("I don't operate system prompts.");
                var ask = new Verdict.Confirm($"Press {p.Shortcut.Label} in {c.AppName}?");
                var name = p.Shortcut.Canonical;
                if (name == "escape") return new Verdict.Run();
                if (Terminals.Contains(c.Process)) return name is "ctrl+shift+t" or "ctrl+shift+n" or "alt+tab" or "ctrl+shift+c" ? new Verdict.Run() : ask;
                if (IsSensitive(c.Process)) return name == "alt+tab" ? new Verdict.Run() : ask;
                if (name == "enter")
                {
                    if (c.KeepsFiles && Calculators.Contains(c.Process)) return new Verdict.Run(); // equals, and nothing else
                    if (ActionEngine.SturdyNow && Documents.Contains(c.Process) && IsTextRole(c.FocusedRole) && !c.FocusedIsSecure) return new Verdict.Run(); // only a new line
                    if (c.FocusedIsSecure || Editors.Contains(c.Process) || Messaging.Contains(c.Process)) return ask;
                    // In web text areas Enter usually sends (chat, mail, comments); in single-line fields it searches.
                    if (c.IsBrowser && c.FocusedIsSearch && IsTextRole(c.FocusedRole)) return new Verdict.Run();
                    if (c.IsBrowser) return c.FocusedRole is "edit" or "combo box" ? new Verdict.Run() : ask;
                    return IsTextRole(c.FocusedRole) ? new Verdict.Run() : ask; // otherwise it may press a dialog's default button
                }
                if (name == "space") return IsTextRole(c.FocusedRole) || c.IsBrowser ? new Verdict.Run() : ask; // presses a focused button
                if (name == "ctrl+v") return Editors.Contains(c.Process) || c.FocusedIsSecure ? ask : new Verdict.Run();
                if (name == "alt+f4") return new Verdict.Confirm($"Close {c.AppName}?");
                return SafeShortcuts.Contains(name) ? new Verdict.Run() : ask;
            }
        }
        return new Verdict.Refuse("I can't do that.");
    }

    static readonly HashSet<string> Stores = ["winstore.app", "microsoft.windowsstore", "snap-store", "gnome-software", "plasma-discover"];

    /// The store's own buttons: "Get", "$4.99", "Update all". An app called "Get Fit" has more words in it.
    public static bool GetsApp(string label) =>
        Regex.IsMatch(label, @"(?i)^\W*(?:(?:get|install|redownload|re-download|download|buy|update|update all|subscribe)\b\s*(?:$|[,|(])|[$€£¥]\s?\d|\d+[.,]\d\d\s?[$€£¥])");

    public static bool NeedsAskingInTask(string label, string goal)
    {
        static bool Has(string text, IEnumerable<string> words)
        {
            var cleaned = new string(text.ToLowerInvariant().Select(ch => char.IsLetterOrDigit(ch) ? ch : ' ').ToArray());
            var padded = " " + string.Join(' ', cleaned.Split(' ', StringSplitOptions.RemoveEmptyEntries)) + " ";
            return words.Any(w => padded.Contains($" {w} "));
        }
        string[] money = ["buy", "buy now", "purchase", "pay", "pay now", "payment", "checkout", "check out", "proceed to checkout", "place order",
            "place your order", "complete order", "submit order", "donate", "transfer", "withdraw", "deposit", "bid", "subscribe and pay"];
        string[] lasting = ["delete", "erase", "trash", "uninstall", "discard", "empty trash", "empty recycle bin", "sign out", "log out", "logout", "deactivate", "revoke"];
        string[] sending = ["send", "post", "publish", "tweet", "reply", "forward", "share", "invite"];
        if (Has(label, money) || Has(label, lasting)) return true;
        // "Stars Share Their Favorite Moments From the Set" is a headline, not a Share button.
        if (!Has(label, ["send"]) && !label.Contains('$') && label.Split(' ', StringSplitOptions.RemoveEmptyEntries).Length > 6) return false;
        if (Has(label, sending)) return !Has(goal, [.. sending, "text", "message", "email", "tell"]);
        if (label.Contains('$') && Has(label, ["order", "pay", "buy"])) return true;
        return false;
    }

    public static bool IsTextRole(string? role) => role is "edit" or "document" or "combo box";

    public static bool IsRisky(string text)
    {
        var lower = text.ToLowerInvariant().Replace("’", "'");
        if (lower.Any(ch => "$€£¥".Contains(ch))) return true;
        var cleaned = new string(lower.Select(ch => char.IsLetterOrDigit(ch) || ch == '\'' ? ch : ' ').ToArray());
        var padded = " " + string.Join(' ', cleaned.Split(' ', StringSplitOptions.RemoveEmptyEntries)) + " ";
        return RiskyWords.Any(w => padded.Contains($" {w} "));
    }
}
