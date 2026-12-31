import AppKit
import Carbon
import os

/// Global push-to-talk listener for the talk key, on its own thread so a busy
/// main thread can never stall typing or get the tap disabled.
final class KeyMonitor {
    var onPress: (@MainActor () -> Void)?
    var onRelease: (@MainActor () -> Void)?
    /// The press turned out to be half of Shift + talk key: forget it.
    var onCancel: (@MainActor () -> Void)?
    var onToggleConversation: (@MainActor () -> Void)?
    var onToggleHandsFree: (@MainActor () -> Void)?
    /// The talk key tapped twice by itself.
    var onDoubleTap: (@MainActor () -> Void)?
    /// Command tapped twice by itself.
    var onDoubleCommand: (@MainActor () -> Void)?
    var onEscape: (@MainActor () -> Void)?

    /// While true, Esc belongs to the conversation panel. Set from the main thread.
    var conversationOpen: Bool {
        get { openFlag.withLock { $0 } }
        set { openFlag.withLock { $0 = newValue } }
    }
    private let openFlag = OSAllocatedUnfairLock(initialState: false)

    /// While true, Return (or keypad Enter) with no modifiers answers yes to the open question.
    var confirming: Bool {
        get { confirmFlag.withLock { $0 } }
        set { confirmFlag.withLock { $0 = newValue } }
    }
    private let confirmFlag = OSAllocatedUnfairLock(initialState: false)
    var onConfirm: (@MainActor () -> Void)?

    private let triggerKey = Int64(kVK_F18) // what CapsLockRemap turns Caps Lock into
    private var tap: CFMachPort?
    private var swallowReturnUp = false // tap thread only
    private var runLoop: CFRunLoop?
    /// Whether the last key typed was a space, some other character, or neither. The key itself is not kept.
    private let lastInput = OSAllocatedUnfairLock(initialState: (kind: SmartSpace.LastInput.other, pid: pid_t(0), at: 0.0))

    func lastInput(in pid: pid_t) -> SmartSpace.LastInput {
        let l = lastInput.withLock { $0 }
        let now = ProcessInfo.processInfo.systemUptime
        // A click may have moved the cursor anywhere.
        let clicked = now - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown)
        return l.pid == pid && clicked < l.at ? l.kind : .other
    }

    /// Marks a paste, so "scratch that" can tell whether anything was typed or clicked since.
    func markPaste(in pid: pid_t) -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        lastInput.withLock { $0 = (.other, pid, now) }
        return now
    }

    var pasteMark: Double { lastInput.withLock { $0.at } }

    func untouched(since mark: Double) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let clicked = now - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown)
        return lastInput.withLock { $0.at } == mark && clicked < mark
    }

    /// Capsay pasted something that did not end in a space.
    func notePasted(in pid: pid_t) { lastInput.withLock { $0 = (.text, pid, ProcessInfo.processInfo.systemUptime) } }

    private func noteTyped(_ event: CGEvent) {
        let pid = pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
        var kind = SmartSpace.LastInput.other
        if event.flags.isDisjoint(with: [.maskCommand, .maskControl]) {
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
            if let c = String(utf16CodeUnits: chars, count: length).first {
                // Arrows, delete and function keys arrive as control or private-use characters.
                let v = c.unicodeScalars.first!.value
                kind = c.isWhitespace ? .space : v < 32 || v == 127 || (0xF700...0xF8FF).contains(v) ? .other : .text
            }
        }
        lastInput.withLock { $0 = (kind, pid, ProcessInfo.processInfo.systemUptime) }
    }

    private var machine = KeyStateMachine() // tap thread only
    private var doubleTap = DoubleTap() // tap thread only
    private var observers: [NSObjectProtocol] = []

    private(set) var isRunning = false

    /// Needs Accessibility. Returns false if the tap could not be created.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let monitor = Unmanaged<KeyMonitor>.fromOpaque(refcon!).takeUnretainedValue()
            return monitor.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Log.keys.error("event tap refused; Accessibility not granted?")
            return false
        }
        self.tap = tap
        isRunning = true

        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "capsay.keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()

        // Remap only once the tap works; otherwise Caps Lock would simply be dead.
        remap()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Self.remapQueue.async { self?.remap() } // runs hidutil; keep it off the main thread
            })
        }
        // A key-up is never delivered across sleep or a user switch, so end the hold here.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.forceRelease() })
        }
        return true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tap = nil
        runLoop = nil
        forceRelease()
        CapsLockRemap.restore()
    }

    /// True while macOS still delivers events to the tap (false after Accessibility is revoked).

    /// One at a time, so a wake and a new keyboard never run hidutil together.
    private static let remapQueue = DispatchQueue(label: "capsay.remap", qos: .userInteractive)

    private func remap() {
        if !CapsLockRemap.apply() { Log.keys.error("hidutil remap failed") }
        if TalkKey.current == .capsLock { CapsLockRemap.clearLockState() }
    }

    private func forceRelease() {
        perform { if let action = self.machine.reset() { self.send(action) } }
    }

    /// `machine` belongs to the tap thread.
    private func perform(_ block: @escaping () -> Void) {
        if let runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
            CFRunLoopWakeUp(runLoop)
        } else {
            block()
        }
    }

    private func send(_ action: KeyStateMachine.Action) {
        let handler: (@MainActor () -> Void)?
        switch action {
        case .press: handler = onPress
        case .release: handler = onRelease
        case .cancel: handler = onCancel
        case .toggleConversation: handler = onToggleConversation
        case .toggleHandsFree: handler = onToggleHandsFree
        case .doubleTap: handler = onDoubleTap
        case .escape: handler = onEscape
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { handler?() } }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass

        case .keyDown, .keyUp:
            if event.getIntegerValueField(.eventSourceUserData) == InputInjector.tag { return pass } // our own
            doubleTap.reset() // Command was part of a shortcut
            if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) != triggerKey { noteTyped(event) }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if confirming, code == Int64(kVK_Return) || code == Int64(kVK_ANSI_KeypadEnter),
               event.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]) {
                // Enter approves the card. Its key-up is swallowed too, so the app in front sees neither.
                if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    confirming = false
                    swallowReturnUp = true
                    let handler = onConfirm
                    DispatchQueue.main.async { MainActor.assumeIsolated { handler?() } }
                }
                return nil
            }
            if type == .keyUp, swallowReturnUp, code == Int64(kVK_Return) || code == Int64(kVK_ANSI_KeypadEnter) {
                swallowReturnUp = false
                return nil
            }
            let key: KeyStateMachine.Key
            if code == triggerKey { key = .trigger } else {
                if type == .keyDown { machine.typed() }
                if code == Int64(kVK_Escape) { key = .escape } else { return pass }
            }
            let flags = event.flags
            let outcome = machine.handle(
                key, down: type == .keyDown,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                shift: flags.contains(.maskShift), command: flags.contains(.maskCommand),
                otherModifiers: !flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate]),
                conversationOpen: conversationOpen, now: ProcessInfo.processInfo.systemUptime)
            if let action = outcome.action { send(action) }
            return outcome.consume ? nil : pass

        case .flagsChanged where event.getIntegerValueField(.keyboardEventKeycode) == TalkKey.current.keyCode:
            // A raw talk-key event means a keyboard the mapping has not reached yet
            // (just plugged in, or reconnected). Swallow it, undo the toggle and map it.
            Self.remapQueue.async { [weak self] in self?.remap() }
            return nil

        case .flagsChanged:
            if event.getIntegerValueField(.eventSourceUserData) == InputInjector.tag { return pass }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == Int64(kVK_Shift) || code == Int64(kVK_RightShift), event.flags.contains(.maskShift) {
                machine.shiftDown(command: event.flags.contains(.maskCommand), now: ProcessInfo.processInfo.systemUptime).forEach(send)
            }
            let tap = TapKey.current
            guard tap.keyCodes.contains(code) else { doubleTap.reset(); return pass }
            let now = ProcessInfo.processInfo.systemUptime
            let clicked = now - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown)
            let fired = doubleTap.command(
                down: event.flags.contains(tap.flag),
                alone: event.flags.isDisjoint(with: CGEventFlags([.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]).subtracting(tap.flag)), at: now, clickedAt: clicked)
            if fired, conversationOpen {
                let handler = onDoubleCommand
                DispatchQueue.main.async { MainActor.assumeIsolated { handler?() } }
            }
            return pass // never swallowed: Command must keep working everywhere

        default:
            return pass
        }
    }
}
