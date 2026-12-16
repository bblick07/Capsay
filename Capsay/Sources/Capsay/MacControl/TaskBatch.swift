import Foundation

/// A short run of steps the model is sure of, done by Capsay without asking the model between
/// them, then checked against what should appear. Only a failed step or a failed check goes back
/// to the model. Most of a task's time is the model's turn, so this is where tasks get faster.
struct TaskBatch: Equatable {
    /// What should be true once the steps are done. Any part left out isn't checked.
    struct Expect: Equatable {
        var text: String?
        var control: String?
        var url: String?
        var app: String?

        var isEmpty: Bool { text == nil && control == nil && url == nil && app == nil }

        /// Whether a screen with these facts meets every part given. Case and spacing don't matter.
        func isMet(text screenText: String, controls: [String], url screenURL: String, app screenApp: String) -> Bool {
            func has(_ haystack: String, _ needle: String) -> Bool { TaskBatch.fold(haystack).contains(TaskBatch.fold(needle)) }
            if let text, !has(screenText, text), !controls.contains(where: { has($0, text) }) { return false }
            if let control, !controls.contains(where: { has($0, control) }) { return false }
            if let url, !has(screenURL, url) { return false }
            if let app, !has(screenApp, app) { return false }
            return true
        }

        var description: String {
            [text.map { "the text \u{201C}\($0)\u{201D}" }, control.map { "a \u{201C}\($0)\u{201D} control" },
             url.map { "an address with \u{201C}\($0)\u{201D}" }, app.map { "\($0) in front" }]
                .compactMap { $0 }.joined(separator: " and ")
        }
    }

    enum Failure: LocalizedError, Equatable {
        case empty, tooMany, notAllowed(String), nested
        var errorDescription: String? {
            switch self {
            case .empty: return "A batch needs at least one step."
            case .tooMany: return "A batch can hold at most \(TaskBatch.maxSteps) steps."
            case .notAllowed(let kind): return "\u{201C}\(kind)\u{201D} can't go in a batch."
            case .nested: return "A batch can't hold another batch."
            }
        }
    }

    static let maxSteps = 6
    static let allowed: Set<String> = ["click", "type", "key", "scroll", "open_app", "open_url", "search", "wait"]

    var steps: [[String: Any]]
    var expect: Expect
    var timeout: Double

    static func == (a: TaskBatch, b: TaskBatch) -> Bool {
        a.expect == b.expect && a.timeout == b.timeout && a.steps.count == b.steps.count
            && zip(a.steps, b.steps).allSatisfy { NSDictionary(dictionary: $0).isEqual(to: $1) }
    }

    /// Checks a {"do":"batch"} step. Rejects anything that isn't plainly a list of simple steps.
    static func parse(_ step: [String: Any]) throws -> TaskBatch {
        guard let raw = step["steps"] as? [Any], !raw.isEmpty else { throw Failure.empty }
        guard raw.count <= maxSteps else { throw Failure.tooMany }
        var steps: [[String: Any]] = []
        for item in raw {
            guard var sub = item as? [String: Any] else { throw Failure.notAllowed("?") }
            if sub["do"] == nil, let action = sub["action"] { sub["do"] = action }
            let kind = sub["do"] as? String ?? "?"
            if kind == "batch" { throw Failure.nested }
            guard allowed.contains(kind) else { throw Failure.notAllowed(kind) }
            steps.append(sub)
        }
        var expect = Expect()
        if let e = step["expect"] as? [String: Any] {
            func value(_ key: String) -> String? {
                guard let v = (e[key] as? String)?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
                return v
            }
            expect = Expect(text: value("text"), control: value("control"), url: value("url"), app: value("app"))
        }
        let timeout = min(8, max(0.5, (step["timeout"] as? Double) ?? (step["timeout"] as? Int).map(Double.init) ?? 3))
        return TaskBatch(steps: steps, expect: expect, timeout: timeout)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }
}
