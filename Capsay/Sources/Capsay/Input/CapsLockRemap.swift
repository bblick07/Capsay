import Foundation
import IOKit
import IOKit.hidsystem

/// Maps the talk key (Caps Lock unless changed) to F18 in the HID layer while Capsay is listening.
///
/// An event tap alone cannot do push-to-talk on Caps Lock. The keyboard driver
/// toggles the lock state and LED before any event tap sees the key, and it
/// reports one `flagsChanged` per toggle, not a press and a release. Mapping
/// the key to F18 gives a plain keyDown / keyUp pair, and the lock state never
/// changes. The mapping needs no admin rights and is gone after a restart.
enum CapsLockRemap {
    private static let destination: Int64 = 0x7_0000_006D // Keyboard F18
    private static let srcKey = "HIDKeyboardModifierMappingSrc"
    private static let dstKey = "HIDKeyboardModifierMappingDst"

    /// A mapping the user already had for that key (e.g. Caps Lock to Escape), put back on restore.
    private static func savedKey(_ source: Int64) -> String {
        source == TalkKey.capsLock.usage ? "savedCapsLockDestination" : "savedDestination\(source)"
    }

    @discardableResult
    static func apply() -> Bool {
        let source = TalkKey.current.usage
        guard var mappings = current() else { return false }
        if let existing = mappings.first(where: { $0[srcKey] == source }) {
            if existing[dstKey] == destination { return true }
            UserDefaults.standard.set(existing[dstKey], forKey: savedKey(source))
        } else {
            UserDefaults.standard.removeObject(forKey: savedKey(source))
        }
        mappings.removeAll { $0[srcKey] == source }
        mappings.append([srcKey: source, dstKey: destination])
        return write(mappings)
    }

    /// Undoes every mapping of ours, including one for a talk key picked earlier.
    @discardableResult
    static func restore() -> Bool {
        guard var mappings = current() else { return false }
        let ours = mappings.filter { entry in entry[dstKey] == destination && TalkKey.allCases.contains { $0.usage == entry[srcKey] } }
        guard !ours.isEmpty else { return true }
        for source in ours.compactMap({ $0[srcKey] }) {
            mappings.removeAll { $0[srcKey] == source }
            if let saved = UserDefaults.standard.object(forKey: savedKey(source)) as? Int64 {
                mappings.append([srcKey: source, dstKey: saved])
            }
        }
        return write(mappings)
    }

    /// Switches Caps Lock itself off, in case it was already on when we took over the key.
    static func clearLockState() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else { return }
        IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), false)
        IOServiceClose(connect)
    }

    // MARK: - hidutil

    private static func current() -> [[String: Int64]]? {
        guard let out = hidutil(["property", "--get", "UserKeyMapping"]) else { return nil }
        // Prints "(null)" when unset, otherwise an old-style property list.
        guard let data = out.data(using: .utf8),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return out.contains("(null)") ? [] : nil }
        return list.map { entry in
            entry.compactMapValues { value in
                (value as? NSNumber)?.int64Value ?? (value as? String).flatMap(Int64.init)
            }
        }
    }

    private static func write(_ mappings: [[String: Int64]]) -> Bool {
        guard let json = try? JSONSerialization.data(withJSONObject: ["UserKeyMapping": mappings]),
              let text = String(data: json, encoding: .utf8) else { return false }
        return hidutil(["property", "--set", text]) != nil
    }

    private static func hidutil(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
