import AppKit
import SwiftUI

@MainActor
final class HUDModel: ObservableObject {
    enum Phase: Equatable { case listening, transcribing, notice(String) }
    @Published var phase: Phase = .listening
    @Published var levels = [CGFloat](repeating: 0, count: HUDModel.bars)
    static let bars = 28
}

/// A pill at the bottom of the active screen. The panel never becomes key or
/// main and ignores the mouse, so the cursor stays where the user is typing.
@MainActor
final class FloatingHUD {
    private let model = HUDModel()
    private let panel: NSPanel
    private var meter: Timer?
    private var hideTask: Task<Void, Never>?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 92),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(model: model))
    }

    func showListening(level: @escaping () -> Float) {
        model.levels = [CGFloat](repeating: 0, count: HUDModel.bars)
        model.phase = .listening
        present()
        meter?.invalidate()
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model else { return }
                // Perceptual scale: -50 dB is empty, -8 dB is full.
                let db = 20 * log10(max(level(), 0.00001))
                let value = CGFloat(max(0, min(1, (db + 50) / 42)))
                model.levels.removeFirst()
                model.levels.append(value)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        meter = timer
    }

    func showTranscribing() {
        stopMeter()
        model.phase = .transcribing
        present()
    }

    func showNotice(_ text: String) {
        if staysListening, meter != nil { return brief(text) }
        stopMeter()
        model.phase = .notice(text)
        present()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { hide() }
        }
    }

    /// Hands-free dictation is on: a notice gives way to the waveform again, so an open microphone always shows.
    var staysListening = false

    private func brief(_ text: String) {
        model.phase = .notice(text)
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled, meter != nil { model.phase = .listening }
        }
    }

    func hide() {
        stopMeter()
        hideTask?.cancel()
        hideTask = nil
        panel.orderOut(nil)
    }

    private func stopMeter() {
        meter?.invalidate()
        meter = nil
    }

    private func present() {
        hideTask?.cancel()
        hideTask = nil
        // NSScreen.main is the screen with the focused window, not the primary display.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame, size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 4))
        panel.orderFrontRegardless()
    }
}

struct HUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        content
            .frame(height: 38)
            .padding(.horizontal, 18)
            .background(Capsule().fill(Color(red: 0.07, green: 0.08, blue: 0.10).opacity(0.94)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .listening:
            Waveform(levels: model.levels).frame(width: 152, height: 24)
                .accessibilityLabel("Listening")
        case .transcribing:
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                label("Transcribing...")
            }
        case .notice(let text):
            label(text.count > 70 ? text.prefix(69) + "…" : text)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
    }
}

private struct Waveform: View {
    let levels: [CGFloat]

    var body: some View {
        Canvas { context, size in
            let slot = size.width / CGFloat(levels.count)
            for (i, level) in levels.enumerated() {
                let height = max(3, level * size.height)
                let rect = CGRect(x: CGFloat(i) * slot + slot * 0.22, y: (size.height - height) / 2,
                                  width: slot * 0.56, height: height)
                let recency = CGFloat(i) / CGFloat(levels.count - 1)
                context.fill(Path(roundedRect: rect, cornerRadius: slot * 0.28),
                             with: .color(Color(red: 0.45, green: 0.86, blue: 0.75).opacity(0.35 + 0.65 * recency)))
            }
        }
    }
}
