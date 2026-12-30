import AudioToolbox
import CoreAudio

/// Turns the Mac down while someone talks to hands-free, and back to where it was afterwards.
@MainActor
enum VolumeDip {
    private static var before: (device: AudioDeviceID, level: Float)?
    private static var lowered: Float = 0

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private static func speaker() -> AudioDeviceID? {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var at = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &at, 0, nil, &size, &device) == noErr && device != 0 ? device : nil
    }

    private static func level(_ device: AudioDeviceID) -> Float? {
        var value = Float(0), size = UInt32(MemoryLayout<Float>.size), at = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        return AudioObjectGetPropertyData(device, &at, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func set(_ device: AudioDeviceID, _ level: Float) {
        var value = level, at = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        AudioObjectSetPropertyData(device, &at, 0, nil, UInt32(MemoryLayout<Float>.size), &value)
    }

    static var current: Float? { speaker().flatMap(level) }

    static func down() {
        guard before == nil, let device = speaker(), let now = level(device), now > 0.05 else { return } // a screen's speakers may have no volume of their own
        before = (device, now)
        set(device, now * 0.3)
        lowered = level(device) ?? now * 0.3
    }

    static func up() {
        guard let (device, level) = before else { return }
        before = nil
        // Changed by hand in the meantime: theirs stays.
        if let now = self.level(device), abs(now - lowered) < 0.02 { set(device, level) }
    }
}
