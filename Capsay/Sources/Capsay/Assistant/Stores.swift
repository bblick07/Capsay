import Foundation

struct Routine: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var steps: [String]
}

/// Named lists of commands, each run as if it had been spoken.
@MainActor
final class RoutineStore: ObservableObject {
    static let shared = RoutineStore()
    @Published var routines: [Routine] { didSet { save() } }

    private init() {
        routines = UserDefaults.standard.data(forKey: "routines").flatMap { try? JSONDecoder().decode([Routine].self, from: $0) } ?? []
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(routines), forKey: "routines") }

    func named(_ name: String) -> Routine? { routines.first { AssistantRequest.key($0.name) == AssistantRequest.key(name) } }

    func put(_ name: String, _ steps: [String]) {
        if let i = routines.firstIndex(where: { AssistantRequest.key($0.name) == AssistantRequest.key(name) }) { routines[i].steps = steps }
        else { routines.append(Routine(name: name, steps: steps)) }
    }
}

/// Facts the user asked Capsay to remember, in a plain file they can edit. Nothing is saved
/// unless they say "remember".
enum MemoryStore {
    static var file = URL.applicationSupportDirectory.appendingPathComponent("Capsay/memory.txt")
    private static let maxFacts = 60

    static func facts() -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -•\t")) }.filter { !$0.isEmpty }
    }

    static func add(_ fact: String) throws {
        let clean = fact.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var all = facts().filter { ClickTarget.normalize($0) != ClickTarget.normalize(clean) }
        all.append(clean.prefix(1).uppercased() + clean.dropFirst())
        try write(Array(all.suffix(maxFacts)))
    }

    /// Removes the one fact that best matches; nil when none clearly does.
    static func remove(_ words: String) throws -> String? {
        let want = Set(ClickTarget.normalize(words).split(separator: " ").map(String.init)).subtracting(["my", "the", "a", "is", "that", "i", "am", "of"])
        guard !want.isEmpty else { return nil }
        let all = facts()
        let scored = all.map { f in (f, want.intersection(ClickTarget.normalize(f).split(separator: " ").map(String.init)).count) }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, Double(best.1) / Double(want.count) >= 0.6, scored.count < 2 || scored[1].1 < best.1 else { return nil }
        try write(all.filter { $0 != best.0 })
        return best.0
    }

    /// For a model's prompt: newest first, within a small budget.
    static func prompt(limit: Int = 600) -> String? {
        var out: [String] = [], used = 0
        for fact in facts().reversed() where used + fact.count < limit { out.insert(fact, at: 0); used += fact.count + 3 }
        return out.isEmpty ? nil : out.joined(separator: "; ")
    }

    private static func write(_ facts: [String]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try facts.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
