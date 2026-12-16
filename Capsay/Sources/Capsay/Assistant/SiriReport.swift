import AppKit
import Carbon

/// `Capsay --siri-report <output file>`: opens Siri and records which process holds the keyboard
/// focus and what kind of element it is. Types nothing and records no text.
enum SiriReport {
    static func run(_ arguments: [String]) -> Int32 {
        guard let i = arguments.firstIndex(of: "--siri-report"), arguments.count > i + 1 else { return 2 }
        var lines = ["trusted \(AXIsProcessTrusted())"]
        func owner(_ pid: pid_t) -> String {
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid) (no bundle)"
        }
        func describe(_ e: AXUIElement?) -> String {
            guard let e else { return "none" }
            var pid: pid_t = 0
            AXUIElementGetPid(e, &pid)
            return "\(AXScanner.string(e, kAXRoleAttribute) ?? "?")/\(AXScanner.string(e, kAXSubroleAttribute) ?? "-") owner \(owner(pid)), value length \((AXScanner.value(e, kAXValueAttribute) as? String)?.count ?? -1)"
        }
        func look(_ label: String) {
            let system = AXUIElementCreateSystemWide()
            lines.append("\(label): front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-") secure \(IsSecureEventInputEnabled())")
            lines.append("  system focus: \(describe(AXScanner.element(system, kAXFocusedUIElementAttribute)))")
            lines.append("  focused app: \(describe(AXScanner.element(system, kAXFocusedApplicationAttribute)))")
            for app in NSWorkspace.shared.runningApplications where ["siri", "spotlight", "assistant"].contains(where: { (app.bundleIdentifier ?? "").lowercased().contains($0) }) {
                let root = AXScanner.root(app.processIdentifier)
                let windows = AXScanner.value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
                lines.append("  \(app.bundleIdentifier!) active \(app.isActive) windows \(windows.count) focus: \(describe(AXScanner.element(root, kAXFocusedUIElementAttribute)))")
                var queue = windows, next = 0, roles: [String: Int] = [:]
                while next < queue.count, next < 400 {
                    roles[AXScanner.string(queue[next], kAXRoleAttribute) ?? "?", default: 0] += 1
                    queue += AXScanner.value(queue[next], kAXChildrenAttribute) as? [AXUIElement] ?? []
                    next += 1
                }
                if !roles.isEmpty { lines.append("    " + roles.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) }
            }
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            for w in list where ((w[kCGWindowOwnerName as String] as? String) ?? "").lowercased().contains("siri") || ((w[kCGWindowOwnerName as String] as? String) ?? "").contains("Spotlight") {
                lines.append("  window owner \(w[kCGWindowOwnerName as String] ?? "") layer \(w[kCGWindowLayer as String] ?? "") bounds \((w[kCGWindowBounds as String] as? NSDictionary).map { "\($0["Width"] ?? 0)x\($0["Height"] ?? 0)" } ?? "")")
            }
        }
        look("before")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Siri.app"), configuration: config)
        for t in [0.5, 1.0, 1.5] { RunLoop.main.run(until: Date() + 0.5); look("after \(t)s") }
        try? lines.joined(separator: "\n").write(toFile: arguments[i + 1], atomically: true, encoding: .utf8)
        return 0
    }
}
