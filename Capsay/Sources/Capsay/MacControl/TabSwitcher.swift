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
        if name.range(of: #"(?i)^(?:first|second|third|fourth|fifth|sixth|seventh|eighth|last|\d+(?:st|nd|rd|th))$"#, options: .regularExpression) != nil { return nil }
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
        guard let app = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication }), let id = app.bundleIdentifier,
              chromium.contains(id) || id == "com.apple.Safari" else { return nil }
        let name = app.localizedName ?? "Safari"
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
        return (name, (0..<half).map { Tab(title: out[$0], url: out[half + $0]) })
    }

    static func select(_ index: Int) async -> Bool {
        guard let app = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication }), let id = app.bundleIdentifier else { return false }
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
