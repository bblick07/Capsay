import AppKit
import ApplicationServices

/// Finds controls through the Accessibility tree. Nothing it reads is sent to a
/// model, logged or kept; it is only compared with the label the user said.
enum AXScanner {
    struct Match {
        let element: AXUIElement
        let role: String
        let text: String // every label of the element
        let display: String
        let rank: Int
        var untitled = false // no video on the page has a title yet, so this may be an ad that loaded first
        var isVideo = false // a link that only plays something, whatever its title says
    }

    struct Focus {
        var role: String?
        var isSecure = false
        var isSearch = false
    }

    private static let clickable: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXTextArea", "AXComboBox", "AXSearchField", "AXTab", "AXDisclosureTriangle", "AXSwitch", "AXMenuBarItem"]
    private static let maxNodes = 8000
    private static let maxSeconds = 1.5

    /// Chromium builds its accessibility tree only when asked.
    nonisolated(unsafe) private static var chromiumCache: [String: Bool] = [:]
    private static let cacheLock = NSLock()

    static func isChromium(_ app: NSRunningApplication) -> Bool {
        let key = app.bundleURL?.path ?? ""
        cacheLock.lock(); let known = chromiumCache[key]; cacheLock.unlock()
        if let known { return known }
        let result = checkChromium(app)
        cacheLock.lock(); chromiumCache[key] = result; cacheLock.unlock()
        return result
    }

    private static func checkChromium(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("Contents/Frameworks").path)
        else { return false }
        let engines = ["Electron Framework", "Opera Framework", "Google Chrome Framework", "Chromium Framework", "Microsoft Edge Framework",
                       "Brave Browser Framework", "Vivaldi Framework", "ArcCore", "Chrome Framework"]
        return names.contains { name in engines.contains { name.hasPrefix($0) } }
    }

    static func isBrowser(_ app: NSRunningApplication) -> Bool {
        isChromium(app) || ["com.apple.Safari", "org.mozilla.firefox"].contains(app.bundleIdentifier ?? "")
    }

    /// A page's headings in reading order, the short ones ("Politics", "Sign up") left out.
    static func headlines(pid: pid_t, most: Int = 12) -> [String] {
        guard let window = window(pid) else { return [] }
        var stack: [(AXUIElement, Bool)] = [(window, false)], found: [String] = [], both: [String] = [], visited = 0
        let deadline = Date().addingTimeInterval(2)
        while let (at, inWeb) = stack.popLast(), found.count < most, visited < 9000, Date() < deadline {
            visited += 1
            let role = string(at, kAXRoleAttribute) ?? "", below = children(at)
            if inWeb, role == "AXHeading" || role == "AXLink" {
                let own = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { string(at, $0) }.first { !$0.isEmpty }
                let text = (own ?? innerText(below, depth: 4).joined(separator: " ")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if role == "AXLink" { // some news sites mark no headings: there, the long links are the stories
                    if text.split(separator: " ").count >= 6, text.count < 220, both.count < most, !both.contains(text) { both.append(text) }
                    if own != nil || below.isEmpty { continue }
                } else {
                    if text.split(separator: " ").count >= 4, text.count < 220, !found.contains(text) {
                        found.append(text)
                        if both.count < most, !both.contains(text) { both.append(text) }
                    }
                    continue
                }
            }
            stack.append(contentsOf: below.reversed().map { ($0, inWeb || role == "AXWebArea") })
        }
        return found.count < 5 ? both : found
    }

    static func root(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.6)
        return element
    }

    static func exposeWebContent(_ pid: pid_t, enhanced: Bool = false) {
        let app = root(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
    }

    static func endEnhanced(_ pid: pid_t) {
        AXUIElementSetAttributeValue(root(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
    }

    static func focus(_ pid: pid_t) -> Focus {
        var focus = Focus()
        if let element = element(root(pid), kAXFocusedUIElementAttribute) {
            focus.role = string(element, kAXRoleAttribute)
            focus.isSecure = string(element, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
            focus.isSearch = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].contains { string(element, $0)?.lowercased().hasPrefix("search") == true }
        }
        return focus
    }

    /// What is in the text field being typed in; nil when the focus is anywhere else.
    static func focusedText(_ pid: pid_t) -> String? {
        guard let element = element(root(pid), kAXFocusedUIElementAttribute), ActionPolicy.isTextRole(string(element, kAXRoleAttribute)) else { return nil }
        return value(element, kAXValueAttribute) as? String
    }

    static func window(_ pid: pid_t) -> AXUIElement? {
        let app = root(pid)
        return element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
            ?? (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    /// Best control for `label` in the active window, then in the menu bar (whole-title matches only).
    static func find(_ label: String, pid: pid_t) -> (match: Match?, sawWebContent: Bool) {
        let target = ClickTarget(label)
        var sawWeb = false
        if let window = window(pid) {
            let nodes = collect(window, sawWeb: &sawWeb)
            if let match = choose(target, from: nodes, window: frame(window), hasWeb: sawWeb) { return (match, sawWeb) }
        }
        if target.kind == .label, let bar = element(root(pid), kAXMenuBarAttribute) {
            var ignored = false
            if let node = collect(bar, sawWeb: &ignored).first(where: { n in n.labels.contains { l in target.wanted.contains { ClickTarget.rank(l, $0) == 0 } } }) {
                return (Match(element: node.element, role: node.role, text: node.labels.joined(separator: " | "), display: node.labels[0], rank: 0), sawWeb)
            }
        }
        return (nil, sawWeb)
    }

    /// The visible controls in the front window, in reading order, for the task loop.
    static func controls(pid: pid_t, limit: Int) -> (window: CGRect, nodes: [Node]) {
        var sawWeb = false
        guard let window = window(pid) else { return (.zero, []) }
        let frame = frame(window)
        var seen = Set<String>()
        let visible = collect(window, sawWeb: &sawWeb).filter { n in
            guard n.box.width >= 4, n.box.height >= 4, frame.contains(CGPoint(x: n.box.midX, y: n.box.midY)) else { return false }
            let key = "\(n.labels[0])|\(Int(n.box.midX / 8))|\(Int(n.box.midY / 8))"
            return seen.insert(key).inserted
        }
        let ordered = visible.sorted { a, b in
            let rowA = Int(a.box.minY / 12), rowB = Int(b.box.minY / 12)
            return rowA != rowB ? rowA < rowB : a.box.minX < b.box.minX
        }
        return (frame, Array(ordered.prefix(limit)))
    }

    /// Labels of the buttons on the page in front.
    static func webButtonLabels(pid: pid_t) -> [String] {
        var sawWeb = false
        guard let window = window(pid) else { return [] }
        return collect(window, sawWeb: &sawWeb).filter { $0.inWeb && $0.role == "AXButton" }.flatMap(\.labels)
    }

    static func isEnhanced(_ pid: pid_t) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root(pid), "AXEnhancedUserInterface" as CFString, &value) == .success else { return false }
        return (value as? Bool) == true
    }

    struct Node {
        let element: AXUIElement
        let role: String
        let labels: [String]
        let box: CGRect
        let url: String?
        let inWeb: Bool
        let inHeading: Bool
        let order: Int
        /// What a field holds, and whether it has the keyboard focus (task snapshots only).
        var value: String? = nil
        var focused = false
    }

    /// What a task step sees: the visible controls, the visible text, the page address.
    struct Snapshot {
        var window = CGRect.zero
        var controls: [Node] = []
        var text = ""
        var url = ""
        var visited = 0
        var moreBelow = false
        var moreAbove = false
        var title = ""
        /// The visible text in pieces, in reading order, so a task can keep the parts that matter.
        var pieces: [String] = []
    }

    /// One pass over the front window for a task step: controls and text together, in reading
    /// order, skipping whatever is scrolled out of view (most of a long page), within `seconds`.
    /// Two separate passes used to cost up to 3.5 s on a big page; apps answer one request at a time.
    static func snapshot(pid: pid_t, controlLimit: Int = 30, textLimit: Int = 600, seconds: Double = 0.35, maxVisited: Int = 3000,
                         browser: Bool = false, rows: Bool = false) -> Snapshot {
        var shot = Snapshot()
        guard let window = window(pid) else { return shot }
        let frame = frame(window)
        shot.window = frame
        shot.title = string(window, kAXTitleAttribute) ?? ""
        // A little beyond the window, so a control half in view still counts.
        let visible = frame.insetBy(dx: -40, dy: -40)
        let names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute,
                     kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXURLAttribute, "AXSubrole",
                     kAXValueAttribute, kAXFocusedAttribute] as CFArray
        let deadline = Date().addingTimeInterval(seconds)
        var stack: [(AXUIElement, Bool)] = [(window, false)]
        var webText: [String] = [], appText: [String] = [], textCount = 0
        var nodes: [Node] = []
        while let (element, inWeb) = stack.popLast(), shot.visited < maxVisited, Date() < deadline {
            shot.visited += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let v = raw as? [AnyObject], v.count == 13 else { continue }
            let role = v[0] as? String ?? ""
            let box = rect(v[6], v[7])
            // Off screen: skip it and everything inside it.
            if box.width > 0, box.height > 0, !box.intersects(visible) {
                if box.minY >= visible.maxY { shot.moreBelow = true } else if box.maxY <= visible.minY { shot.moreAbove = true }
                continue
            }
            if v[10] as? String == (kAXSecureTextFieldSubrole as String) && clickable.contains(role) {
                nodes.append(Node(element: element, role: role, labels: ["password field"], box: box, url: nil, inWeb: inWeb, inHeading: false, order: shot.visited))
                continue // never read what is in it
            }
            let web = inWeb || role == "AXWebArea"
            if role == "AXWebArea", shot.url.isEmpty { shot.url = (v[9] as? URL)?.absoluteString ?? v[9] as? String ?? "" }
            if role == "AXStaticText" {
                let text = ([v[11], v[1], v[2]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "")
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !text.isEmpty, textCount < textLimit * 6 {
                    if web { webText.append(text) } else { appText.append(text) }
                    textCount += text.count
                }
                if !web, !rows, let row = listRow(Array(v.prefix(12))) {
                    nodes.append(Node(element: element, role: role, labels: [row], box: box, url: nil, inWeb: false, inHeading: false, order: shot.visited))
                }
                continue
            }
            let children = v[5] as? [AXUIElement] ?? []
            for child in children.reversed() { stack.append((child, web)) } // first child on top: reading order
            // Sidebars and lists (System Settings, Mail, Finder): a row is clicked, but says so nowhere.
            if rows, !web, role == "AXRow", box.width >= 4, box.height >= 4 {
                let words = innerText(children, depth: 4, pictures: false)
                let name = (words.isEmpty ? innerText(children, depth: 4) : words).joined(separator: ", ")
                if !name.isEmpty { nodes.append(Node(element: element, role: role, labels: [String(name.prefix(60))], box: box, url: nil, inWeb: false, inHeading: false, order: shot.visited)) }
                continue
            }
            guard clickable.contains(role), (v[8] as? Bool) != false, box.width >= 4, box.height >= 4 else { continue }
            var labels = [v[1], v[2], v[3], v[4]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            if labels.isEmpty { labels = innerText(children, depth: 2) }
            if v[10] as? String == "AXSearchField" { labels.append("search") }
            let fieldValue = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) ? v[11] as? String : nil
            if labels.isEmpty, fieldValue == nil { continue }
            if labels.isEmpty { labels = ["text field"] }
            let url = (v[9] as? URL)?.absoluteString ?? v[9] as? String
            var node = Node(element: element, role: role, labels: labels, box: box, url: url, inWeb: web, inHeading: false, order: shot.visited)
            node.value = fieldValue.map { String($0.prefix(80)) }
            node.focused = (v[12] as? Bool) == true
            nodes.append(node)
        }
        var seen = Set<String>()
        let onScreen = nodes.filter { n in
            frame.contains(CGPoint(x: n.box.midX, y: n.box.midY))
                && seen.insert("\(n.labels[0])|\(Int(n.box.midX / 8))|\(Int(n.box.midY / 8))").inserted
        }.sorted { a, b in
            let rowA = Int(a.box.minY / 12), rowB = Int(b.box.minY / 12)
            return rowA != rowB ? rowA < rowB : a.box.minX < b.box.minX
        }
        // On a web page, the page's own controls come first; the browser's tabs and toolbar fill
        // whatever room is left (a task opens pages with open_url, not by clicking tabs).
        // A browser's tabs are never offered: the task changes pages with open_url, and right after a
        // page opens they were all the model could see, so it clicked the tab it was already on.
        let page = onScreen.filter(\.inWeb)
        let chrome = onScreen.filter { !$0.inWeb && !(browser && ["AXRadioButton", "AXTab"].contains($0.role)) }
        shot.controls = Array((page.isEmpty ? chrome : page + chrome).prefix(controlLimit))
        // On a web page, the browser's own labels are noise.
        let body = webText.isEmpty ? appText : webText
        shot.pieces = body
        shot.text = String(body.joined(separator: " ").prefix(textLimit))
        return shot
    }

    /// A cheap picture of the window's structure, for telling when it has stopped changing:
    /// its title, address, focus, loading progress and the shape of the first few hundred elements.
    static func fingerprint(pid: pid_t, maxVisited: Int = 250) -> Int {
        guard let window = window(pid) else { return 0 }
        var hasher = Hasher()
        hasher.combine(string(window, kAXTitleAttribute))
        if let focused = element(root(pid), kAXFocusedUIElementAttribute) {
            hasher.combine(string(focused, kAXRoleAttribute))
            hasher.combine(value(focused, kAXValueAttribute) as? String)
        }
        let names = [kAXRoleAttribute, kAXChildrenAttribute, kAXURLAttribute, "AXLoadingProgress", kAXValueAttribute] as CFArray
        var queue = [window], next = 0
        while next < queue.count, next < maxVisited {
            let element = queue[next]; next += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let v = raw as? [AnyObject], v.count == 5 else { continue }
            let role = v[0] as? String ?? ""
            hasher.combine(role)
            if role == "AXWebArea" {
                hasher.combine((v[2] as? URL)?.absoluteString ?? v[2] as? String)
                hasher.combine((v[3] as? NSNumber)?.doubleValue)
            }
            if role == "AXStaticText" { hasher.combine(v[4] as? String) }
            let children = v[1] as? [AXUIElement] ?? []
            hasher.combine(children.count)
            queue += children
        }
        return hasher.finalize()
    }

    /// The address of the page in the front window, or "".
    static func pageURL(pid: pid_t) -> String {
        guard let window = window(pid) else { return "" }
        let names = [kAXRoleAttribute, kAXChildrenAttribute, kAXURLAttribute] as CFArray
        var queue = [window], next = 0
        while next < queue.count, next < 1500 {
            var raw: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(queue[next], names, AXCopyMultipleAttributeOptions(), &raw)
            next += 1
            guard status == .success, let v = raw as? [AnyObject], v.count == 3 else { continue }
            if v[0] as? String == "AXWebArea", let url = (v[2] as? URL)?.absoluteString ?? v[2] as? String, !url.isEmpty { return url }
            queue += v[1] as? [AXUIElement] ?? []
        }
        return ""
    }

    /// Whether the cursor is in a text field that belongs to the web page, not to the browser.
    static func isInPageField(pid: pid_t) -> Bool {
        guard let focused = element(root(pid), kAXFocusedUIElementAttribute), ActionPolicy.isTextRole(string(focused, kAXRoleAttribute) ?? "") else { return false }
        var at = element(focused, kAXParentAttribute)
        for _ in 0..<60 {
            guard let here = at else { return false }
            if string(here, kAXRoleAttribute) == "AXWebArea" { return true }
            at = element(here, kAXParentAttribute)
        }
        return false
    }

    /// The name a page gives a field, or the text of the label it points at.
    private static func fieldName(_ field: AXUIElement) -> String {
        for name in [kAXTitleAttribute, kAXDescriptionAttribute] { if let s = string(field, name), !s.isEmpty { return s } }
        guard let label = element(field, kAXTitleUIElementAttribute) else { return "" }
        for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] { if let s = string(label, name), !s.isEmpty { return s } }
        return innerText(children(label), depth: 3).joined(separator: " ")
    }

    private static func children(_ of: AXUIElement) -> [AXUIElement] { value(of, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

    /// The line of the calculator the cursor is in, as Desmos reads it out; nil when it is in none.
    static func graphLine(pid: pid_t) -> String? {
        guard isInPageField(pid: pid), let field = element(root(pid), kAXFocusedUIElementAttribute) else { return nil }
        let name = fieldName(field)
        return GraphChange.line(name) == nil ? nil : name
    }

    /// Whether the text field in use has `text` right before its cursor, with nothing selected.
    static func isBeforeCursor(_ text: String, pid: pid_t) -> Bool {
        guard let field = element(root(pid), kAXFocusedUIElementAttribute), let held = string(field, kAXValueAttribute) as NSString?,
              let raw = value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.length == 0, range.location <= held.length else { return false }
        return !text.isEmpty && held.substring(to: range.location).hasSuffix(text)
    }

    static func enter(_ field: AXUIElement) -> Bool { AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success }

    /// Every line of the calculator, from the top.
    static func graphLines(pid: pid_t) -> [(name: String, field: AXUIElement)] {
        guard let window = window(pid) else { return [] }
        let deadline = Date().addingTimeInterval(2)
        var queue = [(window, false)], next = 0, found: [(String, AXUIElement)] = []
        while next < queue.count, next < 6000, Date() < deadline {
            let (at, inWeb) = queue[next]
            next += 1
            let role = string(at, kAXRoleAttribute) ?? ""
            if inWeb, ActionPolicy.isTextRole(role) {
                let its = fieldName(at)
                if GraphChange.line(its) != nil { found.append((its, at)) }
                continue
            }
            queue.append(contentsOf: children(at).map { ($0, inWeb || role == "AXWebArea") })
        }
        return found
    }

    /// Every usable control under `start`, with whether it belongs to a web page.
    private static func collect(_ start: AXUIElement, sawWeb: inout Bool) -> [Node] {
        let names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute,
                     kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXURLAttribute, "AXSubrole",
                     kAXValueAttribute] as CFArray
        let deadline = Date().addingTimeInterval(maxSeconds)
        var queue: [(AXUIElement, Bool, Bool)] = [(start, false, false)], next = 0
        var nodes: [Node] = []
        while next < queue.count, next < maxNodes, Date() < deadline {
            let (element, inWeb, inHeading) = queue[next]
            next += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 12 else { continue }
            let role = values[0] as? String ?? ""
            let children = values[5] as? [AXUIElement] ?? []
            let web = inWeb || role == "AXWebArea"
            if role == "AXWebArea", !children.isEmpty { sawWeb = true }
            let heading = inHeading || role == "AXHeading"
            queue.append(contentsOf: children.map { ($0, web, heading) })
            if role == "AXStaticText", !web, let row = listRow(values) {
                nodes.append(Node(element: element, role: role, labels: [row], box: rect(values[6], values[7]), url: nil, inWeb: false, inHeading: false, order: next))
                continue
            }
            guard clickable.contains(role), (values[8] as? Bool) != false else { continue }
            var labels = [values[1], values[2], values[3], values[4]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            if labels.isEmpty { labels = innerText(children, depth: 3) }
            if values[10] as? String == "AXSearchField" { labels.append("search") }
            guard !labels.isEmpty else { continue }
            let url = (values[9] as? URL)?.absoluteString ?? values[9] as? String
            nodes.append(Node(element: element, role: role, labels: labels, box: rect(values[6], values[7]), url: url, inWeb: web, inHeading: heading, order: next))
        }
        return nodes
    }

    /// A list row drawn as one block of text, like a conversation in Messages ("Dad, We can
    /// reschedule..., pinned"). Its name is the part before the first comma.
    private static func listRow(_ values: [AnyObject]) -> String? {
        let box = rect(values[6], values[7])
        guard box.height >= 40, box.width >= 60,
              let text = [values[1], values[2], values[11]].compactMap({ $0 as? String }).first(where: { !$0.isEmpty }),
              let name = text.components(separatedBy: ", ").first?.trimmingCharacters(in: .whitespaces),
              (1...40).contains(name.count) else { return nil }
        return name
    }

    private static func choose(_ target: ClickTarget, from all: [Node], window: CGRect, hasWeb: Bool) -> Match? {
        func match(_ n: Node, _ shown: String, _ rank: Int) -> Match {
            Match(element: n.element, role: n.role, text: n.labels.joined(separator: " | "), display: shown, rank: rank,
                  isVideo: n.role == "AXLink" && ClickTarget.videoKey(n.url ?? "") != nil)
        }
        let nodes = all.filter { $0.box.width >= 1 && $0.box.height >= 1 }
        func isHidden(_ n: Node) -> Bool { !window.contains(CGPoint(x: n.box.midX, y: n.box.midY)) }

        if target.kind == .video || target.kind == .result {
            // Counted as a person would: what is on screen now, from the top.
            var seen = Set<String>()
            // Listed videos have a title heading; an ad's "Watch" button links to a video but has none.
            let titles = Set(nodes.filter { $0.inWeb && $0.inHeading }.compactMap { ClickTarget.videoKey($0.url ?? "") })
            // Whatever a "Watch" button plays is an ad, even with a title.
            let ads = Set(nodes.filter { $0.inWeb && $0.labels.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "watch" } }.compactMap { ClickTarget.videoKey($0.url ?? "") })
            var items = nodes.filter { $0.inWeb && $0.role == "AXLink" && !isHidden($0) && $0.box.width > 20 }
                .filter { target.kind == .video
                    ? ClickTarget.videoKey($0.url ?? "").map { !ads.contains($0) && (titles.isEmpty || titles.contains($0)) } ?? false : $0.inHeading }
                .sorted { abs($0.box.minY - $1.box.minY) > 12 ? $0.box.minY < $1.box.minY : $0.box.minX < $1.box.minX }
                .filter { seen.insert(target.kind == .video ? ClickTarget.videoKey($0.url!)! : $0.url ?? $0.labels[0]).inserted }
            if !target.topic.isEmpty {
                // Videos whose title mentions it come first; if none say so, the first video will do.
                func about(_ n: Node) -> Bool {
                    let key = ClickTarget.videoKey(n.url ?? "")
                    let title = ClickTarget.normalize(nodes.filter { ClickTarget.videoKey($0.url ?? "") == key }.flatMap(\.labels).joined(separator: " "))
                    return target.topic.allSatisfy { title.contains($0) }
                }
                let matching = items.filter(about)
                if !matching.isEmpty { items = matching }
            }
            let i = target.index < 0 ? items.count - 1 : target.index
            guard items.indices.contains(i) else { return nil }
            // A thumbnail's own label can be just its length; its title link says more.
            let key = ClickTarget.videoKey(items[i].url ?? "")
            let titled = key.flatMap { k in nodes.filter { ClickTarget.videoKey($0.url ?? "") == k && !isHidden($0) }.max { $0.labels[0].count < $1.labels[0].count } } ?? items[i]
            var chosen = match(titled, titled.labels[0], 0)
            chosen.untitled = target.kind == .video && titles.isEmpty
            return chosen
        }

        var best: (match: Match, key: (Int, Int, Int, Int))?
        for node in nodes {
            if target.kind == .input, !ActionPolicy.isTextRole(node.role) { continue }
            var found: (rank: Int, variant: Int, label: String)?
            for (variant, want) in target.wanted.enumerated() {
                for label in node.labels {
                    if let r = ClickTarget.rank(label, want), found.map({ (r, variant) < ($0.rank, $0.variant) }) ?? true { found = (r, variant, label) }
                }
            }
            guard let found else { continue }
            // A row of plain text counts only when its name is said exactly.
            if node.role == "AXStaticText", found.rank > 0 { continue }
            // On a web page, the browser's own buttons count only when named exactly.
            let chrome = hasWeb && !node.inWeb
            if chrome, found.rank > 0 { continue }
            let key = (found.rank * 10 + (chrome ? 25 : 0) + (isHidden(node) ? 3 : 0) + found.variant, 0, found.label.count, node.order)
            if best.map({ key < $0.key }) ?? true { best = (match(node, found.label, found.rank), key) }
        }
        return best?.match
    }

    private static func innerText(_ children: [AXUIElement], depth: Int, pictures: Bool = true) -> [String] {
        guard depth > 0 else { return [] }
        return children.prefix(12).flatMap { child -> [String] in
            let role = string(child, kAXRoleAttribute)
            if role == "AXStaticText", let text = value(child, kAXValueAttribute) as? String, !text.isEmpty { return [text] }
            if pictures, let text = string(child, kAXDescriptionAttribute), !text.isEmpty { return [text] }
            return innerText(value(child, kAXChildrenAttribute) as? [AXUIElement] ?? [], depth: depth - 1, pictures: pictures)
        }
    }

    // MARK: Attribute helpers

    static func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }

    static func string(_ element: AXUIElement, _ name: String) -> String? { value(element, name) as? String }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = value(element, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func frame(_ element: AXUIElement) -> CGRect {
        rect(value(element, kAXPositionAttribute), value(element, kAXSizeAttribute))
    }

    private static func rect(_ position: AnyObject?, _ size: AnyObject?) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let position, CFGetTypeID(position) == AXValueGetTypeID() { AXValueGetValue(position as! AXValue, .cgPoint, &p) }
        if let size, CFGetTypeID(size) == AXValueGetTypeID() { AXValueGetValue(size as! AXValue, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }

    static func rectangle(_ position: AnyObject?, _ size: AnyObject?) -> CGRect { rect(position, size) }

    static func set(_ element: AXUIElement, frame: CGRect) -> Bool {
        var p = frame.origin, s = frame.size
        guard let position = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return false }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, size)
        guard AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position) == .success else { return false }
        // Set the size again: the first may have been limited by the old screen position.
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, size) == .success
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success ? names as? [String] ?? [] : []
    }
}
