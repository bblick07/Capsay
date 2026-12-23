import AppKit
import CryptoKit
import Security

/// "Check for Updates" in the menu, plus a quiet check at startup and once a day that only speaks up
/// when there's a newer version. Nothing about the person is sent, and nothing installs without a yes. The new dmg comes from Capsay's GitHub releases, must match
/// GitHub's SHA-256 for it, and the app inside must be signed by the same certificate as this one,
/// so permissions carry over. Settings, memory and models live elsewhere, so they stay.
enum Updater {
    struct Release: Equatable {
        let version: String
        let url: URL
        let sha256: String
        let size: Int
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static let releases = URL(string: "https://api.github.com/repos/bblick07/Capsay/releases")!
    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// The newest published Mac release in GitHub's list, or nil.
    static func newest(in data: Data) throws -> Release? {
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw Failure("GitHub's answer couldn't be read.")
        }
        var best: Release?
        for r in list where r["draft"] as? Bool != true && r["prerelease"] as? Bool != true {
            guard let tag = r["tag_name"] as? String, tag.hasPrefix("mac-v") else { continue }
            let version = String(tag.dropFirst(5))
            for a in r["assets"] as? [[String: Any]] ?? [] where a["name"] as? String == "Capsay.dmg" {
                guard let digest = a["digest"] as? String, digest.hasPrefix("sha256:"),
                      let link = a["browser_download_url"] as? String, link.hasPrefix("https://github.com/bblick07/Capsay/"),
                      let url = URL(string: link), best.map({ isNewer(version, than: $0.version) }) ?? true else { continue }
                best = Release(version: version, url: url, sha256: String(digest.dropFirst(7)), size: a["size"] as? Int ?? 0)
            }
        }
        return best
    }

    /// Replaces the app at `target` with the one inside `dmg`.
    static func install(dmg: URL, over target: URL) throws {
        let files = FileManager.default
        let mount = files.temporaryDirectory.appendingPathComponent("capsay-mount-\(UUID().uuidString)")
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-quiet", "-mountpoint", mount.path, dmg.path)
        defer { try? run("/usr/bin/hdiutil", "detach", "-quiet", "-force", mount.path) }
        // Staged next to the old app, so the swap stays on one disk.
        let staged = target.deletingLastPathComponent().appendingPathComponent(".Capsay-update.app")
        try? files.removeItem(at: staged)
        defer { try? files.removeItem(at: staged) }
        try run("/usr/bin/ditto", mount.appendingPathComponent("Capsay.app").path, staged.path)
        try verify(staged, matches: target)
        _ = try files.replaceItemAt(target, withItemAt: staged)
    }

    /// The new app must be intact and satisfy the old app's designated requirement.
    static func verify(_ app: URL, matches old: URL) throws {
        var oldCode: SecStaticCode?, newCode: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(old as CFURL, [], &oldCode) == errSecSuccess, let oldCode,
              SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode,
              SecCodeCopyDesignatedRequirement(oldCode, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(newCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), requirement) == errSecSuccess
        else { throw Failure("The download isn't signed like this copy of Capsay, so nothing was changed.") }
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw Failure("\((tool as NSString).lastPathComponent) failed.") }
    }

    @MainActor private static var busy = false
    @MainActor private static var declined: String?

    @MainActor static func check(quiet: Bool = false, status: @escaping (String) -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false; status("") }
        do {
            var request = URLRequest(url: releases, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Capsay", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("GitHub didn't answer. Try again later.") }
            guard let release = try newest(in: data), isNewer(release.version, than: current) else {
                if !quiet { _ = ask("You have the newest version (\(current)).", "OK") }
                return
            }
            if quiet && release.version == declined { return }
            guard ask("A new update is available: Capsay \(release.version) (you have \(current)).\n\nDownload \(release.size / 1_000_000) MB and restart now? Your settings and models stay.", "Update", "Not Now") else { declined = release.version; return }
            let target = Bundle.main.bundleURL
            guard target.pathExtension == "app", FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
                throw Failure("Move Capsay into your Applications folder, open it from there, and try again.")
            }
            status("Downloading the update...")
            let (file, _) = try await URLSession.shared.download(from: release.url)
            let dmg = FileManager.default.temporaryDirectory.appendingPathComponent("Capsay-\(release.version).dmg")
            try? FileManager.default.removeItem(at: dmg)
            try FileManager.default.moveItem(at: file, to: dmg)
            defer { try? FileManager.default.removeItem(at: dmg) }
            status("Installing the update...")
            try await Task.detached {
                var hash = SHA256()
                let handle = try FileHandle(forReadingFrom: dmg)
                while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
                guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == release.sha256.lowercased() else {
                    throw Failure("The download didn't match what GitHub published, so nothing was changed.")
                }
                try install(dmg: dmg, over: target)
            }.value
            // Opens the new app once this one has quit.
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunch.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                                  String(ProcessInfo.processInfo.processIdentifier), target.path]
            try relaunch.run()
            NSApp.terminate(nil)
        } catch {
            Log.app.error("update: \(error.localizedDescription, privacy: .public)")
            if !quiet { _ = ask("Capsay couldn't update: \(error.localizedDescription)", "OK") }
        }
    }

    @MainActor private static func ask(_ text: String, _ buttons: String...) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Capsay"
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
