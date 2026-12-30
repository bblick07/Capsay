import AppKit
import SwiftUI

/// Drawn over the screen while a task runs: a glowing edge and a ring around what is about to be
/// clicked (both click-through), plus a small pill with what is happening and Pause, Resume and
/// Stop, the only part that takes clicks. Capsay's windows are left out of the pictures the model sees.
@MainActor
final class TaskOverlay: ObservableObject {
    static let shared = TaskOverlay()

    static var runningHint: String { "Esc twice stops · mouse pauses · hold \(TalkKey.name) to steer" }

    /// The job, in the user's words, and how far it has got.
    @Published var goal = ""
    @Published var progress = ""
    /// The job waiting for this one to finish.
    @Published var next = ""
    @Published var caption = ""
    @Published var hint = TaskOverlay.runningHint
    @Published var paused = false
    /// In the overlay's own coordinates (top-left of its screen).
    @Published var target: CGRect?
    @Published var targetID = 0

    var onPause: () -> Void = {}
    var onResume: () -> Void = {}
    var onStop: () -> Void = {}

    private var glow: NSPanel?
    private var pill: NSPanel?
    private var screenFrame = CGRect.zero
    private static let pillSize = NSSize(width: 560, height: 88)

    func show(on area: CGRect?) {
        let screen = Self.screen(for: area)
        screenFrame = screen.frame
        if glow == nil {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: TaskGlowView(model: self))
            glow = panel
        }
        if pill == nil {
            let panel = UnfocusablePanel(contentRect: NSRect(origin: .zero, size: Self.pillSize),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let host = ClickThroughHost(rootView: TaskPillView(model: self))
            host.sizingOptions = []
            panel.contentView = host
            pill = panel
        }
        glow?.setFrame(screen.frame, display: true)
        pill?.setFrameOrigin(NSPoint(x: screen.frame.midX - Self.pillSize.width / 2, y: screen.frame.minY + 24))
        caption = "Getting started"
        goal = ""
        progress = ""
        hint = Self.runningHint
        paused = false
        target = nil
        glow?.orderFrontRegardless()
        pill?.orderFrontRegardless()
    }

    func hide() {
        glow?.orderOut(nil)
        pill?.orderOut(nil)
        target = nil
        caption = ""
        paused = false
    }

    nonisolated static func progress(part: Int, parts: Int, step: Int) -> String {
        [parts > 1 ? "Part \(part) of \(parts)" : "", step > 0 ? "Step \(step)" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var isShowing: Bool { glow?.isVisible == true }

    /// While Capsay clicks for the task, a click under the pill must reach the app.
    func setPillClickThrough(_ on: Bool) { pill?.ignoresMouseEvents = on }

    /// `rect` is in Accessibility's screen coordinates (top-left of the main screen).
    func step(_ text: String, rect: CGRect?) {
        caption = text
        target = rect.map { Self.local($0, screen: screenFrame, primaryHeight: NSScreen.screens.first?.frame.height ?? 0) }
        if target != nil { targetID += 1 }
    }

    /// Accessibility's top-left screen coordinates to the overlay's own, padded a little.
    nonisolated static func local(_ rect: CGRect, screen: CGRect, primaryHeight: CGFloat) -> CGRect {
        let top = primaryHeight - screen.maxY // this screen's top edge, in Accessibility's coordinates
        return CGRect(x: rect.minX - screen.minX, y: rect.minY - top, width: rect.width, height: rect.height).insetBy(dx: -6, dy: -6)
    }

    private static func screen(for area: CGRect?) -> NSScreen {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        if let area {
            let point = NSPoint(x: area.midX, y: primary - area.midY)
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) { return screen }
        }
        return NSScreen.main ?? NSScreen.screens[0]
    }
}

private struct TaskGlowView: View {
    @ObservedObject var model: TaskOverlay
    @State private var spin = false
    @State private var pulse = false

    private let colors: [Color] = [.blue, .purple, .pink, .orange, .cyan, .blue]

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(AngularGradient(colors: model.paused ? [.gray, .white, .gray] : colors, center: .center), lineWidth: 5)
                .blur(radius: 6)
                .hueRotation(.degrees(spin ? 360 : 0))
                .opacity(model.paused ? 0.5 : 0.9)
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(AngularGradient(colors: model.paused ? [.gray, .white, .gray] : colors, center: .center), lineWidth: 2)
                .hueRotation(.degrees(spin ? 360 : 0))

            if let target = model.target, !model.paused {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor, lineWidth: 3)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.12)))
                    // Crosshair at the point the pointer goes to.
                    Path { p in
                        p.move(to: CGPoint(x: target.width / 2 - 8, y: target.height / 2)); p.addLine(to: CGPoint(x: target.width / 2 + 8, y: target.height / 2))
                        p.move(to: CGPoint(x: target.width / 2, y: target.height / 2 - 8)); p.addLine(to: CGPoint(x: target.width / 2, y: target.height / 2 + 8))
                    }
                    .stroke(Color.accentColor, lineWidth: 1.5)
                }
                .shadow(color: .accentColor.opacity(0.8), radius: pulse ? 12 : 4)
                .scaleEffect(pulse ? 1.0 : 1.08)
                .frame(width: target.width, height: target.height)
                .offset(x: target.minX, y: target.minY)
                .id(model.targetID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { spin = true }
            withAnimation(.easeInOut(duration: 0.7).repeatForever()) { pulse = true }
        }
    }
}

private struct TaskPillView: View {
    @ObservedObject var model: TaskOverlay

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(model.paused ? Color.orange : Color.accentColor).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.goal).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    if !model.progress.isEmpty {
                        Text(model.progress).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().fixedSize()
                            .padding(.horizontal, 7).padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.22), in: Capsule())
                    }
                }
                Text(model.paused && !model.caption.hasPrefix("Now, or") ? "Paused" : model.caption).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(model.next.isEmpty || model.paused ? model.hint : model.next).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if model.paused {
                Button("Resume") { model.onResume() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Pause") { model.onPause() }
            }
            Button("Stop", role: .destructive) { model.onStop() }
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .frame(width: 540, height: 76)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.15)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.15), value: model.caption)
    }
}
