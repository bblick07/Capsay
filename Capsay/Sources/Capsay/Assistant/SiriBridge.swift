import AppKit
import Carbon

/// Hands a request to Siri. Siri has no API for this, so it is opened and the words are
/// typed into its own box (System Settings > Type to Siri). Nothing is typed unless the
/// keyboard focus is verifiably inside Siri.
@MainActor
enum SiriBridge {
    enum Failure: LocalizedError {
        case unavailable, noTextBox, lostFocus, permission
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Siri didn't open. Check that it's on in System Settings."
            case .noTextBox: return "Siri opened, but Type to Siri is off. Turn it on in System Settings > Siri, or just say it to Siri now."
            case .lostFocus: return "Siri lost focus, so I didn't send that."
            case .permission: return "Capsay needs Accessibility permission."
            }
        }
    }

    private static let owners: Set<String> = ["com.apple.Siri", "com.apple.siri.launcher", "com.apple.SiriNCService"]

    static func send(_ words: String) async throws -> String {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        let url = URL(fileURLWithPath: "/System/Applications/Siri.app")
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        guard (try? await NSWorkspace.shared.openApplication(at: url, configuration: options)) != nil else { throw Failure.unavailable }

        var field = Focus.none
        for _ in 0..<45 {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(80))
            field = focus()
            if case .text = field { break }
        }
        guard case .text(let before) = field else {
            if case .other = field { throw Failure.noTextBox }
            throw Failure.unavailable
        }
        // An old draft would be sent along with the request.
        if !before.isEmpty {
            _ = InputInjector.press(Shortcut(["cmd", "a"])!)
            try await Task.sleep(for: .milliseconds(80))
        }
        guard case .text = focus() else { throw Failure.lostFocus }
        try await InputInjector.type(words)
        try await Task.sleep(for: .milliseconds(150))
        guard case .text(let typed) = focus() else { throw Failure.lostFocus }
        // Some versions do not report the box's contents; if they do, they must match.
        guard typed.isEmpty || typed == before || ClickTarget.normalize(typed) == ClickTarget.normalize(words) else { throw Failure.lostFocus }
        guard InputInjector.press(Shortcut(["enter"])!) else { throw Failure.lostFocus }
        return "Asked Siri: \(ActionPolicy.brief(words))"
    }

    private enum Focus { case none, other, text(String) }

    /// Where the keyboard is, if it is in Siri.
    private static func focus() -> Focus {
        guard !IsSecureEventInputEnabled() else { return .none }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        guard let element = AXScanner.element(system, kAXFocusedUIElementAttribute) else { return siriIsFront ? .other : .none }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              // Siri's box is drawn by Notification Center, whose own fields count only while Siri is in front.
              owners.contains(id) || (id == "com.apple.notificationcenterui" && siriIsFront)
        else { return siriIsFront ? .other : .none }
        guard ActionPolicy.isTextRole(AXScanner.string(element, kAXRoleAttribute)),
              AXScanner.string(element, kAXSubroleAttribute) != (kAXSecureTextFieldSubrole as String) else { return .other }
        // An empty box reports a couple of invisible characters.
        let value = (AXScanner.string(element, kAXValueAttribute) ?? "").filter { $0.isLetter || $0.isNumber || $0.isPunctuation || $0 == " " }
        return .text(value.trimmingCharacters(in: .whitespaces))
    }

    private static var siriIsFront: Bool { owners.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") }
}
