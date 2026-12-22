import AppKit

/// Waits for the screen to stop changing after a step, instead of a fixed pause: quick pages
/// move on at once, slow ones get the time they need.
enum ScreenSettle {
    /// How long a step may take to show its effect, and the least it is given.
    static func limits(_ kind: String) -> (least: Duration, most: Duration, fallback: Duration) {
        switch kind {
        case "open_app", "open_url", "search": return (.milliseconds(250), .seconds(3), .milliseconds(1000))
        case "click", "click_at", "key": return (.milliseconds(100), .milliseconds(1200), .milliseconds(400))
        case "scroll": return (.milliseconds(100), .milliseconds(600), .milliseconds(250))
        default: return (.milliseconds(50), .milliseconds(500), .milliseconds(120))
        }
    }

    /// Two looks in a row this alike count as settled.
    static let stillEnough = 0.02
    /// A page with a carousel, ad or video never holds still. Once the change stays small and
    /// steady (an animation, not a page loading) for three looks, that counts as settled too.
    static let animationOnly = 0.12

    /// Whether the screen has settled, from the share of cells changed between each pair of looks
    /// so far (latest last) and the time since the step.
    static func isSettled(_ changes: [Double], elapsed: Duration) -> Bool {
        if changes.count >= 2, changes.suffix(2).allSatisfy({ $0 <= stillEnough }) { return true }
        if elapsed >= .milliseconds(400), changes.count >= 3, changes.suffix(3).allSatisfy({ $0 <= animationOnly }) { return true }
        return false
    }

    /// Tests skip the waiting.
    nonisolated(unsafe) static var disabled = false

    static func wait(after kind: String, area: CGRect?) async throws {
        if disabled { return }
        let limit = limits(kind)
        try await Task.sleep(for: limit.least)
        guard let area, area.width > 0, var last = await ScreenGrab.grid(of: area) else {
            try await Task.sleep(for: limit.fallback - limit.least)
            return
        }
        let started = ContinuousClock.now
        let deadline = started + (limit.most - limit.least)
        var changes: [Double] = []
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(80))
            guard let now = await ScreenGrab.grid(of: area) else { return }
            changes.append(ScreenGrab.change(last, now))
            last = now
            if isSettled(changes, elapsed: ContinuousClock.now - started + limit.least) { return }
        }
    }

    // MARK: Accessibility settle

    /// The most a step waits for the app to finish reacting, by what the step did.
    static func axCap(_ kind: String) -> Duration {
        switch kind {
        case "open_app", "open_url", "search", "wait": return .milliseconds(600)
        case "click", "click_at", "key", "scroll": return .milliseconds(250)
        default: return .milliseconds(60) // typing: only a short gap before the next field
        }
    }

    /// How long the structure must hold still to count as settled.
    static let axStillFor: Duration = .milliseconds(150)

    /// Waits until the window's Accessibility structure stops changing, polling every 50 ms, or
    /// until the step's cap. A few milliseconds per look, so it is far quicker than watching pixels.
    static func waitAX(after kind: String, pid: pid_t?) async throws {
        if disabled { return }
        let cap = axCap(kind)
        guard let pid, cap > .milliseconds(60) else { try await Task.sleep(for: cap); return }
        let start = ContinuousClock.now
        var last = await Task.detached { AXScanner.fingerprint(pid: pid) }.value
        var stillSince = ContinuousClock.now
        while ContinuousClock.now - start < cap {
            try await Task.sleep(for: .milliseconds(50))
            let now = await Task.detached { AXScanner.fingerprint(pid: pid) }.value
            if now != last { last = now; stillSince = ContinuousClock.now }
            else if ContinuousClock.now - stillSince >= axStillFor { return }
        }
    }

    // MARK: Pages

    /// Waits until the browser in front shows this address and has stopped changing, or `most` has
    /// passed. A page that redirects never matches and gets the full time.
    static func waitForPage(_ url: URL, most: Duration) async throws {
        if disabled { return }
        let start = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(400))
        var last: Int?, stillSince = start
        while ContinuousClock.now - start < most {
            if let pid = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }) {
                let (shown, now) = await Task.detached { (AXScanner.pageURL(pid: pid), AXScanner.fingerprint(pid: pid, maxVisited: 1500)) }.value
                if !samePage(shown, url) { last = nil }
                else if now != last { last = now; stillSince = ContinuousClock.now }
                else if ContinuousClock.now - stillSince >= .milliseconds(400) { return }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    static func samePage(_ shown: String, _ wanted: URL) -> Bool {
        guard let a = URL(string: shown) else { return false }
        func key(_ u: URL) -> String {
            let host = (u.host ?? "").lowercased(), path = u.path == "/" ? "" : u.path
            return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + path + "?" + (u.query ?? "").replacingOccurrences(of: "+", with: "%20")
        }
        return key(a) == key(wanted)
    }

    /// Waits until the cursor is in a text field of the web page itself, or `most` has passed.
    static func waitForPageField(most: Duration) async throws {
        if disabled { return }
        let start = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(600))
        var ready = 0
        while ContinuousClock.now - start < most {
            if let pid = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }),
               await Task.detached(operation: { AXScanner.isInPageField(pid: pid) && AXScanner.pageURL(pid: pid).contains("desmos.com/calculator") }).value { ready += 1 } else { ready = 0 }
            if ready == 3 { return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
