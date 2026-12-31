import AppKit
import UserNotifications

/// Timers and alarms. macOS delivers them as notifications, so they fire even if Capsay has quit.
@MainActor
final class TimerCenter {
    struct Entry: Codable, Equatable { let id: String; let label: String; let end: Date; let alarm: Bool }

    static let shared = TimerCenter()
    /// Also told when one goes off while Capsay is running.
    var onFire: (String) -> Void = { _ in }
    private var entries: [Entry] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: "timers") } }
    private var pending: [String: Timer] = [:]

    private init() {
        let saved = UserDefaults.standard.data(forKey: "timers").flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        entries = saved.filter { $0.end > Date() }
        entries.forEach(watch)
    }

    enum Failure: LocalizedError {
        case denied
        var errorDescription: String? { "Allow notifications for Capsay in System Settings, so timers can alert you." }
    }

    func add(label: String, end: Date, alarm: Bool) async throws {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { throw Failure.denied }
        let entry = Entry(id: UUID().uuidString, label: label, end: end, alarm: alarm)
        let content = UNMutableNotificationContent()
        content.title = Self.announcement(entry)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        try await center.add(UNNotificationRequest(identifier: entry.id, content: content,
                                                   trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, end.timeIntervalSinceNow), repeats: false)))
        entries.append(entry)
        watch(entry)
        Made.last = Made.Item(kind: alarm ? .alarm : .timer) { [weak self] in self?.cancel(entry.id) }
    }

    private func cancel(_ id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        pending.removeValue(forKey: id)?.invalidate()
        entries.removeAll { $0.id == id }
    }

    func cancelAll() -> Int {
        let live = active()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: live.map(\.id))
        pending.values.forEach { $0.invalidate() }
        pending = [:]
        entries = []
        return live.count
    }

    func active() -> [Entry] { entries.filter { $0.end > Date() }.sorted { $0.end < $1.end } }

    static func announcement(_ e: Entry) -> String {
        e.alarm ? (e.label.isEmpty ? "Alarm" : e.label) : (e.label.isEmpty ? "Your timer is done" : "Your \(e.label) timer is done")
    }

    static func spoken(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60
        func part(_ n: Int, _ unit: String) -> String? { n == 0 ? nil : "\(n) \(unit)\(n == 1 ? "" : "s")" }
        let parts = [part(h, "hour"), part(m, "minute"), h == 0 ? part(s, "second") : nil].compactMap { $0 }
        return parts.isEmpty ? "0 seconds" : parts.joined(separator: " and ")
    }

    private func watch(_ entry: Entry) {
        let timer = Timer(fire: entry.end, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending[entry.id] = nil
                self.entries.removeAll { $0.id == entry.id }
                NSSound(named: "Glass")?.play()
                self.onFire(Self.announcement(entry))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pending[entry.id] = timer
    }
}
