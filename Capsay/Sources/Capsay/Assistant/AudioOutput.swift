import CoreAudio
import Foundation

enum AudioOutput {
    /// True when the sound goes to headphones, so the microphone cannot hear it.
    static var isPrivate: Bool {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        var source = UInt32(0)
        size = 4
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        // The built-in jack says which it is; Bluetooth could be a speaker, so its name decides.
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &source) == noErr, source == 0x6864_706E /* 'hdpn' */ { return true }
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<CFString?>.size)
        address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let text = name?.takeRetainedValue() as String? else { return false }
        return text.range(of: #"(?i)airpods|headphone|headset|earbuds|buds|beats (?:studio|solo|fit|flex)|wh-\d|wf-\d|quietcomfort"#, options: .regularExpression) != nil
    }
}
