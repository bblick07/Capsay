import AppKit

/// Whether dictated text needs a space in front of it.
enum SmartSpace {
    /// What is known about the text before the cursor.
    enum Before: Equatable {
        case text(String)  // the last character or two
        case start         // nothing before it
        case unknown
    }

    /// What was last typed or pasted, when an app does not reveal its text. Never the text itself.
    enum LastInput: Equatable { case text, space, other }

    static func prefix(for dictated: String, before: Before, last: LastInput) -> String {
        guard let first = dictated.first, !first.isWhitespace, !",.!?;:)]}%…’".contains(first) else { return "" }
        switch before {
        case .text(let t): return needsSpace(after: t) ? " " : ""
        case .start: return ""
        case .unknown: return last == .text ? " " : ""
        }
    }

    private static func needsSpace(after t: String) -> Bool {
        guard let c = t.last else { return false }
        if c.isWhitespace || c.isNewline || "([{“‘/\\@#$-–—_~`<=|\u{200B}\u{FFFC}".contains(c) { return false }
        if c == "\"" || c == "'" {
            // A straight quote opens when it follows a space or starts the text; otherwise it closes.
            guard let p = t.dropLast().last else { return false }
            return !(p.isWhitespace || "([{".contains(p))
        }
        return true
    }

    /// Reads up to two characters before the cursor in the app in front.
    static func read(pid: pid_t, isBrowser: Bool) -> Before {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let field = AXScanner.element(app, kAXFocusedUIElementAttribute) else { return .unknown }
        AXUIElementSetMessagingTimeout(field, 0.15)
        guard AXScanner.string(field, kAXSubroleAttribute) != (kAXSecureTextFieldSubrole as String),
              let raw = AXScanner.value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return .unknown }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0 else { return .unknown }
        // Web editors such as Google Docs report an empty box whatever it holds.
        if range.location == 0 { return isBrowser ? .unknown : .start }
        let n = min(2, range.location)
        var wanted = CFRange(location: range.location - n, length: n)
        if let parameter = AXValueCreate(.cfRange, &wanted) {
            var out: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, parameter, &out) == .success,
               let text = out as? String, !text.isEmpty { return .text(text) }
        }
        guard let whole = AXScanner.string(field, kAXValueAttribute) as NSString?, whole.length >= range.location, whole.length < 400_000 else { return .unknown }
        return .text(whole.substring(with: NSRange(location: range.location - n, length: n)))
    }
}
