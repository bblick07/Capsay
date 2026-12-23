import Carbon
import CoreGraphics
import Foundation

/// The key held to talk. It is mapped to F18 while Capsay listens, so whichever is picked,
/// Shift with it opens Ask AI and Command + Shift with it is hands-free.
enum TalkKey: String, CaseIterable, Identifiable {
    case capsLock, rightCommand, rightOption, rightControl

    var id: String { rawValue }
    static var current: TalkKey { UserDefaults.standard.string(forKey: "talkKey").flatMap(TalkKey.init) ?? .capsLock }
    static var name: String { current.title }

    var title: String {
        switch self {
        case .capsLock: "Caps Lock"
        case .rightCommand: "Right Command"
        case .rightOption: "Right Option"
        case .rightControl: "Right Control"
        }
    }

    /// The HID usage the remap moves to F18.
    var usage: Int64 {
        switch self {
        case .capsLock: 0x7_0000_0039
        case .rightCommand: 0x7_0000_00E7
        case .rightOption: 0x7_0000_00E6
        case .rightControl: 0x7_0000_00E4
        }
    }

    var keyCode: Int64 {
        switch self {
        case .capsLock: Int64(kVK_CapsLock)
        case .rightCommand: Int64(kVK_RightCommand)
        case .rightOption: Int64(kVK_RightOption)
        case .rightControl: Int64(kVK_RightControl)
        }
    }
}

/// The key tapped twice, with Ask AI open, to switch hands-free.
enum TapKey: String, CaseIterable, Identifiable {
    case command, option, control, off

    var id: String { rawValue }
    static var current: TapKey { UserDefaults.standard.string(forKey: "tapKey").flatMap(TapKey.init) ?? .command }

    var title: String {
        switch self {
        case .command: "Command"
        case .option: "Option"
        case .control: "Control"
        case .off: "Off"
        }
    }

    var keyCodes: [Int64] {
        switch self {
        case .command: [Int64(kVK_Command), Int64(kVK_RightCommand)]
        case .option: [Int64(kVK_Option), Int64(kVK_RightOption)]
        case .control: [Int64(kVK_Control), Int64(kVK_RightControl)]
        case .off: []
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .command: .maskCommand
        case .option: .maskAlternate
        case .control: .maskControl
        case .off: []
        }
    }
}
