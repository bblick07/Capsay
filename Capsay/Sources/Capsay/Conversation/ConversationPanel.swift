import AppKit
import Combine
import SwiftUI

/// Floating, draggable, and never focused: the app the user was typing in stays active.
@MainActor
final class ConversationPanel {
    private static let size = NSSize(width: 400, height: 520)
    private static let originKey = "conversationPanelOrigin"
    private let panel: NSPanel
    private var hiding: AnyCancellable?

    init(model: ConversationModel, onClose: @escaping () -> Void) {
        panel = UnfocusablePanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // glass draws its own
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = ClickThroughHost(rootView: ConversationOverlayView(model: model, onClose: onClose))
        host.sizingOptions = []
        panel.contentView = host
        panel.setContentSize(Self.size)
        // While a task works the screen the panel steps aside (it covered Amazon's Add to Cart);
        // it comes back for a question, and when the task ends.
        hiding = model.$taskRunning.combineLatest(model.$confirmation.map { $0 != nil })
            .removeDuplicates { $0 == $1 }
            .receive(on: RunLoop.main)
            .sink { [weak self, weak model] running, asking in
                guard let self, let model, model.isOpen else { return }
                if running && !asking { self.panel.orderOut(nil) } else { self.panel.orderFrontRegardless() }
            }
        model.executor.setPanelClickThrough = { [weak panel] on in
            panel?.ignoresMouseEvents = on
            TaskOverlay.shared.setPillClickThrough(on) // the task pill must not catch a click meant for the app
        }
    }

    func show() {
        panel.setFrameOrigin(restingOrigin())
        panel.orderFrontRegardless()
    }

    func hide() {
        guard panel.isVisible else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.originKey)
        panel.orderOut(nil)
    }

    /// Where the user left it, if that is still on a screen; otherwise bottom right of the active one.
    private func restingOrigin() -> NSPoint {
        if let saved = UserDefaults.standard.string(forKey: Self.originKey) {
            let frame = NSRect(origin: NSPointFromString(saved), size: Self.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(frame) }) { return frame.origin }
        }
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        return NSPoint(x: area.maxX - Self.size.width - 16, y: area.minY + 16)
    }
}

final class UnfocusablePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Buttons react to the first click even though the panel is never the key window.
final class ClickThroughHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Drags the window. Put behind the header.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}
