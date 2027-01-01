import AppKit

/// Fixed AppleScripts run through `osascript`. What the user said is passed as an
/// argument, never spliced into a script, so it cannot become code.
enum SystemControl {
    enum Failure: LocalizedError {
        case script(String), noPlayer, noWindow
        var errorDescription: String? {
            switch self {
            case .script(let why): return why
            case .noPlayer: return "Spotify or Music isn't open."
            case .noWindow: return "There's no window to move."
            }
        }
    }

    static func run(_ command: SystemCommand, frontPID: pid_t?) async throws -> String {
        switch command {
        case .volume(let n):
            try await script("on run argv\nset volume output volume ((item 1 of argv) as integer)\nend run", [String(n)])
            return "Volume \(n)%"
        case .volumeStep(let by):
            let now = try await script("""
            on run argv
            set v to (output volume of (get volume settings)) + ((item 1 of argv) as integer)
            if v > 100 then set v to 100
            if v < 0 then set v to 0
            set volume output volume v
            return v
            end run
            """, [String(by)])
            return "Volume \(now)%"
        case .mute(let on):
            try await script("on run argv\nset volume output muted ((item 1 of argv) is \"yes\")\nend run", [on ? "yes" : "no"])
            return on ? "Muted" : "Unmuted"
        case .darkMode(let on):
            let value = on.map { $0 ? "true" : "false" } ?? "not dark mode"
            let now = try await script("tell application \"System Events\" to tell appearance preferences\nset dark mode to \(value)\nreturn dark mode\nend tell", [])
            return now == "true" ? "Dark mode on" : "Dark mode off"
        case .play:
            if openPlayer == nil { return try await media(play: true, frontPID: frontPID) }
            return try await player("play", "Playing")
        case .pause:
            // Pause what is actually playing: a video if the music is not.
            if let app = openPlayer, try await script("tell application \"\(app)\" to return player state as text", []) == "playing" { return try await player("pause", "Paused") }
            return try await media(play: false, frontPID: frontPID)
        case .playVideo: return try await media(play: true, frontPID: frontPID)
        case .pauseVideo: return try await media(play: false, frontPID: frontPID)
        case .next: return try await player("next track", "Skipped")
        case .previous: return try await player("previous track", "Previous track")
        case .note(let text):
            // Notes bodies are HTML.
            let html = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            try await script("on run argv\ntell application \"Notes\" to make new note with properties {body:item 1 of argv}\nend run", [html])
            return "Added a note"
        case .reminder(let text):
            try await script("on run argv\ntell application \"Reminders\" to make new reminder with properties {name:item 1 of argv}\nend run", [text])
            return "Added a reminder: \(ActionPolicy.brief(text))"
        case .tileLeft, .tileRight:
            let left = command == .tileLeft
            // An app that was just opened shows its window a moment later.
            var window = frontPID.flatMap(AXScanner.window)
            for _ in 0..<10 where window == nil && frontPID != nil { try await Task.sleep(for: .milliseconds(200)); window = frontPID.flatMap(AXScanner.window) }
            guard let window, await tile(window, left: left) else { throw Failure.noWindow }
            return left ? "Moved to the left half" : "Moved to the right half"
        case .quit(let name):
            guard let app = await AppFinder.running(name) else { throw Failure.script("\(name) isn't open.") }
            app.terminate() // polite quit: the app can still ask about unsaved work
            return "Quit \(app.localizedName ?? name)"
        }
    }

    private static var openPlayer: String? {
        func open(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
        return open("com.spotify.client") ? "Spotify" : open("com.apple.Music") ? "Music" : nil
    }

    /// The play/pause key, unless the page shows it is already that way.
    private static func media(play: Bool, frontPID: pid_t?) async throws -> String {
        if let pid = frontPID {
            let state = await Task.detached { () -> Bool? in
                // Enhanced mode slows the browser down; turn it back off unless it was already on.
                let wasOn = AXScanner.isEnhanced(pid)
                AXScanner.exposeWebContent(pid, enhanced: true)
                defer { if !wasOn { AXScanner.endEnhanced(pid) } }
                for _ in 0..<5 {
                    if let known = MediaKey.videoIsPlaying(pid: pid) { return known }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                return nil
            }.value
            if state == play { return play ? "It's already playing" : "It's already paused" }
        }
        await MediaKey.playPause()
        return play ? "Pressed play" : "Pressed pause"
    }

    private static func player(_ verb: String, _ done: String) async throws -> String {
        guard let app = openPlayer else { throw Failure.noPlayer }
        try await script("tell application \"\(app)\" to \(verb)", [])
        return "\(done) in \(app)"
    }

    @MainActor private static func tile(_ window: AXUIElement, left: Bool) -> Bool {
        // AX counts down from the top of the primary screen; AppKit counts up from its bottom.
        guard let primary = NSScreen.screens.first else { return false }
        let frame = AXScanner.frame(window)
        let center = NSPoint(x: frame.midX, y: primary.frame.maxY - frame.midY)
        let area = (NSScreen.screens.first { $0.frame.contains(center) } ?? primary).visibleFrame
        let half = (area.width / 2).rounded(.down)
        let x = left ? area.minX : area.maxX - half
        // Calculator keeps its own size: on the right side is enough.
        return AXScanner.set(window, frame: CGRect(x: x, y: primary.frame.maxY - area.maxY, width: half, height: area.height)) || abs(AXScanner.frame(window).minX - x) < 30
    }

    @discardableResult
    private static func script(_ source: String, _ arguments: [String]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source, "--"] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        // Long enough to answer macOS's one-time permission prompt, then give up.
        let timeout = Task { try await Task.sleep(for: .seconds(45)); process.terminate() }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                process.terminationHandler = { p in
                    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    let problem = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    if p.terminationStatus == 0 {
                        c.resume(returning: text.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else if problem.contains("-1743") || problem.contains("Not authorized") {
                        c.resume(throwing: Failure.script("Allow Capsay under System Settings > Privacy & Security > Automation."))
                    } else {
                        Log.app.error("osascript failed: \(problem)")
                        c.resume(throwing: Failure.script("macOS couldn't do that."))
                    }
                }
                do { try process.run() } catch { c.resume(throwing: error) }
            }
        } onCancel: { process.terminate() }
    }
}

/// Finds apps by the name a person would say.
enum AppFinder {
    private static let nicknames = [
        "vs code": "Visual Studio Code", "vscode": "Visual Studio Code", "opera": "Opera GX", "chrome": "Google Chrome",
        "word": "Microsoft Word", "excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint", "outlook": "Microsoft Outlook",
        "settings": "System Settings", "system preferences": "System Settings", "apple music": "Music"]

    private static func key(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func resolve(_ name: String) -> String { nicknames[name.lowercased()] ?? name }

    @MainActor static func running(_ name: String) -> NSRunningApplication? {
        let wanted = key(resolve(name))
        let open = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        if let exact = open.first(where: { key($0.localizedName ?? "") == wanted }) { return exact }
        // Misheard: "Bodify" is Spotify.
        guard let i = soundalike(wanted, among: open.map { key($0.localizedName ?? "") }) else { return nil }
        return open[i]
    }

    /// The one name that sounds like what was heard, when it is long enough to judge and no other comes close.
    static func soundalike(_ heard: String, among names: [String]) -> Int? {
        // A site's name is not a misheard app: "gmail" is not Mail.
        if ActionExecutor.sites[heard.lowercased().filter { $0.isLetter || $0.isNumber }] != nil { return nil }
        let said = key(heard)
        guard said.count >= 5 else { return nil }
        func sound(_ s: String) -> [UInt8] { HardWords.sounds(Array(s.utf8.filter { $0 < 128 })) }
        let target = sound(said)
        let scored = names.indices.compactMap { i -> (Int, Double)? in
            let name = names[i]
            guard name.count >= 4, abs(name.count - said.count) <= 3 else { return nil }
            let other = sound(name), n = Double(max(target.count, other.count, 1))
            guard let d = HardWords.distance(target, other, limit: n * 0.3) else { return nil }
            return (i, d / n)
        }.sorted { $0.1 < $1.1 }
        guard let best = scored.first else { return nil }
        if scored.count > 1, scored[1].1 - best.1 < 0.1, key(names[scored[1].0]) != key(names[best.0]) { return nil }
        return best.0
    }

    /// The installed app a misheard name stands for, by its real name ("bodify" -> "Spotify").
    static func correctedName(_ heard: String) -> String? {
        guard installed(heard, fuzzy: false) == nil, let url = installed(heard) else { return nil }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Exact name first, then a unique name starting with it ("photoshop" finds "Photoshop 2026").
    static func installed(_ name: String, fuzzy: Bool = true, partial: Bool = true) -> URL? {
        let wanted = key(resolve(name))
        guard !wanted.isEmpty else { return nil }
        let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                     "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]
        var apps: [URL] = []
        for root in roots {
            let url = URL(fileURLWithPath: root)
            let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            apps += items.filter { $0.pathExtension == "app" }
            for folder in items where folder.pathExtension.isEmpty && root == "/Applications" {
                apps += ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" }
            }
        }
        func title(_ url: URL) -> String { key(url.deletingPathExtension().lastPathComponent) }
        if let exact = apps.first(where: { title($0) == wanted }) { return exact }
        guard partial else { return nil }
        let close = apps.filter { wanted.count >= 3 && title($0).hasPrefix(wanted) }
        if close.count == 1 { return close[0] }
        guard fuzzy, close.isEmpty, let i = soundalike(wanted, among: apps.map(title)) else { return nil }
        return apps[i]
    }
}
