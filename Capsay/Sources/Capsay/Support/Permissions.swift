import AppKit
import AVFoundation
import ApplicationServices

/// Live microphone and Accessibility status. Polled because macOS posts no
/// notification when the user flips the Accessibility switch.
@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    private var timer: Timer?

    var microphoneGranted: Bool { microphone == .authorized }
    var allGranted: Bool { accessibility && microphoneGranted }

    func startPolling() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = 0.5 // lets macOS group the wake-ups
    }

    func refresh() {
        let ax = AXIsProcessTrusted()
        if ax != accessibility { accessibility = ax }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
    }

    /// Prompts the first time; afterwards macOS ignores prompts, so open System Settings.
    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refresh() }
            }
        } else {
            open("Privacy_Microphone")
        }
    }

    func requestAccessibility() {
        // The prompt is also what adds Capsay's row to the Accessibility list.
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        open("Privacy_Accessibility")
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
