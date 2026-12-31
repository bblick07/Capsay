import AppKit

/// Keeps Spotify and Apple Music low while hands-free listens through the speakers, so that it doesn't take the
/// singer for the person. Only the player goes down: Capsay's own voice stays as loud as it was.
@MainActor
enum MusicDip {
    private static let players = ["com.spotify.client", "com.apple.Music"], low = 15
    /// What each was at, kept on disk so a crash can't leave the music quiet for good.
    private static var before: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "musicBefore") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : newValue, forKey: "musicBefore") }
    }
    private static var last: Task<Void, Never>?
    private static var listening = false

    /// Called at the start of every turn: a song may have started since the last one.
    static func down() {
        guard !AudioOutput.isPrivate else { return }
        listening = true
        after {
            for id in players where before[id] == nil && isRunning(id) {
                guard listening else { return }
                let was = await ask(id, "if player state is not playing or sound volume is not greater than \(low) then return -1\nset was to sound volume\nset sound volume to \(low)\nreturn was")
                if let was, was > low { before[id] = was }
            }
        }
    }

    static func up() {
        listening = false
        guard !before.isEmpty || last != nil else { return }
        after { for (id, was) in before { if isRunning(id) { _ = await ask(id, raise(was)) }; before[id] = nil } }
    }

    /// On the way out there is no time to wait in line.
    static func upNow() {
        for (id, was) in before where isRunning(id) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script(id, raise(was))]
            guard (try? p.run()) != nil else { continue }
            let limit = Date().addingTimeInterval(1)
            while p.isRunning, Date() < limit { usleep(20_000) }
        }
        before = [:]
    }

    /// Changed by hand in the meantime: theirs stays. Spotify reads back one less than it was set to.
    private static func raise(_ was: Int) -> String { "if sound volume is less than \(low + 3) and sound volume is greater than \(low - 3) then set sound volume to \(was)\nreturn 0" }
    private static func script(_ id: String, _ body: String) -> String { "tell application id \"\(id)\"\n\(body)\nend tell" }
    private static func isRunning(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
    private static func ask(_ id: String, _ body: String) async -> Int? {
        (try? await DirectControls.run("/usr/bin/osascript", ["-e", script(id, body)], seconds: 3)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    /// One at a time and in order, so a quick off can't be overtaken by the on before it.
    private static func after(_ work: @escaping @MainActor () async -> Void) {
        let previous = last
        last = Task { await previous?.value; await work() }
    }
}
