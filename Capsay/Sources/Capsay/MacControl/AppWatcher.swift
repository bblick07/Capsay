import AppKit

/// Remembers the last app in front other than Capsay, so "what's on my screen?" reads that app
/// even when Capsay's own Settings window or panel has just taken focus.
@MainActor
enum AppWatcher {
    private static var lastOther: NSRunningApplication?
    private static var observer: NSObjectProtocol?

    static func start() {
        note(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { AppWatcher.note(app) }
        }
    }

    /// While Ask AI is open, a Chromium browser (Chrome, Opera GX, Edge, Electron apps) gets its
    /// web content into the Accessibility tree as soon as it comes to the front, so a task's first
    /// look already sees the page's buttons and fields.
    static var prepareBrowsers = false {
        didSet { if prepareBrowsers, let front = NSWorkspace.shared.frontmostApplication { prepare(front) } }
    }

    private static func note(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != getpid(), !isNotice(app) else { return }
        lastOther = app
        if prepareBrowsers { prepare(app) }
    }

    private static func prepare(_ app: NSRunningApplication) {
        guard app.processIdentifier != getpid(), AXScanner.isChromium(app) else { return }
        let pid = app.processIdentifier
        Task.detached { AXScanner.exposeWebContent(pid) }
    }

    /// macOS's own notices and permission questions ("Unable to connect"): for the person, never part of a job.
    static func isNotice(_ app: NSRunningApplication?) -> Bool { app?.bundleIdentifier == "com.apple.UserNotificationCenter" }

    /// A notice took the front: the app the job was in comes back, and the notice stays for the person, unanswered.
    static func leaveNotice() async {
        guard isNotice(NSWorkspace.shared.frontmostApplication), let other = lastOther, !other.isTerminated else { return }
        other.activate()
        try? await Task.sleep(for: .milliseconds(250))
    }

    /// The app in front, or the one before it if that is Capsay. Only for reading: keys and
    /// clicks always go to whatever is really in front.
    static var forReading: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.processIdentifier == getpid() || isNotice(front), let other = lastOther, !other.isTerminated else { return front }
        return other
    }
}
