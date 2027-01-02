import AppKit
import Carbon

/// Runs validated steps one at a time, checking each against what is on screen at that moment.
@MainActor
final class ActionExecutor {
    /// Shows the question in the panel; returns true only for Confirm or a spoken yes.
    var confirm: (String, SpokenAnswer.Topic) async -> Bool = { _, _ in false }
    /// A yes or no is being waited for, so a slow step isn't stuck.
    private(set) var isAsking = false
    private func asked(_ question: String, _ topic: SpokenAnswer.Topic) async -> Bool {
        isAsking = true
        defer { isAsking = false }
        return await confirm(question, topic)
    }
    /// A safety rule stopped a step: the question lets you allow it this once.
    func allowOnce(_ question: String, _ topic: SpokenAnswer.Topic) async -> Bool { await asked(question, topic) }
    var remind: (String) async throws -> String = { $0 }
    /// Lets clicks pass through the panel while the pointer is being driven.
    var setPanelClickThrough: (Bool) -> Void = { _ in }

    enum Failure: LocalizedError, Equatable {
        case noApp(String), noBrowser, notFound(String, String), covered, offscreen, cancelled, moved, refused(String), key(String), nothingInFront, permission
        var errorDescription: String? {
            switch self {
            case .noApp(let name): return "I couldn't find an app called \(name)."
            case .noBrowser: return "No web browser is set up on this Mac."
            case .notFound(let label, let app): return "I couldn't find \"\(label)\" in \(app)."
            case .covered: return "Another window is covering that."
            case .offscreen: return "That's off screen."
            case .cancelled: return "Cancelled"
            case .moved: return "You switched apps, so I stopped."
            case .refused(let why): return why
            case .key(let name): return "I couldn't press \(name)."
            case .nothingInFront: return "No app is in front."
            case .permission: return "Capsay needs Accessibility permission."
            }
        }
        /// Ends a task outright rather than being worth another try.
        var endsTask: Bool { self == .moved || self == .permission || self == .cancelled }
    }

    /// Stress tests: every step reports what it would do, and nothing happens on the Mac.
    nonisolated(unsafe) static var dryRun = false

    func run(_ action: MacAction) async throws -> String {
        if Self.dryRun { return "Would do: \(action)" }
        switch action {
        case .openApp(let name): return try await openApp(name)
        case .browse(let url, let label): return try await browse(url, label: label)
        case .click(let label):
            do { return try await click(label) } catch Failure.notFound(let missing, let app) {
                // "Click Captain Sparklez Hunger Games on YouTube": no one title says all that, so search for it
                // and take the first video. Short labels are buttons, and stay an error.
                guard let other = Self.elsewhere(label), other.place == "youtube", other.what.split(separator: " ").count >= 3,
                      case .browse(let url, let name) = try MacAction.browse(url: nil, query: other.what, site: "youtube")
                else { throw Failure.notFound(missing, app) }
                _ = try await browse(url, label: name)
                try await ScreenSettle.waitForPage(url, most: .milliseconds(2500))
                return try await click("first video")
            }
        case .type(let text):
            let context = try await approve(action)
            // An app that takes keys rather than text reads only the first character of each event:
            // "48*12" reached Calculator as "4".
            if !context.isBrowser, let front = NSWorkspace.shared.frontmostApplication, let field = AXScanner.element(AXScanner.root(front.processIdentifier), kAXFocusedUIElementAttribute) { try sparesNames(field, text: text) }
            let keys = context.sturdy && !context.isBrowser && !ActionPolicy.isTextRole(context.focusedRole)
            // A whole new sum starts clean instead of joining what was left on the display.
            if keys, context.bundleID == "com.apple.calculator", !ActionPolicy.isOpenSum(lastTyped), text.hasSuffix("="), text.first?.isNumber == true, let clear = Shortcut(["escape"]) {
                for _ in 0..<2 { _ = InputInjector.press(clear); try await Task.sleep(for: .milliseconds(60)) }
            }
            try await InputInjector.type(text, oneByOne: keys)
            lastTyped = text
            // Typed into Desmos rather than graphed: still what "its derivative" is about.
            if context.isBrowser, let formula = SpokenMath.written(text), await TabSwitcher.frontURL()?.contains("desmos.com/calculator") == true { lastFormula = formula }
            return "Typed \"\(ActionPolicy.brief(text))\""
        case .shortcut(let shortcut):
            try await approve(action)
            try InputInjector.check()
            guard InputInjector.press(shortcut) else { throw Failure.key(shortcut.label) }
            return "Pressed \(shortcut.label)"
        case .message(let to, let text): return try await message(to: to, text: text)
        case .system(let command):
            if case .reminder(let text) = command { return try await remind(text) }
            // A panel-less app has no front window to tile; everything else works regardless.
            let front = NSWorkspace.shared.frontmostApplication
            if case .confirm(let question) = ActionPolicy.verdict(action, ActionContext()) {
                guard await asked(question, action.topic(frontApp: "")) else { throw Failure.cancelled }
                try Task.checkCancellation()
            }
            var target = front?.processIdentifier
            // From another app, the pause key may go to music instead: bring the YouTube tab forward first.
            if command == .pauseVideo || command == .playVideo, let pid = await showYouTube() { target = pid }
            return try await SystemControl.run(command, frontPID: target)
        }
    }

    // MARK: Apps and pages

    /// "downloads folder" -> "Downloads". nil when the words aren't one of the person's folders.
    nonisolated static func folder(_ name: String) -> String? {
        let word = name.lowercased().replacingOccurrences(of: #"\s*folder$"#, with: "", options: .regularExpression)
        return ["downloads", "documents", "desktop", "pictures"].contains(word) ? word.capitalized : nil
    }

    private func openApp(_ name: String) async throws -> String {
        if let folder = Self.folder(name) {
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder))
            return "Opened \(folder)"
        }
        // "Open YouTube": a site, unless an app has exactly that name. Checked before sound-alike app names.
        let site = Self.sites[name.lowercased().filter { $0.isLetter || $0.isNumber }]
        let exact = AppFinder.installed(name, fuzzy: false)
        if exact == nil, let site { return try await browse(URL(string: site)!, label: name) }
        guard let url = exact ?? AppFinder.running(name)?.bundleURL ?? AppFinder.installed(name) else { throw Failure.noApp(name) }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        try await waitUntilInFront(app.bundleIdentifier)
        return "Opened \(app.localizedName ?? name)"
    }

    /// Opens in the Mac's default browser, so it works whichever browser a person uses.
    /// Real-screen tests only: used in place of the default browser, which stays as the user set it.
    static var testBrowser: URL?

    private func browse(_ url: URL, label: String) async throws -> String {
        // "Open Safari, then go to CNN" stays in Safari: the browser in front, else the default one.
        let front = [NSWorkspace.shared.frontmostApplication, AppWatcher.forReading].compactMap { $0 }.first { $0.processIdentifier != getpid() }
        let inFront = front?.bundleURL.flatMap { app in NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).first { $0.standardizedFileURL == app.standardizedFileURL } }
        guard let browser = (front.map(AXScanner.isBrowser) == true ? inFront : nil) ?? Self.testBrowser ?? NSWorkspace.shared.urlForApplication(toOpen: url) else { throw Failure.noBrowser }
        let bundle = Bundle(url: browser)
        let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? browser.deletingPathExtension().lastPathComponent
        // Already on that site: use that tab rather than piling up new ones.
        if let id = bundle?.bundleIdentifier, await TabSwitcher.reuse(url, in: id, exact: ActionEngine.sturdyNow && taskGoal != nil) {
            try await waitUntilInFront(id)
            return "Opened \(label) in \(name)"
        }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: options)
        try await waitUntilInFront(bundle?.bundleIdentifier)
        return "Opened \(label) in \(name)"
    }

    nonisolated static let sites = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com",
        "github": "https://github.com", "netflix": "https://www.netflix.com", "reddit": "https://www.reddit.com",
        "twitter": "https://x.com", "x": "https://x.com", "instagram": "https://www.instagram.com", "facebook": "https://www.facebook.com",
        "amazon": "https://www.amazon.com", "wikipedia": "https://www.wikipedia.org", "linkedin": "https://www.linkedin.com",
        "tiktok": "https://www.tiktok.com", "twitch": "https://www.twitch.tv", "googledrive": "https://drive.google.com",
        "googledocs": "https://docs.google.com", "googlemaps": "https://maps.google.com", "chatgpt": "https://chatgpt.com"]

    private func waitUntilInFront(_ bundleID: String?) async throws {
        for _ in 0..<40 {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { break }
            try await Task.sleep(for: .milliseconds(75))
        }
        // Let its window take focus: usually a few milliseconds, at most a quarter of a second.
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .milliseconds(250) {
            try await Task.sleep(for: .milliseconds(50))
            if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundleID,
               AXScanner.element(AXScanner.root(app.processIdentifier), kAXFocusedWindowAttribute) != nil,
               AXScanner.element(AXScanner.root(app.processIdentifier), kAXFocusedUIElementAttribute) != nil { return }
        }
    }

    // MARK: Texting

    private static let messages = "com.apple.MobileSMS"

    /// Opens a draft addressed to the contact's number, checks that the draft is what was
    /// asked for, and presses Return only after Confirm or a spoken yes. It never types into Messages, so
    /// whichever conversation happened to be open cannot receive anything.
    private func message(to name: String, text: String) async throws -> String {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        let person = try await ContactFinder.find(name)
        guard let url = TextMessage.draftURL(number: person.number, text: text),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.messages) else { throw Failure.noApp("Messages") }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: options)
        try await waitUntilInFront(Self.messages)
        guard !text.isEmpty else { return "Opened your conversation with \(person.name)" }

        var ready = false
        for _ in 0..<16 where !ready {
            ready = await draftIsReady(text)
            if !ready { try await Task.sleep(for: .milliseconds(250)) }
        }
        guard ready else { throw Failure.refused("I opened Messages for \(person.name) but couldn't check the draft, so I didn't send it.") }
        guard await asked("Send to \(person.name) (\(TextMessage.tail(person.number)))?\n\"\(text)\"", MacAction.message(to: name, text: text).topic(frontApp: ""))
        else { throw Failure.refused("Not sent. The draft is still in Messages.") }
        try Task.checkCancellation()
        // The draft must still be there, untouched and focused, at the moment Return is pressed.
        guard await draftIsReady(text) else { throw Failure.refused("The draft changed, so I didn't send it.") }
        try InputInjector.check()
        guard InputInjector.press(Shortcut(["enter"])!) else { throw Failure.key("Return") }
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(250))
            if await !draftIsReady(text) { return "Sent to \(person.name)" }
        }
        throw Failure.refused("I pressed Return but the draft is still there. Check Messages.")
    }

    // MARK: Screenshots

    /// The last screenshot Capsay took: what "send it" means.
    private(set) var lastScreenshot: URL?

    /// Saved on the Desktop, where macOS puts its own.
    func screenshot(showing area: CGRect?) async throws -> String {
        guard ScreenGrab.allowed else {
            ScreenGrab.ask()
            throw Failure.refused("Capsay needs Screen Recording permission to take a screenshot. It's under Privacy & Security in System Settings.")
        }
        try await Task.sleep(for: .milliseconds(400)) // let a page finish drawing
        let png = try await ScreenGrab.png(showing: area)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Screenshot \(stamp.string(from: Date())).png")
        do { try png.write(to: file, options: .withoutOverwriting) } catch { throw Failure.refused("I took the screenshot but couldn't save it to the Desktop.") }
        lastScreenshot = file
        return "Took a screenshot and saved it to the Desktop"
    }

    /// "That screenshot": the newest, Capsay's or one made on this Mac in the past hour.
    private func screenshotToSend() -> URL? {
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let files = (try? FileManager.default.contentsOfDirectory(at: desktop, includingPropertiesForKeys: [.creationDateKey])) ?? []
        func made(_ f: URL) -> Date? { try? f.resourceValues(forKeys: [.creationDateKey]).creationDate }
        let mine = lastScreenshot.flatMap { f in made(f).map { (f, $0) } }
        let recent = files.filter { $0.lastPathComponent.hasPrefix("Screen") && $0.pathExtension.lowercased() == "png" }
            .compactMap { f in made(f).map { (f, $0) } }.filter { Date().timeIntervalSince($0.1) < 3600 }
        guard let newest = recent.max(by: { $0.1 < $1.1 }) else { return mine?.0 }
        if let mine, newest.1.timeIntervalSince(mine.1) < 2 { return mine.0 }
        // With a second display, macOS makes one picture of each, and the main one has the plain name.
        return recent.filter { newest.1.timeIntervalSince($0.1) < 2 }.min { $0.0.lastPathComponent.count < $1.0.lastPathComponent.count }?.0
    }

    /// Drafts the picture in Messages, checks the draft, and presses Return only after a yes. Messages opens with
    /// a few words of Capsay's own first: seeing them in the box shows it is the right conversation, and an empty one.
    func sendScreenshot(to name: String, text: String) async throws -> String {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        guard let file = screenshotToSend(), let png = try? Data(contentsOf: file) else {
            throw MacAction.Failure.invalid("There is no screenshot to send yet. If the goal is to take one, do that first; if not, reply done and say there isn't one")
        }
        let person = try await ContactFinder.find(name)
        let words = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let marker = words.isEmpty ? "Adding the picture" : words
        guard let url = TextMessage.draftURL(number: person.number, text: marker),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.messages) else { throw Failure.noApp("Messages") }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: options)
        try await waitUntilInFront(Self.messages)
        guard await wait(4, { await self.draft { TextMessage.matches($0, marker) } }) else {
            throw Failure.refused("I opened Messages for \(person.name) but couldn't check the draft, so I didn't send the screenshot.")
        }
        try InputInjector.check()
        // The marker is replaced; words of the person's own stay, with the picture after them.
        guard InputInjector.press(Shortcut(words.isEmpty ? ["cmd", "a"] : ["cmd", "down"])!) else { throw Failure.key("Command") }
        try await Task.sleep(for: .milliseconds(150))
        PasteManager().paste(picture: png)
        let ready: (String?) -> Bool = { TextMessage.holdsPicture($0, words) }
        guard await wait(5, { await self.draft(ready) }) else {
            throw Failure.refused("I couldn't check that the screenshot was in the message to \(person.name), so I didn't send it. It's on your Desktop.")
        }
        let question = "Send the screenshot to \(person.name) (\(TextMessage.tail(person.number)))?" + (words.isEmpty ? "" : "\n\"\(words)\"")
        guard await asked(question, MacAction.message(to: name, text: words).topic(frontApp: "")) else {
            throw Failure.refused("Not sent. The screenshot is still in Messages, ready to send.")
        }
        try Task.checkCancellation()
        guard await wait(1, { await self.draft(ready) }) else { throw Failure.refused("The draft changed, so I didn't send it.") }
        try InputInjector.check()
        guard InputInjector.press(Shortcut(["enter"])!) else { throw Failure.key("Return") }
        guard await wait(4, { await !self.draft(ready) }) else { throw Failure.refused("I pressed Return but the screenshot is still there. Check Messages.") }
        return "Sent the screenshot to \(person.name)"
    }

    private func wait(_ seconds: Double, _ check: () async -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 4) {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return await check()
    }

    private func draft(_ holds: @escaping (String?) -> Bool) async -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == Self.messages, !IsSecureEventInputEnabled() else { return false }
        let pid = app.processIdentifier
        let value = await Task.detached { () -> String? in
            guard let field = AXScanner.element(AXScanner.root(pid), kAXFocusedUIElementAttribute),
                  ActionPolicy.isTextRole(AXScanner.string(field, kAXRoleAttribute)) else { return nil }
            return AXScanner.string(field, kAXValueAttribute) ?? ""
        }.value
        return value != nil && holds(value)
    }

    // MARK: Graphs

    /// The last thing graphed: what "that" means in the next graph.
    var lastFormula: String?
    /// The shapes behind the formulas graphed, for changing one later: "make it radius 4".
    var shapes: [String: String] = [:]

    /// The number of the calculator line it went in, and what else that line may still read as: Desmos
    /// reads a changed line out again only once the cursor has left it.
    private var lastLine: (number: Int, was: String?)?

    /// Puts the cursor in the last line of the calculator, for after a click or a drag on the graph took it away.
    private func enterList() async throws {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let there = await Task.detached { () -> Bool in
            if AXScanner.isInPageField(pid: pid) { return true }
            guard let end = AXScanner.graphLines(pid: pid).last, AXScanner.enter(end.field) else { return false }
            return await Self.cursorArrives(pid)
        }.value
        if !there { throw Failure.refused("The cursor isn't in Desmos's list. Click a line there and ask again.") }
    }

    /// Puts the cursor in the line Capsay wrote, and in no other: the rest are the person's own.
    private func enterLastLine() async throws {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let last = lastLine, formula = lastFormula ?? ""
        let there = await Task.detached { () -> Bool in
            guard let last else { return false }
            func isIt(_ held: String) -> Bool { GraphChange.reads(held, as: formula) || last.was.map { GraphChange.reads(held, as: $0) } == true }
            if let at = AXScanner.graphLine(pid: pid).flatMap(GraphChange.line), at.number == last.number, at.held.isEmpty || isIt(at.held) { return true }
            // A line above it may have gone, and its number changed.
            let lines = AXScanner.graphLines(pid: pid).compactMap { l in GraphChange.line(l.name).map { (number: $0.number, held: $0.held, field: l.field) } }.filter { isIt($0.held) }
            guard let line = lines.first(where: { $0.number == last.number }) ?? lines.last, AXScanner.enter(line.field) else { return false }
            return await Self.cursorArrives(pid)
        }.value
        if !there { throw Failure.refused("I can't find the graph I made any more, so I changed nothing. Say the whole new one and I'll add it.") }
    }

    private nonisolated static func cursorArrives(_ pid: pid_t) async -> Bool {
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(60))
            if AXScanner.isInPageField(pid: pid) { return true }
        }
        return false
    }

    private func noteLine(was: String?) async {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let number = await Task.detached { AXScanner.graphLine(pid: pid).flatMap(GraphChange.line)?.number }.value
        lastLine = number.map { ($0, was) }
    }

    /// Writes over the formula Capsay graphed last.
    func changeGraph(to formula: String) async throws -> String {
        guard await TabSwitcher.frontURL()?.contains("desmos.com/calculator") == true, !IsSecureEventInputEnabled() else { throw Failure.refused("Desmos isn't in front, so I didn't change the graph.") }
        guard let all = Shortcut(["cmd", "a"]) else { throw Failure.key("Command-A") }
        try await enterLastLine()
        let was = lastFormula
        try InputInjector.check()
        guard InputInjector.press(all) else { throw Failure.key("Command-A") }
        try await Task.sleep(for: .milliseconds(120))
        try InputInjector.check()
        PasteManager().paste(formula)
        lastFormula = formula
        try await Task.sleep(for: .milliseconds(600)) // the clipboard is put back after the paste
        await noteLine(was: was)
        return "Changed the graph to \(SpokenMath.readable(formula))"
    }

    /// Types a formula into Desmos by pasting it, so fractions and powers come out as maths.
    /// On the calculator already, it goes on a new line under the others.
    func graph(_ formula: String) async throws -> String {
        if await TabSwitcher.frontURL()?.contains("desmos.com/calculator") == true {
            // Return only starts a new line here, so there is nothing to ask about.
            guard let enter = Shortcut(["enter"]), !IsSecureEventInputEnabled() else { throw Failure.key("Return") }
            try await enterList()
            try InputInjector.check()
            guard InputInjector.press(enter) else { throw Failure.key("Return") }
        } else {
            _ = try await run(try MacAction.browse(url: "https://www.desmos.com/calculator", query: nil, site: nil))
            try await ScreenSettle.waitForPageField(most: .milliseconds(3500)) // the calculator loads and puts the cursor on line 1
        }
        try Task.checkCancellation()
        guard await TabSwitcher.frontURL()?.contains("desmos.com") != false else { throw Failure.refused("Desmos didn't come to the front, so I didn't type anything.") }
        try InputInjector.check()
        PasteManager().paste(formula)
        lastFormula = formula
        try await Task.sleep(for: .milliseconds(600)) // the clipboard is put back after the paste
        await noteLine(was: nil)
        return "Graphed \(SpokenMath.readable(formula)) in Desmos"
    }

    private func draftIsReady(_ text: String) async -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == Self.messages, !IsSecureEventInputEnabled() else { return false }
        let pid = app.processIdentifier
        return await Task.detached {
            guard let field = AXScanner.element(AXScanner.root(pid), kAXFocusedUIElementAttribute),
                  ActionPolicy.isTextRole(AXScanner.string(field, kAXRoleAttribute)) else { return false }
            return TextMessage.matches(AXScanner.string(field, kAXValueAttribute), text)
        }.value
    }

    // MARK: Web pages

    /// Browsers asked to describe their pages. Opera GX ignores AXManualAccessibility and answers only
    /// to AXEnhancedUserInterface. Kept on while the panel is open, since building the tree takes a second.
    private var exposed = Set<pid_t>()

    func expose(_ pid: pid_t) {
        guard exposed.insert(pid).inserted else { return }
        AXScanner.exposeWebContent(pid, enhanced: true)
    }

    func releaseBrowsers() {
        exposed.forEach(AXScanner.endEnhanced)
        exposed = []
    }

    // MARK: Reading

    /// Text of the front window. Refuses system prompts, password managers and Capsay itself.
    func readFront(whole: Bool = false) async throws -> PageReader.Page {
        _ = try front()
        guard let app = AppWatcher.forReading else { throw Failure.nothingInFront }
        let id = app.bundleIdentifier ?? ""
        guard !ActionPolicy.offLimits.contains(id), !ActionPolicy.sensitive.contains(where: id.hasPrefix) else {
            throw Failure.refused("I don't read \(app.localizedName ?? "that app").")
        }
        let pid = app.processIdentifier, chromium = AXScanner.isChromium(app)
        if chromium { expose(pid) }
        var page: PageReader.Page?
        for _ in 0..<(chromium ? 14 : 2) {
            try Task.checkCancellation()
            let previous = page?.text
            page = await Task.detached { PageReader.read(pid: pid, whole: whole) }.value
            if let page, !chromium || (!page.url.isEmpty && page.text.count > 200) { return page }
            // The same text twice: the page has finished loading what it has, short or not.
            if let page, !page.text.isEmpty, page.text == previous { return page }
            try await Task.sleep(for: .milliseconds(300))
        }
        guard let page else { throw Failure.refused("I couldn't read any text in \(app.localizedName ?? "that app").") }
        return page
    }

    /// Searches Google and waits for that search's own results page to be readable.
    func lookUp(_ words: String) async throws -> PageReader.Page {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        guard case .browse(let url, let label) = try MacAction.browse(url: nil, query: words, site: "google") else { throw Failure.noBrowser }
        // Where the person was, to go back there once the answer is read.
        let before = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? AppWatcher.forReading : $0 }
        _ = try await browse(url, label: label)
        let app = try front()
        let pid = app.processIdentifier
        expose(pid)
        // The search tab is only for reading the answer: close it afterwards, success or not.
        defer { Task { await self.closeSearch(words, in: app, returningTo: before) } }
        var last = 0
        for _ in 0..<26 {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(350))
            let page = await Task.detached { PageReader.read(pid: pid) }.value
            guard let page, Self.isResults(page.url, for: words), page.text.count > 300 else { continue }
            if page.text.count == last { return page } // stopped growing: it has loaded
            last = page.text.count
        }
        throw Failure.refused("I opened a Google search but couldn't read the results.")
    }

    /// Closes the search tab Capsay opened, only if it is still the tab in front (the person may
    /// have clicked a result or switched tabs; then it is theirs), and goes back to the app they were in.
    private func closeSearch(_ words: String, in browser: NSRunningApplication, returningTo before: NSRunningApplication?) async {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == browser.processIdentifier else { return }
        let pid = browser.processIdentifier
        guard let page = await Task.detached(operation: { PageReader.read(pid: pid) }).value, Self.isResults(page.url, for: words),
              let close = Shortcut(["cmd", "w"]) else { return }
        if InputInjector.interrupted { return }
        _ = InputInjector.press(close)
        if let before, before.processIdentifier != pid, !before.isTerminated {
            try? await Task.sleep(for: .milliseconds(120))
            before.activate()
        }
    }

    /// The tab in front is this search, not whatever was open before.
    nonisolated static func isResults(_ url: String, for words: String) -> Bool {
        guard let parts = URLComponents(string: url), let host = parts.host, host == "google.com" || host.hasSuffix(".google.com"), parts.path == "/search",
              let q = parts.queryItems?.first(where: { $0.name == "q" })?.value else { return false }
        return ClickTarget.normalize(q.replacingOccurrences(of: "+", with: " ")) == ClickTarget.normalize(words)
    }

    // MARK: Checking

    private func front() throws -> NSRunningApplication {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        guard let app = NSWorkspace.shared.frontmostApplication else { throw Failure.nothingInFront }
        return app
    }

    private func context(_ app: NSRunningApplication, elementText: String = "") async -> ActionContext {
        let pid = app.processIdentifier
        let browser = AXScanner.isBrowser(app)
        if AXScanner.isChromium(app) { expose(pid) }
        let (focus, focusedText) = await Task.detached {
            let at = AXScanner.element(AXScanner.root(pid), kAXFocusedUIElementAttribute)
            return (AXScanner.focus(pid), at.map { AXScanner.string($0, kAXTitleAttribute).flatMap { $0.isEmpty ? nil : $0 } ?? AXScanner.string($0, kAXDescriptionAttribute) ?? "" } ?? "")
        }.value
        return ActionContext(
            bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "this app", isBrowser: browser,
            focusedRole: focus.role, focusedIsSearch: focus.isSearch, focusedIsSecure: focus.isSecure || IsSecureEventInputEnabled(), elementText: elementText,
            taskGoal: taskGoal, sturdy: ActionEngine.sturdyNow, focusedText: focusedText, humanCheck: taskGoal != nil && humanCheck, keepsFiles: ActionEngine.performing)
    }

    /// The job a running task was asked to do; clicks are then judged by the narrower task rules.
    var taskGoal: String?
    /// The running task's last look found the page asking whether a person is there.
    var humanCheck = false
    /// What was typed into a note or document last.
    private var lastTyped = ""
    private var written = ""

    /// Whether the last approve() showed a question, so the screen may have changed meanwhile.
    private var approvalAsked = false

    /// Applies the policy now, and makes sure nothing changed while the question was up.
    @discardableResult
    private func approve(_ action: MacAction, elementText: String = "") async throws -> ActionContext {
        let app = try front()
        let before = await context(app, elementText: elementText)
        approvalAsked = false
        switch ActionPolicy.verdict(action, before) {
        case .run: break
        case .refuse(let why): throw Failure.refused(why)
        case .confirm(let question):
            approvalAsked = true
            guard await asked(question, action.topic(frontApp: before.appName)) else { throw Failure.cancelled }
            let after = await context(try front(), elementText: elementText)
            guard after.bundleID == before.bundleID, after.focusedIsSecure == before.focusedIsSecure,
                  ActionPolicy.verdict(action, after) != .refuse("I don't type into password fields.") else { throw Failure.moved }
        }
        try Task.checkCancellation()
        guard try front().processIdentifier == app.processIdentifier else { throw Failure.moved }
        return before
    }

    // MARK: Clicking

    /// Puts the YouTube tab in front if the browser has one; nil leaves things as they are.
    private func showYouTube() async -> pid_t? {
        guard let page = URL(string: "https://www.youtube.com"), let browser = NSWorkspace.shared.urlForApplication(toOpen: page),
              let id = Bundle(url: browser)?.bundleIdentifier, await TabSwitcher.show(page, in: id) else { return nil }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: browser, configuration: options)
        try? await waitUntilInFront(id)
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    /// "A Minecraft video on YouTube", "Sign in in Opera GX": where to look first, and what's left to click.
    static func elsewhere(_ label: String) -> (what: String, place: String)? {
        let pattern = #"^(?i)(.+?)\s+(?:on|in)\s+(youtube|gmail|google|amazon|netflix|reddit|github|twitch|wikipedia|opera gx|opera|safari|google chrome|chrome|the browser|my browser)$"#
        guard let r = try? NSRegularExpression(pattern: pattern), let m = r.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
              let what = Range(m.range(at: 1), in: label), let place = Range(m.range(at: 2), in: label) else { return nil }
        return (String(label[what]), String(label[place]).lowercased())
    }

    /// Brings that site's tab, or that browser, to the front before the click.
    private func show(_ place: String) async throws {
        let site = Self.sites[place.replacingOccurrences(of: " ", with: "")].flatMap(URL.init)
        guard let page = URL(string: "https://www.google.com"), var browser = NSWorkspace.shared.urlForApplication(toOpen: page) else { throw Failure.noBrowser }
        if site == nil, !place.hasSuffix("browser"), let named = AppFinder.running(place)?.bundleURL ?? AppFinder.installed(place) { browser = named }
        let id = Bundle(url: browser)?.bundleIdentifier
        if let site, let id, await !TabSwitcher.show(site, in: id) {
            _ = try await self.browse(site, label: place)
            return
        }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        try await NSWorkspace.shared.openApplication(at: browser, configuration: options)
        try await waitUntilInFront(id)
    }

    private func click(_ spoken: String) async throws -> String {
        var label = spoken
        if let other = Self.elsewhere(spoken) {
            try await show(other.place)
            label = other.what
        }
        let app = try front()
        let pid = app.processIdentifier
        let chromium = AXScanner.isChromium(app)
        // Refuse off-limits apps before reading anything from them.
        if case .refuse(let why) = ActionPolicy.verdict(.click(label), ActionContext(bundleID: app.bundleIdentifier ?? "")) { throw Failure.refused(why) }

        if chromium { expose(pid) }
        var match: AXScanner.Match?
        let deadline = ContinuousClock.now + .seconds(chromium ? 5 : 1.5) // pages and web trees take a moment to appear
        var tries = 0
        while match == nil, tries == 0 || ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let result = await Task.detached { AXScanner.find(label, pid: pid) }.value
            // Until the page has appeared, a match can only be one of the browser's own buttons.
            match = chromium && !result.sawWebContent && ContinuousClock.now < deadline ? nil : result.match
            if match?.untitled == true, ContinuousClock.now < deadline - .seconds(2) { match = nil } // the results are still loading
            tries += 1
            if match == nil {
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        guard let first = match else { throw Failure.notFound(label, app.localizedName ?? "this app") }

        try await approve(.click(label), elementText: first.isVideo ? "" : first.text)
        // The page may have shifted while a question was up: the element must still be there and still say the same.
        let target: AXScanner.Match
        if approvalAsked {
            guard let found = await Task.detached(operation: { AXScanner.find(label, pid: pid).match }).value, found.text == first.text
            else { throw Failure.moved }
            target = found
        } else {
            target = first
        }

        let pressable = AXScanner.actions(target.element).contains(kAXPressAction)
        try InputInjector.check()
        if !chromium, pressable, !ActionPolicy.isTextRole(target.role),
           AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success {
            return "Clicked \"\(ActionPolicy.brief(target.display))\""
        }
        try await pointerClick(target.element, pid: pid)
        return "Clicked \"\(ActionPolicy.brief(target.display))\""
    }

    // MARK: Task loop

    /// Clicks a control the task loop picked from the screen, under the same rules as a spoken click.
    func press(_ node: AXScanner.Node, pid: pid_t) async throws -> String {
        if Self.dryRun { return "Would click \(node.labels.first ?? "")" }
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw Failure.nothingInFront }
        let label = node.labels.first ?? ""
        if case .refuse(let why) = ActionPolicy.verdict(.click(label), ActionContext(bundleID: app.bundleIdentifier ?? "")) { throw Failure.refused(why) }
        // Choosing a page in System Settings' sidebar changes nothing; everything on the page still asks.
        let turnsPage = ActionEngine.sturdyNow && app.bundleIdentifier == "com.apple.systempreferences" && node.role == "AXRow"
        if !turnsPage { try await approve(.click(label), elementText: node.labels.joined(separator: " | ")) }
        let done = "Clicked \"\(ActionPolicy.brief(label))\""
        if !AXScanner.isChromium(app), !ActionPolicy.isTextRole(node.role), AXScanner.actions(node.element).contains(kAXPressAction) {
            // Pressed directly: no pointer travel (the overlay's ring shows where).
            try InputInjector.check()
            if AXUIElementPerformAction(node.element, kAXPressAction as CFString) == .success { return done }
        }
        try await pointerClick(node.element, pid: pid)
        return done
    }

    /// Opens a link's own address, after the same question a click on it would get.
    func follow(_ node: AXScanner.Node, to url: URL, pid: pid_t) async throws -> String {
        let label = node.labels.first ?? ""
        if Self.dryRun { return "Would open \(label)" }
        try await approve(.click(label), elementText: node.labels.joined(separator: " | "))
        _ = try await run(.browse(url, label: url.host ?? label))
        return "Opened \"\(ActionPolicy.brief(label))\""
    }

    /// A folder's or file's name in a sidebar or list becomes a text box when it is clicked twice.
    /// "Capsay test 95" meant for a new note renamed someone's folder in Notes.
    private func sparesNames(_ field: AXUIElement, text: String) throws {
        // A safety rule, for every model.
        guard AXScanner.string(field, kAXRoleAttribute) == "AXTextField", AXScanner.string(field, kAXSubroleAttribute) != "AXSearchField" else { return }
        var at = AXScanner.element(field, kAXParentAttribute), lists: [String] = []
        for _ in 0..<6 {
            guard let here = at else { break }
            lists.append(AXScanner.string(here, kAXRoleAttribute) ?? "")
            at = AXScanner.element(here, kAXParentAttribute)
        }
        let old = AXScanner.value(field, kAXValueAttribute) as? String ?? ""
        if ActionPolicy.isSomeonesName(old: old, mine: written, parents: lists, goal: taskGoal ?? "") {
            throw MacAction.Failure.invalid("That box is the name of a folder or file in a list, not a place to write, so nothing was typed. Press the New button, then type in the big empty page")
        }
    }

    /// Puts text into a field the task loop picked, Accessibility first: the field is focused
    /// directly (no pointer travel), a native field gets its value set in one go and checked, and
    /// a web field is typed into (web pages often ignore a value set from outside).
    func fill(_ node: AXScanner.Node, text: String, pid: pid_t, ready: (() async throws -> Void)? = nil) async throws -> String {
        if Self.dryRun { return "Would type \"\(ActionPolicy.brief(text))\" into \(node.labels.first ?? "")" }
        let name = ActionPolicy.brief(node.labels.first ?? "the field")
        try sparesNames(node.element, text: text)
        let focused = AXUIElementSetAttributeValue(node.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            && (AXScanner.value(node.element, kAXFocusedAttribute) as? Bool) == true
        if !focused { _ = try await press(node, pid: pid) }
        try await Task.sleep(for: .milliseconds(30))
        try await ready?()
        try await approve(.type(text)) // judged against the field now focused: never a password field
        if ActionEngine.sturdyNow, !node.inWeb, node.role == "AXTextArea", ActionPolicy.writing.contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "") {
            let existing = AXScanner.value(node.element, kAXValueAttribute) as? String ?? node.value ?? ""
            switch ActionPolicy.filling(text, over: existing, mine: written, goal: taskGoal ?? "") {
            case .fresh, .replace: written = text
            case .already: throw MacAction.Failure.invalid("Those words are already written there, so nothing was typed. Do the next step, or reply done")
            case .needsNew: throw MacAction.Failure.invalid("This one already has words in it, so nothing was typed. Make a new one first, with its New button or the keys cmd and n, then type")
            case .append:
                try InputInjector.check()
                if let end = Shortcut(["cmd", "down"]) { _ = InputInjector.press(end) }
                try await InputInjector.type("\n" + text)
                written = existing + text
                return "Typed \"\(ActionPolicy.brief(text))\" at the end of what was there"
            }
        }
        let native = !node.inWeb && ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(node.role)
        try InputInjector.check()
        if native, AXUIElementSetAttributeValue(node.element, kAXValueAttribute as CFString, text as CFString) == .success,
           (AXScanner.value(node.element, kAXValueAttribute) as? String) == text {
            return "Typed \"\(ActionPolicy.brief(text))\" into \(name)"
        }
        // Replace what the field held rather than adding to it.
        try InputInjector.check()
        if !(node.value ?? "").isEmpty, let all = Shortcut(["cmd", "a"]) { _ = InputInjector.press(all) }
        try await InputInjector.type(text)
        return "Typed \"\(ActionPolicy.brief(text))\" into \(name)"
    }

    /// Clicks a spot the model picked in the screen picture. `label` is what Accessibility says is
    /// there, so a "Send" or "Delete" under the point still asks first.
    func clickPoint(_ point: CGPoint, label: String, pid: pid_t) async throws -> String {
        if Self.dryRun { return "Would click at \(point)" }
        try await approve(.click(label), elementText: label)
        setPanelClickThrough(true)
        defer { setPanelClickThrough(false) }
        try await Task.sleep(for: .milliseconds(30))
        try await uncover(point, pid: pid)
        try await InputInjector.click(point)
        try await Task.sleep(for: .milliseconds(120))
        return label == "that spot" ? "Clicked there" : "Clicked \"\(ActionPolicy.brief(label))\""
    }

    func scroll(down: Bool, pid: pid_t) async throws -> String {
        if Self.dryRun { return "Would scroll" }
        guard let window = AXScanner.window(pid) else { throw Failure.nothingInFront }
        let frame = AXScanner.frame(window)
        guard frame.width > 0 else { throw Failure.nothingInFront }
        setPanelClickThrough(true)
        defer { setPanelClickThrough(false) }
        await InputInjector.scroll(at: CGPoint(x: frame.midX, y: frame.midY), down: down)
        try InputInjector.check()
        return down ? "Scrolled down" : "Scrolled up"
    }

    private func pointerClick(_ element: AXUIElement, pid: pid_t) async throws {
        func visible(_ r: CGRect) -> Bool {
            guard r.width >= 1, r.height >= 1, let window = AXScanner.window(pid) else { return false }
            return AXScanner.frame(window).contains(CGPoint(x: r.midX, y: r.midY))
        }
        var box = AXScanner.frame(element)
        if !visible(box) {
            AXUIElementPerformAction(element, "AXScrollToVisible" as CFString)
            try await Task.sleep(for: .milliseconds(200))
            box = AXScanner.frame(element)
        }
        // Still out of view (web pages often ignore that request): scroll toward it, a screenful at a time.
        var tries = 0
        while !visible(box), tries < 4, box.height >= 1, let window = AXScanner.window(pid) {
            let frame = AXScanner.frame(window)
            tries += 1
            setPanelClickThrough(true)
            await InputInjector.scroll(at: CGPoint(x: frame.midX, y: frame.midY), down: box.midY > frame.maxY)
            setPanelClickThrough(false)
            try await Task.sleep(for: .milliseconds(150))
            box = AXScanner.frame(element)
        }
        guard visible(box) else { throw Failure.offscreen }
        let point = CGPoint(x: box.midX, y: box.midY)
        // Capsay's own panel may sit on top; let the click through it, never onto it.
        setPanelClickThrough(true)
        defer { setPanelClickThrough(false) }
        try await Task.sleep(for: .milliseconds(30))
        try await uncover(point, pid: pid)
        guard try front().processIdentifier == pid else { throw Failure.moved }
        try await InputInjector.click(point)
        try await Task.sleep(for: .milliseconds(120))
    }

    /// Something lies over the spot: Capsay brings the app's own window forward once, then looks again.
    private func uncover(_ point: CGPoint, pid: pid_t) async throws {
        if Self.topWindowOwner(at: point) == pid { return }
        guard ActionEngine.sturdyNow, let window = AXScanner.window(pid) else { throw Failure.covered }
        NSRunningApplication(processIdentifier: pid)?.activate()
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        // Moving to a full-screen app slides the whole screen over first.
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(250))
            if Self.topWindowOwner(at: point) == pid { return }
        }
        throw Failure.covered
    }

    /// Finder can be in front with only the desktop showing.
    static func hasWindow(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
    }

    /// Process owning the frontmost ordinary window at a point, Capsay aside.
    private static func topWindowOwner(at point: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        for window in list {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let layer = window[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw), bounds.contains(point) else { continue }
            return pid
        }
        return nil
    }
}
