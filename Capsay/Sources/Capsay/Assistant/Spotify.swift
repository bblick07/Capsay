import AppKit

/// Plays things in Spotify. Its window is invisible to Accessibility, so named things are played
/// through its quick search (Command-K), and saved links exactly. What started is read back from
/// Spotify itself, so the reply is never a guess.
@MainActor
enum Spotify {
    static let bundle = "com.spotify.client"

    enum Failure: LocalizedError {
        case missing, focus, notStarted(String), noLink, automation
        var errorDescription: String? {
            switch self {
            case .missing: return "Spotify isn't installed."
            case .focus: return "Spotify lost focus, so I stopped."
            case .notStarted(let q): return "I searched Spotify for \"\(q)\" but nothing new started."
            case .noLink: return "Copy a Spotify link first: in Spotify, choose Share, then Copy link."
            case .automation: return "Allow Capsay to control Spotify under Privacy & Security > Automation."
            }
        }
    }

    struct Track: Equatable { let id: String, name: String, artist: String, playing: Bool }

    // MARK: Saved links

    private static var saved: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "spotifyLinks") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "spotifyLinks") }
    }

    /// Only Spotify's own identifiers, whatever else is on the clipboard.
    nonisolated static func uri(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = t.range(of: #"^(?:https://open\.spotify\.com/(?:intl-[a-z]+/)?|spotify:)(playlist|album|artist|track|show)[/:]([A-Za-z0-9]{15,30})(?:[?].*)?$"#, options: .regularExpression), r == t.startIndex..<t.endIndex else { return nil }
        let parts = t.replacingOccurrences(of: #"[?].*$"#, with: "", options: .regularExpression).split(whereSeparator: { "/:".contains($0) })
        guard parts.count >= 2 else { return nil }
        return "spotify:\(parts[parts.count - 2]):\(parts[parts.count - 1])"
    }

    static func save(_ name: String) throws -> String {
        guard let link = uri(from: NSPasteboard.general.string(forType: .string) ?? "") else { throw Failure.noLink }
        saved[PlaylistMatch.key(name)] = link
        return "Saved. Say \"play \(name)\" or \"shuffle \(name)\"."
    }

    // MARK: Playing

    static func play(_ query: String, shuffle: Bool, mine: Bool) async throws -> String {
        let match = PlaylistMatch.find(query, in: Array(saved.keys))
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { throw Failure.missing }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        if !wasRunning { try await Task.sleep(for: .seconds(4)) } // it signs in and loads first
        try await waitForFront()
        let before = try await current()
        if shuffle { _ = try await script("set shuffling to true") }

        if let match, let link = saved[match] {
            _ = try await DirectControls.run("/usr/bin/osascript", ["-e", "on run argv\ntell application \"Spotify\" to play track (item 1 of argv)\nend run", "--", link], seconds: 10)
        } else {
            guard AXIsProcessTrusted() else { throw ActionExecutor.Failure.permission }
            guard InputInjector.press(Shortcut(["cmd", "k"])!) else { throw Failure.focus }
            try await Task.sleep(for: .milliseconds(600))
            guard isFront else { throw Failure.focus }
            _ = InputInjector.press(Shortcut(["cmd", "a"])!) // an earlier search may still be there
            try await InputInjector.type(query)
            try await Task.sleep(for: .milliseconds(1600)) // results come over the network
            guard isFront else { throw Failure.focus }
            _ = InputInjector.press(Shortcut(["shift", "enter"])!)
        }
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(300))
            let now = try await current()
            if now.playing, now.id != before.id || !before.playing {
                if isFront, match == nil { _ = InputInjector.press(Shortcut(["escape"])!) } // closes the search box
                var note = ""
                if shuffle {
                    // Starting something new can switch shuffle back off.
                    try await Task.sleep(for: .milliseconds(400))
                    _ = try await script("set shuffling to true")
                    try await Task.sleep(for: .milliseconds(400))
                    if try await script("return shuffling as text").trimmingCharacters(in: .whitespacesAndNewlines) != "true" { note = " (shuffle didn't turn on)" }
                }
                if mine, match == nil { note += ". If that's not yours, copy its link in Spotify and say \"save this playlist as \(query)\"" }
                return (match.map { "\(shuffle ? "Shuffling" : "Playing") \($0): " } ?? (shuffle ? "Shuffling " : "Playing ")) + "\(now.name) by \(now.artist)" + note
            }
        }
        if isFront, match == nil { _ = InputInjector.press(Shortcut(["escape"])!) }
        throw Failure.notStarted(query)
    }

    static func shuffle(_ on: Bool) async throws -> String {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { throw DirectControls.Failure.say("Spotify isn't open.") }
        _ = try await script("set shuffling to \(on)")
        return "Shuffle \(on ? "on" : "off")"
    }

    static func whatsPlaying() async throws -> String {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { throw DirectControls.Failure.say("Spotify isn't open.") }
        let t = try await current()
        return t.id.isEmpty ? "Nothing is loaded in Spotify." : "\(t.playing ? "Playing" : "Paused on") \(t.name) by \(t.artist)."
    }

    static func current() async throws -> Track {
        let out = try await script("""
        try
        return (id of current track) & linefeed & (name of current track) & linefeed & (artist of current track) & linefeed & (player state as text)
        on error
        return linefeed & linefeed & linefeed & "stopped"
        end try
        """)
        let p = out.components(separatedBy: "\n")
        return Track(id: p.first ?? "", name: p.count > 1 ? p[1] : "", artist: p.count > 2 ? p[2] : "", playing: p.contains { $0.trimmingCharacters(in: .whitespaces) == "playing" } && p.count >= 4)
    }

    private static func script(_ body: String) async throws -> String {
        do { return try await DirectControls.run("/usr/bin/osascript", ["-e", "tell application \"Spotify\"\n\(body)\nend tell"], seconds: 30) } catch is CancellationError { throw CancellationError() } catch { throw Failure.automation }
    }

    private static var isFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle }

    private static func waitForFront() async throws {
        for _ in 0..<30 where !isFront { try await Task.sleep(for: .milliseconds(100)) }
        guard isFront else { throw Failure.focus }
        try await Task.sleep(for: .milliseconds(200))
    }
}

/// The keyboard's play/pause key: whatever macOS considers "now playing", including browser videos.
@MainActor
enum MediaKey {
    static func playPause() {
        for down in [true, false] {
            let data = (16 << 16) | ((down ? 0xA : 0xB) << 8) // NX_KEYTYPE_PLAY
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: down ? 0xA00 : 0xB00), timestamp: 0, windowNumber: 0,
                               context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Whether the video on the front page is playing, from its own button; nil when there is none to see.
    /// One walk of the page, off the main thread.
    nonisolated static func videoIsPlaying(pid: pid_t) -> Bool? {
        func shows(_ label: String, _ l: String) -> Bool {
            let t = ClickTarget.normalize(l)
            return t == label || t == label + " video" || t.hasPrefix(label + " keyboard shortcut") || t == label + " k"
        }
        let labels = AXScanner.webButtonLabels(pid: pid)
        if labels.contains(where: { shows("pause", $0) }) { return true }
        if labels.contains(where: { shows("play", $0) }) { return false }
        return nil
    }
}
