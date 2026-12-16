import AppKit

/// `Capsay --ax-report <bundle id> <output file> [label ...]`: how much of an app's window
/// Accessibility exposes. Writes counts, roles and timings only; never any text from the app.
enum AXReport {
    static func run(_ arguments: [String]) -> Int32 {
        guard let i = arguments.firstIndex(of: "--ax-report"), arguments.count > i + 2 else { return 2 }
        let bundle = arguments[i + 1], output = arguments[i + 2], labels = Array(arguments.dropFirst(i + 3))
        var lines = ["trusted: \(AXIsProcessTrusted())"]
        defer { try? lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8) }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { lines.append("not running"); return 1 }
        let pid = app.processIdentifier
        lines.append("chromium: \(AXScanner.isChromium(app)) window: \(AXScanner.window(pid) != nil)")
        func survey(_ name: String) {
            guard let window = AXScanner.window(pid) else { return lines.append("\(name): no window") }
            let began = Date()
            var queue = [window], next = 0, roles: [String: Int] = [:], depthWeb = 0
            while next < queue.count, next < 40_000, Date().timeIntervalSince(began) < 12 {
                let e = queue[next]; next += 1
                let role = AXScanner.string(e, kAXRoleAttribute) ?? "?"
                roles[role, default: 0] += 1
                if role == "AXWebArea" { depthWeb += 1 }
                queue += AXScanner.value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            lines.append(String(format: "%@: %d nodes, %d web areas, %.2f s, queue left %d", name, next, depthWeb, Date().timeIntervalSince(began), queue.count - next))
            lines.append("  " + roles.sorted { $0.value > $1.value }.prefix(14).map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        survey("as is")
        AXScanner.exposeWebContent(pid)
        Thread.sleep(forTimeInterval: 1.5)
        survey("AXManualAccessibility")
        AXScanner.exposeWebContent(pid, enhanced: true)
        Thread.sleep(forTimeInterval: 2)
        survey("AXEnhancedUserInterface")
        if let window = AXScanner.window(pid) {
            let f = AXScanner.frame(window)
            lines.append(String(format: "window %.0f,%.0f %.0fx%.0f", f.minX, f.minY, f.width, f.height))
            var queue = [window], next = 0
            while next < queue.count, next < 8000 {
                let e = queue[next]; next += 1
                if AXScanner.string(e, kAXRoleAttribute) == "AXWebArea" { let b = AXScanner.frame(e); lines.append(String(format: "web area %.0f,%.0f %.0fx%.0f", b.minX, b.minY, b.width, b.height)) }
                queue += AXScanner.value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
        }
        for item in labels where !item.hasPrefix("has:") {
            // "label=expected": says whether what was found contains the expected words, without showing it.
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            let began = Date()
            let r = AXScanner.find(parts[0], pid: pid)
            let ok = parts.count > 1 ? " expected: \(r.match.map { ClickTarget.normalize($0.text).contains(ClickTarget.normalize(parts[1])) } ?? false)" : ""
            let box = r.match.map { AXScanner.frame($0.element) } ?? .zero
            lines.append(String(format: "find \"%@\": %@ at %.0f,%.0f %.0fx%.0f, %.2f s%@", parts[0], r.match.map { "\($0.role) rank \($0.rank)" } ?? "none", box.minX, box.minY, box.width, box.height, Date().timeIntervalSince(began), ok))
        }
        let began = Date()
        if let page = PageReader.read(pid: pid) {
            lines.append(String(format: "read: %d characters, %.2f s, web %@, google results %@", page.text.count, Date().timeIntervalSince(began), page.url.isEmpty ? "no" : "yes", page.url.contains("google.com/search") ? "yes" : "no"))
            let probes = labels.filter { $0.hasPrefix("has:") }.map { String($0.dropFirst(4)) }
            for probe in probes { lines.append("  contains \"\(probe)\": \(page.text.contains(probe)) at \(page.text.range(of: probe).map { page.text.distance(from: page.text.startIndex, to: $0.lowerBound) } ?? -1)") }
        } else { lines.append("read: nothing") }
        AXScanner.endEnhanced(pid)
        return 0
    }
}
