import Foundation

/// Finds files by name, kind, folder and day, for the Performance model's find_file tool.
/// It looks through the folders itself: Spotlight can come back empty for them.
struct FileFinder: Sendable {
    var words: [String] = []
    var kind = "any"
    var folder = "anywhere"
    var when = "any time"
    var opens = false

    struct Result: Sendable {
        var files: [URL] = []
        /// What had to be left out of the request to find anything, for an honest answer.
        var missed: String?
        /// Ran out of time before every folder was looked through.
        var cutShort = false
    }

    static let kinds: [String: Set<String>] = [
        "document": ["doc", "docx", "pages", "pdf", "txt", "md", "rtf", "odt", "tex"],
        "pdf": ["pdf"],
        "spreadsheet": ["xls", "xlsx", "numbers", "csv", "tsv"],
        "presentation": ["ppt", "pptx", "key"],
        "image": ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "svg", "psd"],
        "screenshot": ["png", "jpg", "jpeg", "heic", "tiff"],
        "video": ["mp4", "mov", "m4v", "avi", "mkv", "webm"],
        "audio": ["mp3", "m4a", "wav", "aiff", "flac", "aac"],
    ]
    static let kindNames = ["any", "document", "pdf", "spreadsheet", "presentation", "image", "screenshot", "video", "audio", "folder"]
    static let folders = ["anywhere", "Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"]
    static let times = ["any time", "most recent", "today", "yesterday", "this week", "last week", "this month"]

    init() {}
    init(_ fields: [String: Any]) {
        func field(_ key: String, _ fallback: String, _ allowed: [String]) -> String {
            let said = fields[key] as? String ?? ""
            return allowed.first { $0.caseInsensitiveCompare(said) == .orderedSame } ?? fallback
        }
        kind = field("kind", "any", Self.kindNames)
        folder = field("folder", "anywhere", Self.folders)
        when = field("when", "any time", Self.times)
        opens = field("then", "list them", ["open the newest", "list them"]) == "open the newest"
        // "file" or "pdf" describes what it is; it is seldom part of the name.
        let empty: Set<String> = ["the", "my", "a", "an", "of", "file", "files", "document", "documents", "pdf", "folder", "latest", "newest", "last", "recent",
                                  "picture", "pictures", "photo", "photos", "slides", "doc", "docs", "word", "excel", "powerpoint", "thing", "download", "downloads"]
        words = (fields["name"] as? String ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { !empty.contains($0) && $0 != kind && $0 != kind + "s" }
        // "Open my downloads folder", with no file, kind or time: the folder itself.
        if opens, words.isEmpty, kind == "any", when == "any time", folder != "anywhere" { kind = "folder" }
        if when == "most recent" { when = "any time" } // the newest always comes first
    }

    /// Could be about a file kept on this Mac. Speed has no tool for that, so it is asked on its own.
    static func mayAsk(_ text: String) -> Bool {
        func has(_ pattern: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        return has(#"\b(?:find|open|show|pull up|bring up|look for|locate|search|where|which|what|list|get me)\b"#)
            && has(#"\b(?:files?|pdfs?|documents?|docs?|resum[eé]|cv|essays?|papers?|photo|picture|pic|images?|screenshots?|videos? (?:i|we|from my)|spreadsheets?|presentations?|slide ?shows?|zips?|downloads?|downloaded|recordings?|homework|reports?|invoices?|receipts?)\b"#)
            && !has(#"\ba new\b|\bfolder\W*$|\b(?:google|youtube|amazon|online|internet|web(?:site| ?page)?|page|tab|link|button|app store|instagram|tiktok|settings|how (?:do|to|can))\b"#)
    }

    /// The same words Performance's tool is given, filled in by a question of its own.
    static func ask(_ text: String, model: OllamaModel) async throws -> FileFinder? {
        let o = try await PageSearch.ask("""
            Someone talks to their Mac. Decide if they want a file or folder that is saved on this Mac, and fill in what to look for. Reply with ONE JSON object.
            "a_wants": "a saved file" or "something else". Searching the web, playing something, making something new or a question about how to do it is something else.
            "b_name": what they call it, such as essay, tax return or biology. Empty if they only gave a kind, a folder or a day.
            "c_kind": the kind of file, or "any".
            "d_folder": "Downloads" if they say download or downloaded, "anywhere" if they name no folder.
            "e_when": "most recent" for last, latest or newest, "any time" if they say nothing about when.
            "f_then": "open the newest" only if they ask to open it, else "list them".
            """, "They said: \"\(text)\"",
            ["type": "object", "properties": ["a_wants": ["type": "string", "enum": ["a saved file", "something else"]], "b_name": ["type": "string"],
                "c_kind": ["type": "string", "enum": kindNames], "d_folder": ["type": "string", "enum": folders], "e_when": ["type": "string", "enum": times],
                "f_then": ["type": "string", "enum": ["open the newest", "list them"]]], "required": ["a_wants", "b_name", "c_kind", "d_folder", "e_when", "f_then"]], model: model, tokens: 160)
        guard o["a_wants"] as? String == "a saved file" else { return nil }
        // A kind or a day it was told outright is sometimes left out.
        let lower = text.lowercased()
        let kind = kindNames.dropFirst().first { lower.range(of: "\\b\($0)s?\\b", options: .regularExpression) != nil } ?? o["c_kind"] as? String ?? "any"
        let when = times.dropFirst().first { lower.contains($0) } ?? (lower.range(of: #"\bthis (?:morning|afternoon|evening)\b|\btonight\b"#, options: .regularExpression) != nil ? "today" : o["e_when"] as? String ?? "any time")
        let name = (o["b_name"] as? String ?? "").replacingOccurrences(of: "(?i)\\b\(kind)s?\\b", with: "", options: .regularExpression)
        return FileFinder(["name": name, "kind": kind, "folder": o["d_folder"] ?? "anywhere", "when": when, "then": o["f_then"] ?? "list them"])
    }

    /// Reads the JSON the model's call became.
    init?(reply: String) {
        guard reply.contains("\"find_file\""), let object = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
              object["action"] as? String == "find_file" else { return nil }
        self.init(object)
    }

    private struct File { var url: URL; var name: String; var date: Date; var dates: [Date] }

    func search(home: URL = URL(fileURLWithPath: NSHomeDirectory()), now: Date = Date(), calendar: Calendar = .current, seconds: Double = 4) -> Result {
        // "My downloads folder" is that folder, not one inside it.
        if kind == "folder", words.isEmpty, folder != "anywhere" { return Result(files: [home.appendingPathComponent(folder)]) }
        let deadline = Date().addingTimeInterval(seconds), all = files(home: home, until: deadline)
        func pick(words: Bool, when: Bool) -> [URL] {
            all.filter { f in
                (!words || self.words.allSatisfy { f.name.contains($0) }) && (!when || f.dates.contains { inTime($0, now, calendar) })
            }.sorted { $0.date > $1.date }.prefix(5).map(\.url)
        }
        let exact = pick(words: true, when: true)
        if !exact.isEmpty { return Result(files: exact) }
        // Close, and said to be: the right name on another day, else that day's files.
        if when != "any time", !words.isEmpty {
            let named = pick(words: true, when: false)
            if !named.isEmpty { return Result(files: named, missed: "Nothing from \(when), but these match") }
            let dated = pick(words: false, when: true)
            if !dated.isEmpty { return Result(files: dated, missed: "No file is called \(words.joined(separator: " ")), but these are from \(when)") }
        }
        if when != "any time", words.isEmpty {
            let any = pick(words: false, when: false)
            if !any.isEmpty { return Result(files: any, missed: "Nothing from \(when). The newest are") }
        }
        // "Chemistry notes" may be called "Chem 101 notes".
        if words.count > 1 {
            let part = all.map { f in (f, words.filter { f.name.contains($0) }.count) }.filter { $0.1 > 0 }
                .sorted { ($0.1, $0.0.date) > ($1.1, $1.0.date) }.prefix(5).map(\.0.url)
            if !part.isEmpty { return Result(files: Array(part), missed: "Nothing has that whole name, but these are close") }
        }
        // The folder can be a guess, so look in the others before giving up.
        if folder != "anywhere" {
            var wider = self
            wider.folder = "anywhere"
            let result = wider.search(home: home, now: now, calendar: calendar, seconds: seconds)
            if !result.files.isEmpty { return Result(files: result.files, missed: result.missed ?? "Not in \(folder), but I found") }
        }
        return Result(cutShort: Date() > deadline)
    }

    private func inTime(_ date: Date, _ now: Date, _ calendar: Calendar) -> Bool {
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now }
        switch when {
        case "today": return date >= ago(0)
        case "yesterday": return date >= ago(1) && date < ago(0)
        case "this week": return date >= ago(6)
        case "last week": return date >= ago(13) && date < ago(6)
        case "this month": return date >= ago(30)
        default: return true
        }
    }

    private func files(home: URL, until deadline: Date) -> [File] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .addedToDirectoryDateKey]
        let start = folder == "anywhere"
            ? ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library/Mobile Documents/com~apple~CloudDocs"].map { home.appendingPathComponent($0) } + [home]
            : [home.appendingPathComponent(folder)]
        var out: [File] = []
        for root in start {
            // The home folder comes last and skips what was already looked through.
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if Date() > deadline { return out }
                guard let v = try? url.resourceValues(forKeys: keys) else { continue }
                let plainFolder = v.isDirectory == true && v.isPackage != true
                if plainFolder, ["Library", "node_modules"].contains(url.lastPathComponent)
                    || (root.path == home.path && walk.level == 1 && Self.folders.contains(url.lastPathComponent)) { walk.skipDescendants(); continue }
                guard matches(url, isFolder: plainFolder) else { continue }
                let changed = v.contentModificationDate ?? .distantPast, added = v.addedToDirectoryDate ?? changed
                // In Downloads, the last one is the last to arrive, whenever it was made.
                out.append(File(url: url, name: url.lastPathComponent.lowercased(), date: folder == "Downloads" ? added : max(changed, added), dates: [changed, added]))
            }
        }
        return out
    }

    private func matches(_ url: URL, isFolder: Bool) -> Bool {
        if kind == "folder" { return isFolder }
        guard !isFolder else { return false }
        let ext = url.pathExtension.lowercased()
        if ["crdownload", "part", "download", "opdownload"].contains(ext) { return false } // still arriving
        guard let allowed = Self.kinds[kind] else { return true }
        return allowed.contains(ext) && (kind != "screenshot" || url.lastPathComponent.lowercased().hasPrefix("screen"))
    }
}
