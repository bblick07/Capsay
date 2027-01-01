import AppKit

/// Reads the text in the front window, in reading order, on request. It goes to the
/// local model for one answer and is not kept.
enum PageReader {
    struct Page: Sendable { let text: String; let url: String }

    private static let limit = 5200 // characters; fits the model's context with room for the answer
    /// A summary samples the whole page in about 2,000 tokens: the model reads those in a few seconds.
    static let longLimit = 8000
    private static let maxNodes = 12_000
    private static let maxSeconds = 2.0

    /// What is on screen first, then the rest of the page while it fits.
    static func read(pid: pid_t, whole: Bool = false, everything: Bool = false) -> Page? {
        guard let window = AXScanner.window(pid) else { return nil }
        if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.MobileSMS" { return messages(window) }
        let frame = AXScanner.frame(window)
        let names = [kAXRoleAttribute, kAXValueAttribute, kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute, "AXSubrole", kAXURLAttribute, kAXTitleAttribute, kAXDescriptionAttribute] as CFArray
        let deadline = Date().addingTimeInterval(whole ? 3 * maxSeconds : maxSeconds)
        var stack: [(AXUIElement, Bool, Bool)] = [(window, false, false)]
        var pieces: [(text: String, onScreen: Bool, web: Bool, main: Bool)] = []
        var visited = 0, url = ""
        while let (element, inWeb, inMain) = stack.popLast(), visited < (whole ? 4 * maxNodes : maxNodes), Date() < deadline {
            visited += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let v = raw as? [AnyObject], v.count == 9 else { continue }
            let role = v[0] as? String ?? ""
            if v[5] as? String == (kAXSecureTextFieldSubrole as String) { continue } // passwords
            if role == "AXWebArea", url.isEmpty { url = (v[6] as? URL)?.absoluteString ?? v[6] as? String ?? "" }
            let web = inWeb || role == "AXWebArea"
            let main = inMain || v[5] as? String == "AXLandmarkMain"
            if role == "AXStaticText" || (role == "AXTextArea" && !web), let text = v[1] as? String {
                let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !clean.isEmpty { pieces.append((clean, frame.intersects(AXScanner.rectangle(v[3], v[4])), web, main)) }
                continue
            }
            // Words that are only the name of a link, or of a button inside highlighted text: "The next eclipse is an [February 6]".
            if web, (v[2] as? [AXUIElement] ?? []).isEmpty, role == "AXLink" || role == "AXButton" && pieces.last?.text == "[Highlight start]",
               let text = [v[7], v[8]].compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) {
                pieces.append((text.split(whereSeparator: \.isWhitespace).joined(separator: " "), frame.intersects(AXScanner.rectangle(v[3], v[4])), web, main))
                continue
            }
            for child in (v[2] as? [AXUIElement] ?? []).reversed() { stack.append((child, web, main)) } // first child on top
        }
        // On a web page, the browser's own labels are noise.
        let marks: Set<String> = ["[Highlight start]", "[Highlight end]"]
        let body = (pieces.contains { $0.web } ? pieces.filter(\.web) : pieces).filter { !marks.contains($0.text) }
        let text: String
        if whole {
            // In reading order, and only the article when the page says which part that is.
            let main = body.filter(\.main).map(\.text)
            let article = main.reduce(0) { $0 + $1.count } > 1500 ? main : body.map(\.text)
            let all = assemble(trim(article), limit: 40 * longLimit)
            text = everything ? all : spread(all, limit: longLimit)
        } else {
            text = assemble(body.filter(\.onScreen).map(\.text) + body.filter { !$0.onScreen }.map(\.text))
        }
        return text.isEmpty ? nil : Page(text: text, url: url)
    }

    /// Messages, with who wrote each message: bubbles carry no sender, so it comes from the side
    /// they sit on (yours are on the right) and the name shown above a group.
    private static func messages(_ window: AXUIElement) -> Page? {
        struct Item { let role: String; let text: String; let box: CGRect }
        let names = [kAXRoleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute,
                     kAXPositionAttribute, kAXSizeAttribute, "AXSubrole"] as CFArray
        let deadline = Date().addingTimeInterval(maxSeconds)
        var queue = [window], next = 0, items: [Item] = []
        while next < queue.count, next < maxNodes, Date() < deadline {
            let element = queue[next]; next += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let v = raw as? [AnyObject], v.count == 8 else { continue }
            let role = v[0] as? String ?? ""
            if v[7] as? String == (kAXSecureTextFieldSubrole as String) { continue }
            if role == "AXStaticText" || role == "AXTextArea" {
                let text = [v[1], v[2], v[3]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
                let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !clean.isEmpty { items.append(Item(role: role, text: clean, box: AXScanner.rectangle(v[5], v[6]))) }
                continue
            }
            queue += v[4] as? [AXUIElement] ?? []
        }
        let bubbles = items.filter { $0.role == "AXTextArea" }
        guard let paneLeft = bubbles.map(\.box.minX).min() else { return nil }
        let paneRight = AXScanner.frame(window).maxX
        // The conversation list: each row reads "Name, latest message..., pinned".
        let list = items.filter { $0.role == "AXStaticText" && $0.box.maxX < paneLeft && $0.box.height >= 40 }
            .sorted { abs($0.box.minY - $1.box.minY) > 8 ? $0.box.minY < $1.box.minY : $0.box.minX < $1.box.minX }
        var lines = list.isEmpty ? [] : ["Conversation list (name, then the latest message):"] + list.map { "- " + $0.text }
        lines.append("")
        lines.append("Open conversation (\"Me\" is the user):")
        var sender = "Them"
        let date = #"(?i)\b(?:today|yesterday|mon|tue|wed|thu|fri|sat|sun|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\w*\b.*\d|\d{1,2}:\d{2}"#
        for item in items.filter({ $0.box.minX >= paneLeft - 60 }).sorted(by: { $0.box.minY < $1.box.minY }) {
            if item.role == "AXTextArea" {
                let mine = item.box.minX > paneLeft + 20 && item.box.maxX > paneRight - 60
                lines.append("\(mine ? "Me" : sender): \(item.text)")
            } else if item.text.range(of: date, options: .regularExpression) != nil {
                lines.append("[\(item.text)]")
            } else if item.box.height < 30 {
                sender = item.text // the name over a group of their messages
            }
        }
        let text = String(lines.joined(separator: "\n").suffix(limit))
        return Page(text: text, url: "")
    }

    /// Without the reference list and what follows it, and without long passages a second time
    /// (some browsers hand over the whole page twice).
    static func trim(_ pieces: [String]) -> [String] {
        var before = 0, seen = Set<String>(), out: [String] = []
        for piece in pieces {
            if piece == "References", before > 3000 { break }
            if piece.count >= 40, !seen.insert(piece).inserted { continue }
            before += piece.count
            out.append(piece)
        }
        return out
    }

    /// The opening, which says what it is, then the start of each of twelve equal stretches of the
    /// rest, from a sentence on, so the end is covered too.
    static func spread(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let all = Array(text), head = limit / 4, stretch = (all.count - head) / 12, take = (limit - head) / 12 - 3
        return ([String(all[..<head])] + (0..<12).map { i in
            var start = head + i * stretch
            if let dot = all[start ..< start + max(0, stretch - take)].firstIndex(of: ".") { start = dot + 1 }
            return String(all[start ..< start + take]).trimmingCharacters(in: .whitespacesAndNewlines)
        }).joined(separator: "\n…\n")
    }

    /// Joins fragments, dropping immediate repeats and stopping at the limit.
    static func assemble(_ pieces: [String], limit: Int = limit) -> String {
        var out = "", last = ""
        for piece in pieces where piece != last {
            if out.count + piece.count + 1 > limit { break }
            out += (out.isEmpty ? "" : piece.count > 28 || last.count > 28 ? "\n" : " ") + piece
            last = piece
        }
        return out
    }
}
