import AppKit

/// "Go to my Gemini tab": reads the front browser's open tabs and picks the one the words fit best,
/// by title, by web address, or by sound when a word was misheard.
enum TabSwitcher {
    struct Tab: Equatable { var title: String; var url: String }

    /// Browsers whose tabs AppleScript can list and switch the same way.
    private static let chromium = ["com.operasoftware.OperaGX", "com.operasoftware.Opera", "com.google.Chrome", "com.microsoft.edgemac",
                                   "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi"]

    /// The tab name in "go to my Gemini tab", "switch to the Canvas tab", "open my inbox tab"; nil for other words.
    static func wanted(_ text: String) -> (String, Bool)? {
        guard let name = named(text) else { return nil }
        return (name, false)
    }

    /// "Close the Canvas logout tab": the tab to show and then close.
    static func closing(_ text: String) -> String? {
        let pattern = #"^(?i)(?:(?:ok|okay|um|uh|so|now|please)[,]?\s+)*close\s+(?:my|the|that)\s+(.{2,40}?)\s+(?:tab|tap)[.!?]?$"#
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let g = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[g])
    }

    /// "Switch to the syllabus": no "tab" said, so it only counts when one open tab clearly fits.
    static func loose(_ text: String) -> String? {
        let pattern = #"^(?i)(?:(?:ok|okay|um|uh|so|now|please)[,]?\s+)*(?:switch(?: back)? to|go back to|take me to|jump to)\s+(?:my|the|that)?\s*(.{2,40}?)[.!?]?$"#
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let g = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[g])
    }

    private static func named(_ text: String) -> String? {
        let pattern = #"^(?i)(?:(?:ok|okay|um|uh|so|now|please|can you|could you)[,]?\s+)*(?:go (?:back )?to|switch(?: back)? to|open|show(?: me)?|take me to|bring up|pull up|jump to)\s+(?:my|the|that)\s+(.{2,40}?)\s+(?:tab|tap|step)[.!?]?$"#
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let g = Range(m.range(at: 1), in: text) else { return nil }
        let name = String(text[g])
        // Ordinals are Command-1 to 9 (QuickCommand).
        if name.range(of: #"(?i)^(?:next|previous|first|second|third|fourth|fifth|sixth|seventh|eighth|last|\d+(?:st|nd|rd|th))$"#, options: .regularExpression) != nil { return nil }
        return name
    }

    /// The best tab for the name, or nil when none fits or two fit equally.
    static func choose(_ name: String, among tabs: [Tab]) -> Int? {
        let fits = candidates(name, among: tabs)
        return fits.count == 1 ? fits[0] : nil
    }

    /// Every tab that fits best, in tab order: one is a clear choice, several need more words.
    static func candidates(_ name: String, among tabs: [Tab]) -> [Int] {
        func words(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                .filter { $0.count >= 2 && !["the", "my", "www", "com", "https", "http", "org", "net", "app", "and"].contains($0) }
        }
        let said = words(name)
        guard !said.isEmpty else { return [] }
        let scored = tabs.indices.map { i -> (Int, Double) in
            let host = URL(string: tabs[i].url)?.host ?? ""
            let have = words(tabs[i].title) + words(host)
            var score = 0.0
            for w in said {
                if have.contains(w) { score += 2 }
                else if have.contains(where: { $0.hasPrefix(w) || (w.count >= 4 && $0.contains(w)) }) { score += 1.5 }
                else if AppFinder.soundalike(w, among: have) != nil { score += 1 }
            }
            return (i, score / Double(said.count))
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 1 else { return [] }
        return scored.filter { $0.1 == best.1 }.map(\.0).sorted()
    }

    /// The front browser's tabs, if it is one AppleScript can read.
    static func frontTabs() async -> (browser: String, tabs: [Tab])? {
        guard let app = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication }), let id = app.bundleIdentifier else { return nil }
        guard let tabs = await tabs(id) else { return nil }
        return (app.localizedName ?? "Safari", tabs)
    }

    /// The address of the tab in front, when the front app is a browser that can be asked.
    static func frontURL() async -> String? {
        guard let id = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }),
              chromium.contains(id) || id == "com.apple.Safari" else { return nil }
        return await run("tell application id \"\(id)\" to get URL of \(id == "com.apple.Safari" ? "current" : "active") tab of front window", list: true)?.first
    }

    /// Real-screen tests only: closes the front window's tabs on sites the tests use, always leaving one tab open.
    // A test works in a browser window of its own, known by its id, and closes nothing outside it. Going by
    // addresses, it took over one of the user's tabs (a search reuses a tab on Google) and then closed it.

    private static func windowIDs(_ id: String) async -> Set<String>? {
        await run("set AppleScript's text item delimiters to linefeed\nset out to {\"-\"}\ntell application id \"\(id)\"\nrepeat with w in windows\nset end of out to (id of w) as text\nend repeat\nend tell\nreturn out as text", list: true)
            .map { Set($0.filter { !$0.isEmpty && $0 != "-" }) }
    }

    /// Opera can't be asked to make a window, so it is started with one, and the id that wasn't there before is it.
    static func testWindow(in id: String) async -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), let program = Bundle(url: app)?.executableURL, let before = await windowIDs(id) else { return nil }
        let p = Process()
        p.executableURL = program
        p.arguments = ["--new-window", "about:blank"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        for _ in 0..<16 {
            try? await Task.sleep(for: .milliseconds(500))
            if let new = await windowIDs(id)?.subtracting(before), !new.isEmpty { return new.count == 1 ? new.first : nil }
        }
        return nil
    }

    /// The ids of every tab outside that window: the user's.
    static func tabsOutside(_ window: String, in id: String) async -> Set<String>? {
        let source = """
        set AppleScript's text item delimiters to linefeed
        set out to {"-"}
        tell application id "\(id)"
            repeat with w in windows
                if ((id of w) as text) is not "\(window)" then
                    repeat with t in tabs of w
                        set end of out to (id of t) as text
                    end repeat
                end if
            end repeat
        end tell
        return out as text
        """
        return await run(source, list: true).map { Set($0.filter { !$0.isEmpty && $0 != "-" }) }
    }

    static func bringForward(_ window: String, in id: String) async -> Bool {
        await run("tell application id \"\(id)\"\nset index of (first window whose id is \"\(window)\") to 1\nreturn (id of front window) as text\nend tell", list: true)?.contains(window) == true
    }

    /// Back to one empty tab, in the test's own window only.
    static func clearTestWindow(_ window: String, in id: String) async {
        _ = await run("""
        tell application id "\(id)"
            set w to first window whose id is "\(window)"
            repeat while (count of tabs of w) > 1
                close last tab of w
            end repeat
            set URL of tab 1 of w to "about:blank"
        end tell
        """, list: false)
    }

    static func closeTestWindow(_ window: String, in id: String) async {
        _ = await run("tell application id \"\(id)\" to close (first window whose id is \"\(window)\")", list: false)
    }

    /// Opens the page in a tab that is already on that site, instead of a new one: the tab in front
    /// ("search XQ C" while on YouTube), or for a site's home page any tab on it ("go to YouTube").
    /// False when the browser isn't running, can't be asked, or has no such tab.
    /// `exact`: for a job, which needs that very page and not whatever an older tab on the site still shows.
    static func reuse(_ url: URL, in id: String, exact: Bool = false) async -> Bool {
        guard chromium.contains(id) || id == "com.apple.Safari", let host = url.host.map(bare),
              await MainActor.run(body: { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }),
              let (tabs, front) = await tabsAndFront(id) else { return false }
        let safari = id == "com.apple.Safari"
        let target = url.absoluteString.replacingOccurrences(of: "\"", with: "%22")
        let onSite = { (t: Tab) in URL(string: t.url)?.host.map(bare) == host }
        let home = url.path.isEmpty || url.path == "/"
        let set = safari ? "set URL of current tab of front window to \"\(target)\"" : "set URL of active tab of front window to \"\(target)\""
        if tabs[front].url == url.absoluteString { // loading it again asks "Reload site?" and can lose what is on it
            _ = await run("tell application id \"\(id)\" to activate", list: false)
            return true
        }
        if home, let i = tabs.firstIndex(where: { onSite($0) && (URL(string: $0.url)?.path ?? "/").count <= 1 && !(exact && URL(string: $0.url)?.query != nil) }) {
            // A tab already on the home page.
            if i != front, !(await select(i, in: id)) { return false }
        } else if onSite(tabs[front]) {
            // Searching YouTube from YouTube: the same tab.
            if await run("tell application id \"\(id)\" to \(set)", list: false) == nil { return false }
        } else if home, !exact, let i = tabs.firstIndex(where: onSite) {
            if !(await select(i, in: id)) { return false }
        } else {
            return false
        }
        _ = await run("tell application id \"\(id)\" to activate", list: false)
        return true
    }

    /// Puts a tab on that site in front: the current one if it is on it, else the last one that is.
    /// False when the browser isn't running, can't be asked, or has none.
    static func show(_ url: URL, in id: String) async -> Bool {
        guard let host = url.host.map(bare), await MainActor.run(body: { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }),
              let (tabs, front) = await tabsAndFront(id) else { return false }
        let onSite = { (t: Tab) in URL(string: t.url)?.host.map(bare) == host }
        if onSite(tabs[front]) { return true }
        guard let i = tabs.lastIndex(where: onSite) else { return false }
        return await select(i, in: id)
    }

    private static func bare(_ host: String) -> String { host.lowercased().replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression) }

    /// Both at once: each question is its own osascript launch.
    private static func tabsAndFront(_ id: String) async -> ([Tab], Int)? {
        async let all = tabs(id)
        async let index = activeIndex(id)
        guard let tabs = await all, let front = await index, tabs.indices.contains(front) else { return nil }
        return (tabs, front)
    }

    private static func activeIndex(_ id: String) async -> Int? {
        let script = id == "com.apple.Safari"
            ? "tell application id \"\(id)\" to get index of current tab of front window"
            : "tell application id \"\(id)\" to get active tab index of front window"
        return await run(script, list: true)?.first.flatMap { Int($0) }.map { $0 - 1 }
    }

    private static func tabs(_ id: String) async -> [Tab]? {
        guard chromium.contains(id) || id == "com.apple.Safari" else { return nil }
        let fields = id == "com.apple.Safari" ? "{name, URL}" : "{title, URL}"
        let script = """
        set AppleScript's text item delimiters to linefeed
        tell application id "\(id)" to set r to \(fields) of every tab of front window
        set out to {}
        repeat with part in r
            set out to out & (contents of part)
        end repeat
        return out as text
        """
        guard let out = await run(script, list: true) else { return nil }
        let half = out.count / 2
        guard half > 0 else { return nil }
        return (0..<half).map { Tab(title: out[$0], url: out[half + $0]) }
    }

    static func select(_ index: Int) async -> Bool {
        guard let id = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }) else { return false }
        return await select(index, in: id)
    }

    private static func select(_ index: Int, in id: String) async -> Bool {
        let script = id == "com.apple.Safari"
            ? "tell application id \"\(id)\" to set current tab of front window to tab \(index + 1) of front window"
            : "tell application id \"\(id)\" to set active tab index of front window to \(index + 1)"
        return await run(script, list: false) != nil
    }

    /// Runs AppleScript in osascript with a 4-second limit. For lists, one item per line.
    private static func run(_ source: String, list: Bool) async -> [String]? {
        let script = source
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script]
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { return c.resume(returning: nil) }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                guard p.terminationStatus == 0 else { return c.resume(returning: nil) }
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
                c.resume(returning: list ? text.components(separatedBy: "\n") : [])
            }
        }
    }
}
