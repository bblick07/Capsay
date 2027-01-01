import Foundation

/// The chat and every step of a job, written to a file on this Mac, for working out what went wrong.
/// Off for everyone unless switched on in Terminal: defaults write local.capsay.app debugFeed -bool true
/// Never holds dictation typed into other apps or what is on the screen, and never leaves the Mac by itself.
@MainActor
enum DebugFeed {
    static let on = UserDefaults.standard.bool(forKey: "debugFeed")
    static let file = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Capsay/feed.txt")
    nonisolated static let limit = 1_000_000

    private static let clock: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()
    private static var written: [UUID: String] = [:]
    private static var waiting: Task<Void, Never>?

    /// A reply arrives in pieces: it is written once it has stopped growing.
    static func chat(_ messages: [ChatMessage]) {
        guard on else { return }
        if messages.isEmpty { written = [:]; note("chat", "(cleared)") }
        for m in messages where m.role != .assistant && written[m.id] == nil { say(m) }
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            for m in messages where written[m.id] != m.text { say(m) }
        }
    }

    private static func say(_ m: ChatMessage) {
        written[m.id] = m.text
        note(m.role == .user ? "YOU" : m.role == .assistant ? "CAPSAY" : m.isError ? "PROBLEM" : "DID", m.text)
    }

    static func note(_ kind: String, _ text: @autoclosure () -> String) {
        guard on else { return }
        append("\(clock.string(from: Date())) \(kind): \(text().replacingOccurrences(of: "\n", with: " / "))\n", to: file)
    }

    /// Readable by this user only, and cut to its newer half once it is too long.
    static func append(_ line: String, to file: URL, limit: Int = limit) {
        let files = FileManager.default
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var all = (try? Data(contentsOf: file)) ?? Data()
        if all.count > limit { all = Data(all.suffix(limit / 2).drop { $0 != 10 }.dropFirst()) }
        all.append(Data(line.utf8))
        try? all.write(to: file)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
