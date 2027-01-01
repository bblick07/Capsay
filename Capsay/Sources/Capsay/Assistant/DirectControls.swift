import AppKit
import EventKit
import IOKit.ps
import os

/// Carries out direct requests. Returns what to say; `data` marks text that came from
/// calendars, files or mail, which is kept away from the model that can act.
@MainActor
final class DirectControls {
    struct Reply { var text: String; var isAction = true; var data = false }
    var confirm: (String, SpokenAnswer.Topic) async -> Bool = { _, _ in false }

    private let store = EKEventStore()
    private(set) var found: [URL] = []
    private(set) var foundIsLatest = false
    private(set) var shortcuts: [String] = []

    enum Failure: LocalizedError {
        case say(String)
        var errorDescription: String? { if case .say(let t) = self { return t } else { return nil } }
    }

    func refreshShortcuts() async {
        if let out = try? await Self.run("/usr/bin/shortcuts", ["list"], seconds: 8) { shortcuts = out.split(separator: "\n").map(String.init) }
    }

    /// Anything else happened since the file search, so "open it" no longer means a file.
    func forgetFound() { foundIsLatest = false }

    /// The Performance model's file search. Opens a file only when it fits all of what was asked.
    func find(_ search: FileFinder) async -> Reply {
        // The first look in a folder waits for the answer to macOS's own question about it.
        let looked: FileFinder.Result? = await withCheckedContinuation { c in
            let once = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ r: FileFinder.Result?) { if once.withLock({ done in defer { done = true }; return !done }) { c.resume(returning: r) } }
            Task.detached { finish(search.search()) }
            Task.detached { try? await Task.sleep(for: .seconds(8)); finish(nil) }
        }
        guard let result = looked, !(result.files.isEmpty && result.cutShort) else {
            return Reply(text: "I couldn't look through all your folders yet. If macOS is asking about them, answer that, then ask me again.", isAction: false)
        }
        found = result.files
        foundIsLatest = !found.isEmpty
        guard !found.isEmpty else {
            let what = search.words.isEmpty ? "that" : "called \(search.words.joined(separator: " "))"
            return Reply(text: "I couldn't find a file \(search.words.isEmpty ? "like " : "")\(what)" + (search.folder == "anywhere" ? "." : " in \(search.folder)."), isAction: false)
        }
        if search.opens, search.kind == "folder", result.missed == nil {
            NSWorkspace.shared.open(found[0])
            return Reply(text: "Opened \(found[0].lastPathComponent)")
        }
        if search.opens, result.missed == nil, let opened = try? await run(.openFound(0)) { return opened }
        if found.count == 1, result.missed == nil { return Reply(text: "Found \(found[0].lastPathComponent). Say \"open it\".", isAction: false, data: true) }
        return Reply(text: (result.missed.map { $0 + ":\n" } ?? "") + listed, isAction: false, data: true)
    }

    private var listed: String {
        found.enumerated().map { "\($0.offset + 1). \($0.element.lastPathComponent), in \($0.element.deletingLastPathComponent().lastPathComponent)" }.joined(separator: "\n")
    }

    func run(_ request: DirectRequest) async throws -> Reply? {
        switch request {
        case .startTimer(let seconds, let label):
            guard (1...86_400 * 7).contains(seconds) else { throw Failure.say("That timer is too long.") }
            try await TimerCenter.shared.add(label: label, end: Date().addingTimeInterval(Double(seconds)), alarm: false)
            return Reply(text: "\(label.isEmpty ? "Timer" : label.prefix(1).uppercased() + label.dropFirst() + " timer") set for \(TimerCenter.spoken(seconds))")
        case .alarm(let w):
            try await TimerCenter.shared.add(label: "", end: w.date, alarm: true)
            return Reply(text: "Alarm set for \(Self.stamp(w))")
        case .cancelTimers:
            let n = TimerCenter.shared.cancelAll()
            return Reply(text: n == 0 ? "No timers or alarms are set" : "Cancelled \(n) timer\(n == 1 ? "" : "s")")
        case .timerStatus:
            let list = TimerCenter.shared.active()
            return Reply(text: list.isEmpty ? "No timers or alarms are set." : list.map {
                $0.alarm ? "Alarm at \($0.end.formatted(date: .omitted, time: .shortened))." : "\(TimerCenter.spoken(Int($0.end.timeIntervalSinceNow.rounded(.up)))) left\($0.label.isEmpty ? "" : " on \($0.label)")."
            }.joined(separator: " "), isAction: false)

        case .reminder(let title, let when):
            guard (try? await store.requestFullAccessToReminders()) == true else { throw Failure.say("Allow Capsay under Privacy & Security > Reminders.") }
            guard let calendar = store.defaultCalendarForNewReminders() else { throw Failure.say("There's no reminders list to add to.") }
            let item = EKReminder(eventStore: store)
            item.title = title
            // "Remind me about this": the page in front, or a question, never a reminder that says "This".
            if ["this", "that", "it"].contains(title.lowercased()) {
                guard let url = await TabSwitcher.frontURL() else { throw Failure.say("Remind you about what? Say the whole thing.") }
                item.title = "Look at \(url)"
            }
            item.calendar = calendar
            if let when {
                item.dueDateComponents = Calendar.current.dateComponents(when.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: when.date)
                if when.hasTime { item.addAlarm(EKAlarm(absoluteDate: when.date)) }
            }
            if let every = when?.every {
                let unit = every.replacingOccurrences(of: "other ", with: ""), step = unit == every ? 1 : 2
                let weekdays = unit == "weekday" ? [EKWeekday.monday, .tuesday, .wednesday, .thursday, .friday].map { EKRecurrenceDayOfWeek($0) } : nil
                item.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: unit == "day" ? .daily : unit == "month" ? .monthly : unit == "year" ? .yearly : .weekly, interval: step,
                                                        daysOfTheWeek: weekdays, daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil))
            }
            try store.save(item, commit: true)
            Made.last = Made.Item(kind: .reminder) { [store] in try? store.remove(item, commit: true) }
            return Reply(text: "Reminder: \(item.title ?? title)" + (when.map { ", \(Self.stamp($0))" + ($0.every.map { ", then every \($0)" } ?? "") } ?? ""))
        case .reminders:
            guard (try? await store.requestFullAccessToReminders()) == true else { throw Failure.say("Allow Capsay under Privacy & Security > Reminders.") }
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())), calendars: nil)
            let titles: [String] = await withCheckedContinuation { c in store.fetchReminders(matching: predicate) { c.resume(returning: ($0 ?? []).compactMap(\.title)) } }
            return Reply(text: titles.isEmpty ? "Nothing is due today." : "\(titles.count) due: " + titles.prefix(8).joined(separator: ", ") + ".", isAction: false, data: true)

        case .agenda(let span):
            guard (try? await store.requestFullAccessToEvents()) == true else { throw Failure.say("Allow Capsay under Privacy & Security > Calendars.") }
            // A store made before access was granted keeps showing no calendars; and iCloud or Google
            // events that arrived since the last look must be fetched first.
            store.refreshSourcesIfNecessary()
            if store.calendars(for: .event).isEmpty { store.reset() }
            guard !store.calendars(for: .event).isEmpty else { throw Failure.say("I can't see any calendars. Check that your accounts are on in the Calendar app.") }
            return Reply(text: await agenda(span), isAction: false, data: true)
        case .addEvent(let title, let when, let minutes):
            guard (try? await store.requestFullAccessToEvents()) == true else { throw Failure.say("Allow Capsay under Privacy & Security > Calendars.") }
            guard let calendar = store.defaultCalendarForNewEvents else { throw Failure.say("There's no calendar to add to.") }
            guard await confirm("Add \"\(title)\" to \(calendar.title)?\n\(Self.stamp(when)), \(TimerCenter.spoken(minutes * 60))", .init(verbs: ["add", "create"], subject: title)) else { throw Failure.say("Not added.") }
            let event = EKEvent(eventStore: store)
            event.title = title
            event.calendar = calendar
            event.startDate = when.date
            event.endDate = when.date.addingTimeInterval(Double(minutes) * 60)
            try store.save(event, span: .thisEvent)
            Made.last = Made.Item(kind: .event) { [store] in try? store.remove(event, span: .thisEvent) }
            return Reply(text: "Added \(title), \(Self.stamp(when))")

        case .listShortcuts:
            await refreshShortcuts()
            return Reply(text: shortcuts.isEmpty ? "You have no shortcuts." : "You have \(shortcuts.count): " + shortcuts.prefix(12).joined(separator: ", ") + (shortcuts.count > 12 ? ", and more." : "."), isAction: false, data: true)
        case .runShortcut(let spoken):
            await refreshShortcuts()
            guard let name = shortcuts.first(where: { AssistantRequest.key($0) == AssistantRequest.key(spoken) }) else { throw Failure.say("There's no shortcut called \(spoken).") }
            // A shortcut can do anything, so it always asks.
            guard await confirm("Run the shortcut \"\(name)\"?", .init(verbs: ["run", "start"], subject: name)) else { throw Failure.say("Not run.") }
            do { _ = try await Self.run("/usr/bin/shortcuts", ["run", name], seconds: 60) } catch { throw Failure.say("\(name) didn't finish.") }
            return Reply(text: "Ran \(name)")

        case .findFile(let query):
            let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !["the", "my", "a", "file", "document"].contains($0) }
            guard !words.isEmpty else { return nil }
            if ActionEngine.performing {
                var search = FileFinder()
                search.words = words
                return await find(search)
            }
            let predicate = words.map { "kMDItemDisplayName == \"*\($0)*\"cd" }.joined(separator: " && ") // letters and digits only, so nothing to escape
            let home = NSHomeDirectory()
            let out = (try? await Self.run("/usr/bin/mdfind", ["-onlyin", home, predicate], seconds: 8)) ?? ""
            let urls = out.split(separator: "\n").prefix(400).map { URL(fileURLWithPath: String($0)) }.filter { u in
                let inside = u.path.dropFirst(home.count)
                return !inside.hasPrefix("/Library") && !inside.contains("/.") && !inside.contains("/node_modules/") && u.pathExtension != "app"
            }
            func used(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            found = Array(urls.map { ($0, used($0)) }.sorted { $0.1 > $1.1 }.map(\.0).prefix(5))
            foundIsLatest = !found.isEmpty
            guard !found.isEmpty else { return Reply(text: "I couldn't find a file called \(query).", isAction: false) }
            return Reply(text: found.count == 1 ? "Found \(found[0].lastPathComponent). Say \"open it\"." : listed, isAction: false, data: true)
        case .openFound(let i):
            guard foundIsLatest else { throw Failure.say("Open what? Say its name.") } // a model would guess
            guard found.indices.contains(i) else { throw Failure.say("There are only \(found.count) files.") }
            let url = found[i]
            let safe: Set<String> = ["pdf", "doc", "docx", "pages", "txt", "md", "rtf", "xls", "xlsx", "numbers", "csv", "ppt", "pptx", "key", "png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "mp3", "m4a", "wav", "mp4", "mov", "epub"]
            var directory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            if safe.contains(url.pathExtension.lowercased()) { NSWorkspace.shared.open(url); return Reply(text: "Opened \(url.lastPathComponent)") }
            NSWorkspace.shared.activateFileViewerSelecting([url]) // anything that might run something is only shown
            return Reply(text: "Showing \(url.lastPathComponent) in Finder")

        case .mail(let from): return Reply(text: try await mail(from: from), isAction: false, data: true)

        case .call(let name, let video):
            let person = try await ContactFinder.find(name)
            guard await confirm("\(video ? "FaceTime" : "Call") \(person.name) (\(TextMessage.tail(person.number)))?", .init(verbs: ["call", "facetime", "dial"], subject: name)) else { throw Failure.say("Not called.") }
            guard let url = URL(string: (video ? "facetime://" : "tel://") + person.number), NSWorkspace.shared.open(url) else { throw Failure.say("This Mac can't place calls.") }
            return Reply(text: "Calling \(person.name). macOS may ask you to click Call.")
        case .directions(let place):
            var parts = URLComponents(string: "maps://")!
            parts.queryItems = [URLQueryItem(name: "daddr", value: place)]
            guard let url = parts.url, NSWorkspace.shared.open(url) else { throw Failure.say("I couldn't open Maps.") }
            return Reply(text: "Directions to \(place) in Maps")

        case .playMusic(let name, let shuffle, let smart, let mine):
            let done = try await Spotify.play(name, shuffle: shuffle, mine: mine)
            return Reply(text: smart ? done + " (regular shuffle: Spotify doesn't let other apps turn on Smart Shuffle)" : done)
        case .shuffle(let on): return Reply(text: try await Spotify.shuffle(on))
        case .savePlaylist(let name): return Reply(text: try Spotify.save(name))
        case .nowPlaying: return Reply(text: try await Spotify.whatsPlaying(), isAction: false, data: true)
        case .battery: return Reply(text: Self.battery(), isAction: false)
        case .storage:
            let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            guard let free = v?.volumeAvailableCapacityForImportantUsage, let total = v?.volumeTotalCapacity else { throw Failure.say("I couldn't check storage.") }
            return Reply(text: "\(free / 1_000_000_000) GB free of \(total / 1_000_000_000) GB.", isAction: false)
        case .brightness(let level, let step):
            // Not the lowest setting: a black screen is hard to undo.
            guard let now = Brightness.now, Brightness.set(max(0.05, min(1, level.map { Float($0) / 100 } ?? now + Float(step) / 100))) else {
                throw Failure.say("I can only change the brightness of this Mac's own screen, and it isn't the main one right now.")
            }
            return Reply(text: level.map { "Brightness set to \($0)%" } ?? (step > 0 ? "Turned the brightness up" : "Turned the brightness down"))
        case .wifi(let on):
            if !on, !(await confirm("Turn off Wi-Fi? Calls and downloads will stop.", .init(verbs: ["turn it off", "turn off"], subject: "wifi"))) { throw Failure.say("Wi-Fi is still on.") }
            let ports = try await Self.run("/usr/sbin/networksetup", ["-listallhardwareports"], seconds: 5)
            let device = ports.components(separatedBy: "\n\n").first { $0.contains("Wi-Fi") }?.split(separator: "\n").first { $0.hasPrefix("Device:") }?.dropFirst(8).trimmingCharacters(in: .whitespaces) ?? "en0"
            do { _ = try await Self.run("/usr/sbin/networksetup", ["-setairportpower", device, on ? "on" : "off"], seconds: 8) } catch { throw Failure.say("macOS didn't allow that.") }
            return Reply(text: "Wi-Fi \(on ? "on" : "off")")
        }
    }

    // MARK: Details

    private struct Item { var title: String; var start: Date; var allDay: Bool; var location: String? }

    private func agenda(_ span: DirectRequest.Span) async -> String {
        let cal = Calendar.current, now = Date()
        func events(_ a: Date, _ b: Date) async -> [Item] {
            var list = store.events(matching: store.predicateForEvents(withStart: a, end: b, calendars: nil)).filter { $0.status != .canceled }
                .map { Item(title: $0.title ?? "untitled", start: $0.startDate, allDay: $0.isAllDay, location: $0.location) }
            // Flights and bookings found in Mail live in Siri Suggestions, which EventKit never shows.
            for found in await Self.suggestions(a, b) where !list.contains(where: { $0.title == found.title && abs($0.start.timeIntervalSince(found.start)) < 60 }) {
                list.append(found)
            }
            var seen = Set<String>()
            return list.sorted { $0.start < $1.start }.filter { seen.insert("\($0.title)|\(Int($0.start.timeIntervalSince1970))").inserted }
        }
        func line(_ e: Item) -> String {
            (e.allDay ? "all day, " : "\(e.start.formatted(date: .omitted, time: .shortened)), ") + e.title + (e.location.flatMap { $0.isEmpty || $0.count > 40 ? nil : " at \($0)" } ?? "")
        }
        func dayName(_ d: Date) -> String {
            let named = d.formatted(.dateTime.weekday(.wide).month(.wide).day())
            return cal.isDateInToday(d) ? "today" : cal.isDateInTomorrow(d) ? "tomorrow, \(named)" : named
        }
        switch span {
        case .next:
            guard let e = await events(now, now.addingTimeInterval(14 * 86400)).first(where: { !$0.allDay && $0.start > now }) else { return "Nothing is coming up in the next two weeks." }
            return "Next is \(e.title), \(dayName(cal.startOfDay(for: e.start))) at \(e.start.formatted(date: .omitted, time: .shortened))."
        case .day(let d):
            let list = await events(d, cal.date(byAdding: .day, value: 1, to: d)!)
            let name = dayName(d)
            let names = store.calendars(for: .event).map(\.title) + ["Siri Suggestions"]
            let checked = names.count <= 4 ? names.joined(separator: ", ") : "\(names.count) calendars"
            return list.isEmpty ? "Nothing on your calendar \(name) (checked \(checked))." : "\(list.count) \(name): " + list.prefix(10).map(line).joined(separator: "; ") + "."
        case .days(let first, let count):
            let list = await events(first, cal.date(byAdding: .day, value: count, to: first)!)
            let name = count == 2 ? "the weekend of \(first.formatted(.dateTime.month(.wide).day()))" : "the week of \(first.formatted(.dateTime.month(.wide).day()))"
            return list.isEmpty ? "Nothing on your calendar for \(name)." : list.prefix(12).map { "\($0.start.formatted(.dateTime.weekday(.abbreviated))) \(line($0))" }.joined(separator: "; ") + "."
        case .find(let what):
            let words = what.split(separator: " ").map(String.init), key = words.filter { !["appointment", "meeting", "class", "event"].contains($0) }
            let list = await events(now, now.addingTimeInterval(120 * 86400))
            guard let e = list.first(where: { e in (key.isEmpty ? words : key).allSatisfy { e.title.lowercased().contains($0) } }) else { return "I don't see \(what) on your calendar in the next four months." }
            return "\(e.title) is \(dayName(cal.startOfDay(for: e.start)))" + (e.allDay ? "." : " at \(e.start.formatted(date: .omitted, time: .shortened)).")
        case .week:
            let start = cal.startOfDay(for: now), list = await events(now, cal.date(byAdding: .day, value: 7, to: start)!)
            return list.isEmpty ? "Nothing in the next 7 days." : list.prefix(12).map { "\($0.start.formatted(.dateTime.weekday(.abbreviated))) \(line($0))" }.joined(separator: "; ") + "."
        }
    }

    /// Events in the Calendar app's Siri Suggestions calendar, read through AppleScript. Empty if Calendar
    /// can't be asked (no permission yet, or it takes longer than 6 seconds).
    private static func suggestions(_ a: Date, _ b: Date) async -> [Item] {
        let now = Date(), from = Int(a.timeIntervalSince(now)), to = Int(b.timeIntervalSince(now))
        let script = """
        set t0 to current date
        set out to ""
        tell application "Calendar"
            if not (exists calendar "Siri Suggestions") then return ""
            tell calendar "Siri Suggestions"
                repeat with e in (every event whose start date >= (t0 + (\(from))) and start date < (t0 + (\(to))))
                    set out to out & (summary of e) & tab & (((start date of e) - t0) as integer) & tab & (allday event of e) & tab & (location of e as text) & linefeed
                end repeat
            end tell
        end tell
        return out
        """
        let text: String = await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script]
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { return c.resume(returning: "") }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: timer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                c.resume(returning: p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : "")
            }
        }
        return text.split(separator: "\n").compactMap { row in
            let f = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, let offset = Double(f[1]) else { return nil }
            let place = f.count > 3 && f[3] != "missing value" ? f[3] : nil
            return Item(title: f[0], start: now.addingTimeInterval(offset), allDay: f[2] == "true", location: place)
        }
    }

    private func mail(from: String?) async throws -> String {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty else { throw Failure.say("Apple's Mail app isn't open. Open it and ask again.") }
        let source = """
        set out to ""
        tell application "Mail"
        set total to unread count of inbox
        set n to count of messages of inbox
        if n > 40 then set n to 40
        repeat with i from 1 to n
        set m to message i of inbox
        if read status of m is false then set out to out & (sender of m) & tab & (subject of m) & linefeed
        end repeat
        end tell
        return (total as text) & linefeed & out
        """
        guard let out = try? await Self.run("/usr/bin/osascript", ["-e", source], seconds: 30) else { throw Failure.say("I couldn't read Mail. Allow Capsay under Privacy & Security > Automation.") }
        let lines = out.split(separator: "\n").map(String.init)
        let total = lines.first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        var items = lines.dropFirst().compactMap { l -> (String, String)? in
            let p = l.split(separator: "\t", maxSplits: 1).map(String.init)
            guard p.count == 2 else { return nil }
            return (p[0].replacingOccurrences(of: #"\s*<[^>]*>|""#, with: "", options: .regularExpression), p[1])
        }
        if let from {
            let want = ClickTarget.normalize(from.replacingOccurrences(of: #"(?i)^my\s+"#, with: "", options: .regularExpression)).split(separator: " ").map(String.init)
            items = items.filter { i in want.contains { ClickTarget.normalize(i.0).contains($0) } }
            return items.isEmpty ? "No unread mail from \(from) in your recent messages." : "\(items.count) from \(from): " + items.prefix(4).map(\.1).joined(separator: "; ") + "."
        }
        return total == 0 ? "No unread mail." : "\(total) unread. " + items.prefix(5).map { "\($0.0): \($0.1)" }.joined(separator: "; ") + "."
    }

    private static func battery() -> String {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef], let first = list.first,
              let d = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any], let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
        else { return "This Mac has no battery." }
        let plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let left = d[kIOPSTimeToEmptyKey] as? Int ?? -1
        return "\(now * 100 / max)%, \(plugged ? (d[kIOPSIsChargingKey] as? Bool == true ? "charging" : "plugged in") : left > 0 ? "about \(TimerCenter.spoken(left * 60)) left" : "on battery")."
    }

    static func stamp(_ w: When) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(w.date) ? "today" : cal.isDateInTomorrow(w.date) ? "tomorrow" : w.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        return w.hasTime ? "\(day) at \(w.date.formatted(date: .omitted, time: .shortened))" : day
    }

    /// Arguments are passed as a list, never through a shell.
    nonisolated static func run(_ path: String, _ arguments: [String], seconds: Double) async throws -> String {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let timeout = Task { try await Task.sleep(for: .seconds(seconds)); process.terminate() }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try process.run() } catch { return c.resume(throwing: error) }
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    process.terminationStatus == 0 ? c.resume(returning: String(decoding: data, as: UTF8.self)) : c.resume(throwing: CocoaError(.executableLoad))
                }
            }
        } onCancel: { process.terminate() }
    }
}

/// The built-in screen's brightness, through the same system library Control Center uses. It isn't
/// a public one, so everything here answers nil or false if macOS ever drops it.
private enum Brightness {
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW), let found = dlsym(library, name) else { return nil }
        return unsafeBitCast(found, to: type)
    }

    static var now: Float? {
        var level: Float = 0
        guard let get = symbol("DisplayServicesGetBrightness", as: (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self), get(CGMainDisplayID(), &level) == 0 else { return nil }
        return level
    }

    static func set(_ level: Float) -> Bool {
        symbol("DisplayServicesSetBrightness", as: (@convention(c) (UInt32, Float) -> Int32).self).map { $0(CGMainDisplayID(), level) == 0 } ?? false
    }
}
