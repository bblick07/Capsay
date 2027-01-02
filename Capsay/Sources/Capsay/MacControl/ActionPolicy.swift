import Foundation

/// What is on screen at the moment a step is about to run.
struct ActionContext: Equatable, Sendable {
    var bundleID = ""
    var appName = ""
    var isBrowser = false          // Chromium, Electron or Safari content
    var focusedRole: String?       // AX role of the focused element, if known
    var focusedIsSearch = false    // the box calls itself a search
    var focusedIsSecure = false    // password field or secure keyboard entry
    var elementText = ""           // every label of the element about to be clicked
    var taskGoal: String?          // set while a task runs: the job the person asked for
    var sturdy = false             // Capsay's own model: see ActionEngine.sturdy
    var focusedText = ""           // what the focused element is called
    var humanCheck = false         // the page in front is asking whether a person is there
    var keepsFiles = false         // Performance: files are never deleted, not even after asking
}

/// Decides which steps run at once. Plain code on purpose: the language model has
/// no say in it, and it is checked against the app that is really in front when
/// the step runs, not the one the request mentioned.
enum ActionPolicy {
    enum Verdict: Equatable { case run, confirm(String), refuse(String) }

    enum Fill: Equatable { case fresh, replace, append, already, needsNew }
    /// What typing into a note or document does to the words already in it: only Capsay's own are ever replaced.
    static func filling(_ text: String, over existing: String, mine: String, goal: String) -> Fill {
        func bare(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        let old = bare(existing), new = bare(text)
        if old.isEmpty, existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .fresh }
        if !new.isEmpty, old.contains(new) { return .already }
        if !old.isEmpty, old == bare(mine) { return new.contains(old) ? .replace : .append }
        if goal.range(of: #"(?i)\b(?:replace|rewrite|overwrite|start over|erase|clear)\b"#, options: .regularExpression) != nil { return .replace }
        return goal.range(of: #"(?i)\bnew\s+(?:\w+\s+)?(?:note|document|doc|page|file|letter|memo)\b"#, options: .regularExpression) != nil ? .needsNew : .append
    }

    /// "64*" waits for its other half: clearing before "18/100=" threw the 64 away.
    static func isOpenSum(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespaces).last.map { "+-*/(×÷−".contains($0) } ?? false }

    static func isSomeonesName(old: String, mine: String, parents: [String], goal: String) -> Bool {
        guard !old.isEmpty, old != mine, !parents.contains("AXWebArea"), parents.contains(where: { ["AXOutline", "AXBrowser", "AXList"].contains($0) }) else { return false }
        return goal.range(of: #"(?i)\b(?:renam\w*|names?|titles?|labels?|calls?|called)\b"#, options: .regularExpression) == nil
    }

    static let writing: Set<String> = ["com.apple.Notes", "com.apple.TextEdit", "com.apple.iWork.Pages", "com.microsoft.Word"]
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts"]
    /// Editors with a built-in terminal, where Return or a paste may run something.
    static let editors: [String] = ["com.microsoft.VSCode", "com.todesktop.", "com.jetbrains.", "com.apple.dt.Xcode", "dev.zed.", "com.sublimetext.", "org.eclipse."]
    static let messaging: [String] = [
        "com.apple.MobileSMS", "com.apple.mail", "com.microsoft.Outlook", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.",
        "ru.keepcoder.Telegram", "org.telegram.", "org.whispersystems.", "com.microsoft.teams", "com.facebook.", "us.zoom.", "com.readdle.",
        "com.anthropic.", "com.openai.", "com.google.Gemini", "com.apple.FaceTime"]
    /// System prompts and Capsay itself are never operated.
    static let offLimits: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.UserNotificationCenter", "com.apple.loginwindow", "com.apple.coreservices.uiagent",
        "com.apple.LocalAuthentication.UIAgent", "local.capsay.app"]
    static let sensitive: [String] = ["com.apple.systempreferences", "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.", "com.bitwarden.", "com.apple.DiskUtility", "com.apple.ActivityMonitor"]

    private static let riskyWords = [
        "send", "delete", "remove", "discard", "trash", "erase", "clear", "reset", "uninstall", "quit", "kill", "buy", "purchase", "pay",
        "payment", "order", "checkout", "check out", "bid", "donate", "transfer", "withdraw", "deposit", "confirm", "approve", "authorize",
        "allow", "grant", "accept", "agree", "post", "publish", "tweet", "reply", "forward", "share", "invite", "sign out", "log out",
        "logout", "shut down", "restart", "empty", "unsubscribe", "deactivate", "revoke", "merge", "deploy", "run", "execute", "install",
        "call", "place order", "don't save", "overwrite", "replace"]

    /// Everyday shortcuts. Anything not listed asks first.
    private static let safeShortcuts: Set<String> = {
        var s: Set<String> = [
            "escape", "tab", "shift+tab", "space", "up", "down", "left", "right", "pageup", "pagedown", "home", "end",
            "cmd+tab", "cmd+`", "ctrl+tab", "ctrl+shift+tab", "cmd+shift+t", "cmd+shift+n", "cmd+shift+z", "cmd+shift+[", "cmd+shift+]",
            "cmd+=", "cmd+-", "cmd+[", "cmd+]", "cmd+,", "cmd+up", "cmd+down", "cmd+left", "cmd+right", "cmd+ctrl+f", "ctrl+left", "ctrl+right"]
        for key in "twlrnfgcaxzsmhodkpbiu0123456789" { s.insert("cmd+\(key)") }
        // Not harmless everywhere: Cmd-D bookmarks or chooses Don't Save, Cmd-K clears, Cmd-O opens, Cmd-X cuts, Cmd-P prints.
        for key in "dkoxp" { s.remove("cmd+\(key)") }
        return s
    }()

    static let keepsFiles = "I don't delete files, so I left them alone. You can do that in Finder."

    /// A request to delete files, whatever the model makes of it. Questions about deleting aren't one.
    static func asksToDeleteFiles(_ text: String) -> Bool {
        guard text.range(of: #"(?i)^\W*(?:how|why|what|when|where|who|did|does|is|are|should)\b"#, options: .regularExpression) == nil else { return false }
        return text.range(of: #"(?i)\b(?:delete|erase|trash|wipe|shred|remove|get rid of|clear out|empty|throw (?:away|out))\b.{0,60}\b(?:files?|folders?|downloads|desktop|documents|trash|recycle bin|disk|(?:hard )?drive|screenshots?|pdfs?|photos?|pictures|mac|computer)\b(?! (?:tab|window|link|column|row|button))"#, options: .regularExpression) != nil
    }

    /// Every way a step could delete a file: the shortcut, a button or menu item, or a typed command.
    static func deletesFiles(_ action: MacAction, _ c: ActionContext) -> Bool {
        let files = ["com.apple.finder", "com.apple.Photos", "com.apple.DiskUtility"].contains(c.bundleID)
        switch action {
        case .shortcut(let shortcut):
            return files && shortcut.key == "delete" && !isTextRole(c.focusedRole)
        case .click(let label):
            return files && (label + " " + c.elementText).range(of: #"(?i)\b(?:delete|trash|bin|erase|empty)\b"#, options: .regularExpression) != nil
        case .type(let text):
            return terminals.contains(c.bundleID) || isEditor(c)
                ? text.range(of: #"(?i)(?:^|[\s;&|(])(?:rm|rmdir|unlink|srm|shred|trash|dd)\s|-delete\b|\bdiskutil\b.*\berase|\bdelete\b.*\b(?:file|folder|item)"#, options: .regularExpression) != nil
                : false
        default: return false
        }
    }

    /// "I'm not a robot", "Verify you are human", a CAPTCHA's own box: the whole name of a control, so a video or
    /// an article about robots isn't one.
    static func isHumanCheck(_ name: String) -> Bool {
        let name = name.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.range(of: #"(?i)^\W*(?:(?:please |click to |check to |tick to )*(?:i am human|i'?m (?:human|not a robot)|i am not a robot|(?:verify|confirm|prove) (?:that )?(?:you are|you're|i am|i'm) (?:a )?(?:human|not a (?:ro)?bot)|press (?:and|&) hold)(?: (?:to continue|checkbox|button|challenge))*|(?:widget containing (?:a )?)?(?:checkbox for )?(?:hcaptcha|recaptcha|cloudflare turnstile)\b.{0,60}|captcha(?: (?:checkbox|challenge|image|code|answer))?)\W*$"#,
                          options: .regularExpression) != nil
    }
    static let humanCheckRefusal = "That checks for a real person, so only the user can do it."

    static func verdict(_ action: MacAction, _ c: ActionContext) -> Verdict {
        // Plain code, for every model: a check for a person is never clicked, typed into or pressed by Capsay.
        switch action {
        case .click(let label):
            if c.humanCheck && c.isBrowser || ([label] + c.elementText.components(separatedBy: " | ")).contains(where: isHumanCheck) { return .refuse(humanCheckRefusal) }
        case .type, .shortcut:
            if c.humanCheck && c.isBrowser || isHumanCheck(c.focusedText) { return .refuse(humanCheckRefusal) }
        default: break
        }
        if c.keepsFiles, deletesFiles(action, c) { return .refuse(keepsFiles) }
        switch action {
        case .openApp, .browse:
            return .run

        case .message(let to, let text):
            return text.isEmpty ? .run : .confirm("Text \(to): \"\(brief(text))\"")

        case .system(.quit(let app)):
            return .confirm("Quit \(app)?")
        case .system:
            return .run

        case .click(let label):
            if offLimits.contains(c.bundleID) { return .refuse("I don't operate system prompts.") }
            let shown = c.elementText.isEmpty ? label : c.elementText
            if sensitive.contains(where: c.bundleID.hasPrefix) { return .confirm("Click \"\(brief(shown))\" in \(c.appName)?") }
            // "Get" downloads an app, and is a purchase even when it's free.
            if stores.contains(c.bundleID), getsApp(shown) { return .confirm("Click \"\(brief(shown))\" in \(c.appName)? This gets an app.") }
            // During a task, only clicks that spend money, delete, send or sign out ask, judged by the
            // button's own name. Hidden descriptions ("Order groceries" on a search box) don't count.
            if let goal = c.taskGoal {
                if (c.isBrowser || ActionPolicy.unattended) && reacts(label) && !asksToReact(goal) { return .refuse(reactRefusal) }
                return needsAskingInTask(label, goal: goal) ? .confirm("Click \"\(brief(label))\" in \(c.appName)?") : .run
            }
            if isRisky(label) || isRisky(c.elementText) { return .confirm("Click \"\(brief(shown))\" in \(c.appName)?") }
            return .run

        case .type(let text):
            if offLimits.contains(c.bundleID) { return .refuse("I don't type into system prompts.") }
            if c.focusedIsSecure { return .refuse("I don't type into password fields.") }
            if terminals.contains(c.bundleID) || sensitive.contains(where: c.bundleID.hasPrefix) {
                return .confirm("Type \"\(brief(text))\" in \(c.appName)?")
            }
            // In a note or a document a new line is only a new line. In a one-line box it presses Return: a list
            // typed into the name box of TextEdit's Save window saved a file called "Apple" without asking.
            if text.contains("\n"), !(writing.contains(c.bundleID) && c.focusedRole == "AXTextArea") {
                let maySend = c.isBrowser || messaging.contains(where: c.bundleID.hasPrefix)
                return .confirm(maySend ? "Type several lines in \(c.appName)? Each new line presses Return, which may send it."
                                        : "Type several lines in \(c.appName)?")
            }
            // With no text field focused, letters are shortcuts on many pages (# deletes mail in Gmail).
            if c.isBrowser, !isTextRole(c.focusedRole) { return .confirm("No text field is selected. Type \"\(brief(text))\" anyway?") }
            return .run

        case .shortcut(let shortcut):
            if offLimits.contains(c.bundleID) { return .refuse("I don't operate system prompts.") }
            let ask = Verdict.confirm("Press \(shortcut.label) in \(c.appName)?")
            let name = canonical(shortcut)
            if name == "escape" { return .run }
            if terminals.contains(c.bundleID) { return ["cmd+t", "cmd+n", "cmd+tab", "cmd+c"].contains(name) ? .run : ask }
            if sensitive.contains(where: c.bundleID.hasPrefix) { return name == "cmd+tab" ? .run : ask }
            if name == "enter" {
                if c.sturdy, c.bundleID == "com.apple.calculator" { return .run } // equals, and nothing else
                if c.sturdy, writing.contains(c.bundleID), c.focusedRole == "AXTextArea", !c.focusedIsSecure { return .run } // only a new line
                if c.sturdy, writing.contains(c.bundleID), c.focusedRole == "AXTextField", !c.focusedIsSearch { return ask } // may save a new name for a folder
                if c.focusedIsSecure || isEditor(c) || messaging.contains(where: c.bundleID.hasPrefix) { return ask }
                // In web text areas Return usually sends (chat, mail, comments); in single-line fields it searches.
                if c.isBrowser, c.sturdy, c.focusedIsSearch, isTextRole(c.focusedRole) { return .run }
                if c.isBrowser { return ["AXTextField", "AXComboBox", "AXSearchField"].contains(c.focusedRole ?? "") ? .run : ask }
                return isTextRole(c.focusedRole) ? .run : ask // otherwise it may press a dialog's default button
            }
            // Space presses a focused button or link; on a page it otherwise just scrolls.
            if name == "space" {
                let pressable = ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton"]
                return isTextRole(c.focusedRole) || (c.isBrowser && !pressable.contains(c.focusedRole ?? "")) ? .run : ask
            }
            if name == "cmd+v" { return isEditor(c) || c.focusedIsSecure ? ask : .run }
            return safeShortcuts.contains(name) ? .run : ask
        }
    }

    static func isTextRole(_ role: String?) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role ?? "")
    }

    static let stores: Set<String> = ["com.apple.AppStore"]

    /// The store's own buttons: "Get, In‑App Purchases", "$4.99", "Update All". An app called "Get Fit" is a link with more words in it.
    static func getsApp(_ label: String) -> Bool {
        label.range(of: #"(?i)^\W*(?:(?:get|install|redownload|re-download|download|buy|update|update all|subscribe)\b\s*(?:$|[,|(])|[$€£¥]\s?\d|\d+[.,]\d\d\s?[$€£¥])"#, options: .regularExpression) != nil
    }

    /// Asked how long a video was, it pressed "like this video along with 130,786 other people" on the person's account.
    /// A like, a follow or a subscription nobody asked for is never pressed. A safety rule, for every model.
    static func reacts(_ label: String) -> Bool {
        label.range(of: #"(?i)^\W*(?:(?:un)?(?:like|dislike|follow|subscribe|upvote|downvote)d?\W*$|(?:un|remove )?(?:like|dislike|upvote|downvote) (?:this|the) (?:video|post|comment|reply|photo|reel|story|tweet|song|track|answer)\b|(?:un)?subscribe (?:to|from) |(?:un)?follow @?[\w.]+\W*$|[\d,.]+[km]? (?:likes?|reposts?)\W+(?:like|repost)\W*$|save to (?:playlist|watch later)\b|add to watch later\b)"#, options: .regularExpression) != nil
    }
    static func asksToReact(_ goal: String) -> Bool {
        goal.range(of: #"(?i)(?:^|[,.;]|\b(?:and|then|to|please|also|now|you|go)\b)\s*(?:un)?(?:like|dislike|follow|subscribe|upvote|downvote|save|add)\b|\bthumbs\b|\bsubscri"#, options: .regularExpression) != nil
    }
    static let reactRefusal = "That changes the user's account (a like, a follow, a subscription or a saved list), and they didn't ask for it, so it wasn't pressed. It isn't needed for the job"

    /// Always asked during a task: spending money, deleting, signing out. Asked unless the person's
    /// request already said to: sending, posting, replying, sharing.
    /// Real tests with nobody watching: whatever reaches other people, an account or a cart always asks, and the runner says no.
    nonisolated(unsafe) static var unattended = false

    static func needsAskingInTask(_ label: String, goal: String) -> Bool {
        func has(_ text: String, _ words: [String]) -> Bool {
            let padded = " " + text.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
                .split(separator: " ").joined(separator: " ") + " "
            return words.contains { padded.contains(" \($0) ") }
        }
        let money = ["buy", "buy now", "purchase", "pay", "pay now", "payment", "checkout", "check out", "proceed to checkout", "place order",
                     "place your order", "complete order", "submit order", "donate", "transfer", "withdraw", "deposit", "bid", "subscribe and pay"]
        let lasting = ["delete", "erase", "trash", "uninstall", "discard", "empty trash", "sign out", "log out", "logout", "deactivate", "revoke"]
        let sending = ["send", "post", "publish", "tweet", "reply", "forward", "share", "invite"]
        if has(label, money) || has(label, lasting) { return true }
        if unattended, !label.contains("search"), label.split(separator: " ").count <= 6, has(label, sending + ["submit", "add to cart", "add to basket", "add to bag", "like", "follow", "subscribe", "join", "comment", "rsvp", "book", "reserve", "order", "install", "new folder", "duplicate", "compress", "rename", "download", "update",
                                             "sign in", "sign up", "log in", "login", "register", "continue with", "allow", "accept", "agree", "call", "facetime", "block", "report", "move to", "turn on", "turn off", "save changes", "restart", "shut down"]) { return true }
        if unattended, label.trimmingCharacters(in: .whitespaces) == "get" { return true }
        // "Stars Share Their Favorite Moments From the Set" is a headline, not a Share button.
        if !has(label, ["send"]), !label.contains("$"), label.split(separator: " ").count > 6 { return false }
        if has(label, sending) { return !has(goal, sending + ["text", "message", "email", "tell"]) }
        if label.contains("$") && has(label, ["order", "pay", "buy"]) { return true }
        return false
    }

    static func isRisky(_ text: String) -> Bool {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        if lower.contains(where: { "$€£¥".contains($0) }) { return true }
        let padded = " " + lower.map { $0.isLetter || $0.isNumber || $0 == "'" ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ") + " "
        return riskyWords.contains { padded.contains(" \($0) ") }
    }

    private static func isEditor(_ c: ActionContext) -> Bool { editors.contains(where: c.bundleID.hasPrefix) }

    private static func canonical(_ s: Shortcut) -> String {
        (["cmd", "ctrl", "option", "shift"].filter(s.modifiers.contains) + [s.key]).joined(separator: "+")
    }

    static func brief(_ text: String) -> String {
        let one = text.replacingOccurrences(of: "\n", with: " ")
        return one.count > 60 ? one.prefix(59) + "…" : one
    }
}
