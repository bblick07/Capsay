import AppKit
import Carbon

/// Posts keyboard and mouse events. Every event is tagged so Capsay's own key
/// listener ignores it (an injected Esc must not close the panel).
enum InputInjector {
    static let tag: Int64 = 0x4341_5053_4159
    /// When Capsay last posted an event, so a watcher can tell its own pointer moves from the person's.
    nonisolated(unsafe) static var lastPosted = Date.distantPast

    /// Bumped when a task is paused or stopped.
    nonisolated(unsafe) static var holds = 0
    /// `holds` as it was when the current task step was chosen; nil outside a task.
    @TaskLocal static var since: Int?

    struct Held: LocalizedError { var errorDescription: String? { "Paused before doing it" } }

    /// The step under way was paused or stopped, so it must not touch anything more.
    static var interrupted: Bool { Task.isCancelled || (since.map { $0 != holds } ?? false) }

    static func check() throws {
        try Task.checkCancellation()
        if interrupted { throw Held() }
    }

    private static func source() -> CGEventSource? { CGEventSource(stateID: .privateState) }

    private static func post(_ event: CGEvent?, flags: CGEventFlags = []) {
        guard let event else { return }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        lastPosted = Date()
        event.post(tap: .cghidEventTap)
    }

    /// Where the person's pointer is, to be handed back after a task step borrows it. Outside a task
    /// ("click Save"), the pointer stays where it was sent.
    static func home() -> CGPoint? { since == nil ? nil : CGEvent(source: nil)?.location }

    /// Not after a pause or stop: the person has the mouse then, and it must not jump.
    private static func putBack(_ home: CGPoint?) {
        guard let home, !interrupted else { return }
        post(CGEvent(mouseEventSource: source(), mouseType: .mouseMoved, mouseCursorPosition: home, mouseButton: .left))
    }

    /// Moves the pointer there smoothly, so the person can follow what is happening.
    static func glide(to point: CGPoint) async {
        let source = source()
        let start = CGEvent(source: nil)?.location ?? point
        let distance = hypot(point.x - start.x, point.y - start.y)
        let pace = PointerSpeed.current.pace
        let steps = distance < 4 || pace.pause == .zero ? 1 : min(pace.most, max(pace.least, Int(distance / pace.pointsPerStep)))
        for i in 1...steps {
            if interrupted { return }
            let t = Double(i) / Double(steps)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let p = CGPoint(x: start.x + (point.x - start.x) * eased, y: start.y + (point.y - start.y) * eased)
            post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
            if steps > 1 { try? await Task.sleep(for: pace.pause) }
        }
    }

    /// Scrolls whatever is under `point` by a screenful, give or take.
    static func scroll(at point: CGPoint, down: Bool) async {
        let home = home()
        defer { putBack(home) }
        await glide(to: point)
        for _ in 0..<5 {
            if interrupted { return }
            post(CGEvent(scrollWheelEvent2Source: source(), units: .line, wheelCount: 1, wheel1: down ? -3 : 3, wheel2: 0, wheel3: 0))
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    static func type(_ text: String, oneByOne: Bool = false) async throws {
        let source = source()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            try check()
            if line.offset > 0 { press(CGKeyCode(kVK_Return), []) }
            var units = Array(line.element.utf16)[...]
            while !units.isEmpty {
                try check()
                var n = min(oneByOne ? 1 : 16, units.count)
                // Do not split a surrogate pair between two events.
                if n < units.count, n > 1, UTF16.isLeadSurrogate(units[units.startIndex + n - 1]) { n -= 1 }
                let chunk = Array(units.prefix(n))
                units = units.dropFirst(n)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(event)
                }
                try await Task.sleep(for: .milliseconds(6))
            }
        }
    }

    @MainActor static func press(_ shortcut: Shortcut) -> Bool {
        let named: [String: Int] = [
            "enter": kVK_Return, "escape": kVK_Escape, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "up": kVK_UpArrow,
            "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "home": kVK_Home, "end": kVK_End]
        let code = named[shortcut.key].map { CGKeyCode($0) }
            ?? PasteManager.keyCode(for: shortcut.key, command: shortcut.modifiers.contains("cmd"))
        guard let code else { return false }
        var flags: CGEventFlags = []
        if shortcut.modifiers.contains("cmd") { flags.insert(.maskCommand) }
        if shortcut.modifiers.contains("shift") { flags.insert(.maskShift) }
        if shortcut.modifiers.contains("option") { flags.insert(.maskAlternate) }
        if shortcut.modifiers.contains("ctrl") { flags.insert(.maskControl) }
        // The app switcher acts when Command is let go, so Command has to be pressed for real.
        let holdsCommand = shortcut.key == "tab" && flags.contains(.maskCommand)
        if holdsCommand { post(CGEvent(keyboardEventSource: source(), virtualKey: CGKeyCode(kVK_Command), keyDown: true), flags: .maskCommand) }
        press(code, flags)
        if holdsCommand { post(CGEvent(keyboardEventSource: source(), virtualKey: CGKeyCode(kVK_Command), keyDown: false)) }
        return true
    }

    private static func press(_ code: CGKeyCode, _ flags: CGEventFlags) {
        for down in [true, false] { post(CGEvent(keyboardEventSource: source(), virtualKey: code, keyDown: down), flags: flags) }
    }

    static func click(_ point: CGPoint) async throws {
        let source = source()
        let home = home()
        defer { putBack(home) }
        await glide(to: point)
        try check()
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        try? await Task.sleep(for: .milliseconds(40)) // let hover states settle
        try check() // the last moment to hold back: once the button is down it has to come up
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            post(event)
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}

/// How the pointer moves when Capsay drives it: slow enough to follow, or straight there.
enum PointerSpeed: String, CaseIterable, Identifiable {
    case slow, normal, fast, instant
    var id: String { rawValue }

    static var current: PointerSpeed { PointerSpeed(rawValue: UserDefaults.standard.string(forKey: "pointerSpeed") ?? "") ?? .normal }

    var title: String { rawValue.capitalized }

    /// Pause between moves, travel per move, and the fewest and most moves.
    var pace: (pause: Duration, pointsPerStep: Double, least: Int, most: Int) {
        switch self {
        case .slow: return (.milliseconds(20), 25, 10, 40)
        case .normal: return (.milliseconds(12), 40, 6, 24)
        case .fast: return (.milliseconds(6), 90, 3, 10)
        case .instant: return (.zero, 1, 1, 1)
        }
    }
}
