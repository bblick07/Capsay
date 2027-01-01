import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = Settings.shared
    private let state = AppState.shared
    private let permissions = Permissions.shared
    private let pipeline = TranscriptionPipeline()
    private let keys = KeyMonitor()
    private let recorder = AudioRecorder()
    private let hud = FloatingHUD()
    private let paster = PasteManager()
    private let conversation = ConversationModel()
    private lazy var conversationPanel = ConversationPanel(model: conversation) { [weak self] in self?.exitConversation() }

    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var tourWindow: NSWindow?
    private var feedbackWindow: NSWindow?
    private var subscriptions = Set<AnyCancellable>()
    private var signalSources: [DispatchSourceSignal] = []

    private var speechLoad: Task<Void, Never>?
    private var cleanupLoad: Task<Void, Never>?
    private var speechReady = false
    private var speechError: String?

    private let wake = WakeListener()
    private let interrupter = InterruptListener()
    /// This conversation was started by name, so it closes itself when nobody speaks.
    private var startedByName = false
    /// The name was said on its own: listen for one request, then stop.
    private var oneTurn = false
    private var announced = ContinuousClock.now - .seconds(60)
    private var closeAfterName: Task<Void, Never>?

    private enum Phase { case idle, recording, processing }
    private var phase = Phase.idle
    /// Where the current recording goes. Fixed when the key goes down.
    private enum Target { case paste, conversation }
    private var target = Target.paste
    /// The current recording was opened by hands-free mode, not by holding the key.
    private var autoRecording = false
    private var screenAsleep = false
    private lazy var handsFree = HandsFreeLoop(actions: .init(
        canListen: { [weak self] in self?.phase == .idle && self?.conversation.isOpen == true && self?.conversation.canListen == true },
        isSpeaking: { [weak self] in self?.conversation.isSpeaking == true },
        isAnswering: { [weak self] in self?.conversation.confirmation != nil },
        isRecording: { [weak self] in self?.autoRecording == true },
        begin: { [weak self] in self?.beginHandsFreeTurn() },
        finish: { [weak self] in
            self?.endDictation()
            if self?.oneTurn == true { self?.stopHandsFree(notice: nil) }
        },
        abandon: { [weak self] in self?.abandonHandsFreeTurn() },
        speechBegan: { [weak self] in
            guard let self else { return }
            if self.conversation.taskRunning { self.conversation.startListening() } // the task holds still while you talk
            self.conversation.speechBegan()
        },
        trim: { [weak self] in self?.recorder.keepLast(seconds: 1.2) },
        loudness: { [weak self] in self?.handsFreeLoudness() },
        idle: { [weak self] in self?.handsFreeWentQuiet() }))
    /// Hands-free dictation: types what is said, sentence after sentence. The microphone stays open while one
    /// is being typed, so talking straight on loses nothing. No AI chat, no commands.
    private lazy var dictation = HandsFreeLoop(actions: .init(
        canListen: { [weak self] in self?.dictating == true && self?.phase == .recording },
        isSpeaking: { false },
        isAnswering: { false },
        isRecording: { [weak self] in self?.dictationTurn == true },
        begin: { [weak self] in self?.dictationTurn = true },
        finish: { [weak self] in self?.typeWhatWasSaid() },
        abandon: { [weak self] in self?.dictationTurn = false },
        speechBegan: {},
        trim: { [weak self] in self?.recorder.keepLast(seconds: 1.2) },
        loudness: { [weak self] in self?.recorder.takeLoudness() },
        idle: { [weak self] in self?.stopDictating("Hands-free dictation off: nothing heard for 2 minutes") }))
    private var dictating = false, dictationTurn = false
    /// Sentences are typed one after another, in the order they were said.
    private var typing: Task<Void, Never>?
    private var pressedAt = ContinuousClock.now
    private var session = 0
    private var readyUntil: Task<Void, Never>?
    private var holdLimit: Task<Void, Never>?
    /// The last dictation pasted, for "scratch that".
    private var pasted: (pid: pid_t, length: Int, mark: Double)?
    private var preview: Task<Void, Never>?

    /// While a turn for the AI is recorded, shows what has been said so far, a moment behind.
    private func startPreview(session current: Int) {
        preview?.cancel()
        let recorder = recorder, pipeline = pipeline, terms = settings.vocabularyTerms
        preview = Task { [weak self] in
            var last = ""
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                let samples = Array((await recorder.snapshot()).suffix(25 * 16_000))
                guard samples.count > 8_000, !Task.isCancelled else { continue }
                let heard = await pipeline.listen(samples, vocabulary: terms)
                let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !Task.isCancelled, !text.isEmpty, text != last, let self, self.session == current, self.phase == .recording else { continue }
                last = text
                self.conversation.liveWords = text
            }
        }
    }


    /// Shorter than this is a tap, which works as the normal Caps Lock.
    private static let minimumHold: Duration = .milliseconds(250)
    private static let maximumHold: Duration = .seconds(295)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Every Accessibility request Capsay makes waits at most a second. Only the app element had
        // a limit; requests about a busy page's elements could wait macOS's default of about 6 s.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        ServerKey.migrate()
        setUpStatusItem()
        installSignalHandlers()
        AppWatcher.start()
        MusicDip.up() // left low by a crash
        // A new talk key: give the old one back and take the new one.
        Settings.shared.$talkKey.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.keys.isRunning else { return }
                self.keys.stop()
                self.keys.start()
            }.store(in: &subscriptions)
        Task { [weak self] in
            while true {
                await Updater.check(quiet: true) { text in self?.statusItem.button?.toolTip = text.isEmpty ? "Capsay" : text }
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
        if !UserDefaults.standard.bool(forKey: "tourSeen") {
            UserDefaults.standard.set(true, forKey: "tourSeen")
            showTour()
        }

        keys.onPress = { [weak self] in self?.beginDictation() }
        keys.onRelease = { [weak self] in self?.endDictation() }
        keys.onToggleConversation = { [weak self] in self?.toggleConversation() }
        keys.onCancel = { [weak self] in self?.cancelDictation() }
        keys.onToggleHandsFree = { [weak self] in self?.toggleHandsFree() }
        keys.onDoubleTap = { [weak self] in self?.doubleTalkKey() }
        keys.onDoubleCommand = { [weak self] in self?.doubleCommand() }
        keys.onEscape = { [weak self] in self?.exitConversation() }
        keys.onConfirm = { [weak self] in
            guard let self, self.conversation.confirmation != nil else { return }
            self.conversation.resolveConfirmation(true)
        }
        conversation.$confirmation.map { $0 != nil }.removeDuplicates()
            .sink { [weak self] waiting in self?.keys.confirming = waiting }.store(in: &subscriptions)
        conversation.level = { [weak recorder] in recorder?.level ?? 0 }
        conversation.stopListeningForGood = { [weak self] in self?.stopHandsFree(notice: "Hands-free off") }
        recorder.onInterruption = { [weak self] in
            guard let self else { return }
            if self.dictating { self.stopDictating("The microphone was disconnected") }
            else if self.autoRecording { self.stopHandsFree(notice: "The microphone was disconnected") } else { self.endDictation() }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopHandsFree(notice: nil); self?.stopDictating(nil) } // never listen to an unattended Mac
            }
        }

        permissions.startPolling()
        permissions.$accessibility.removeDuplicates()
            .sink { [weak self] granted in DispatchQueue.main.async { self?.accessibilityChanged(granted) } }
            .store(in: &subscriptions)
        permissions.$microphone.removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshStatus() } }
            .store(in: &subscriptions)
        state.$status.removeDuplicates()
            .sink { [weak self] in self?.showIcon($0) }.store(in: &subscriptions)

        settings.$sttModel.removeDuplicates()
            .sink { [weak self] in self?.loadSpeech($0) }.store(in: &subscriptions)
        Publishers.CombineLatest3(
            settings.$cleanupModel.removeDuplicates(), settings.$s1Styling.removeDuplicates(),
            settings.$ollamaModel.removeDuplicates())
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.loadCleanup($0, styling: $1, ollama: $2) }.store(in: &subscriptions)

        settings.$askModel.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.conversation.modelChanged() } }.store(in: &subscriptions)
        settings.$macControl.removeDuplicates().dropFirst().map { _ in () }
            .merge(with: settings.$actionModel.removeDuplicates().dropFirst().map { _ in () },
                   settings.$modelTier.removeDuplicates().dropFirst().map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.conversation.modelChanged() } }.store(in: &subscriptions)
        setUpListeners()
        TimerCenter.shared.onFire = { [weak self] text in
            self?.hud.showNotice(text)
            self?.conversation.announce(text)
        }
        settings.$voiceID.removeDuplicates().dropFirst().map { _ in () }
            .merge(with: settings.$butler.removeDuplicates().dropFirst().map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.conversation.refreshVoice() } }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.conversation.refreshVoice() }.store(in: &subscriptions)
        settings.$speakRepliesByDefault.removeDuplicates().dropFirst()
            .sink { [weak self] in self?.conversation.speakReplies = $0 }.store(in: &subscriptions)

        refreshStatus()
        // The first launch asks for them in the tour, with the reasons.
        if !permissions.allGranted, tourWindow == nil { showSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        wake.stop()
        interrupter.stop()
        conversation.close()
        VolumeDip.up()
        MusicDip.upNow()
        keys.stop() // gives Caps Lock back
        // Leaving the usual way frees the graphics memory while the cleanup model still uses it, and
        // llama.cpp then crashes on the way out. macOS takes all of it back anyway.
        UserDefaults.standard.synchronize()
        _exit(0)
    }

    /// Without this, `kill` or Ctrl-C would leave Caps Lock remapped.
    private func installSignalHandlers() {
        // Writing to a voice helper that just quit must fail, not end Capsay.
        signal(SIGPIPE, SIG_IGN)
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    private func accessibilityChanged(_ granted: Bool) {
        if granted, !keys.isRunning { keys.start() }
        if !granted, keys.isRunning { keys.stop() }
        refreshStatus()
    }

    // MARK: - Models

    private func loadSpeech(_ model: STTModel) {
        speechLoad?.cancel()
        let previous = speechLoad
        speechReady = false
        speechError = nil
        state.speechStatus = "Loading..."
        refreshStatus()
        speechLoad = Task {
            await previous?.value // never hold two models in memory
            guard !Task.isCancelled else { return }
            do {
                try await pipeline.loadSpeech(model) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.settings.sttModel == model, !self.speechReady else { return }
                        self.state.speechStatus = fraction < 1 ? "Downloading \(Int(fraction * 100))%" : "Preparing for this Mac..."
                        self.refreshStatus()
                    }
                }
                speechReady = true
                state.speechStatus = "Ready"
            } catch {
                guard !Task.isCancelled else { return }
                speechError = error.localizedDescription
                state.speechStatus = "Failed: \(error.localizedDescription)"
                Log.pipeline.error("speech load failed: \(error)")
            }
            refreshStatus()
        }
    }

    private func loadCleanup(_ model: CleanupModel, styling: S1Styling, ollama: String) {
        cleanupLoad?.cancel()
        let previous = cleanupLoad
        state.cleanupStatus = model == .none ? "Off" : "Loading..."
        cleanupLoad = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await pipeline.loadCleanup(model, styling: styling, ollamaModel: ollama) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.settings.cleanupModel == model, self.state.cleanupStatus != "Ready" else { return }
                        self.state.cleanupStatus = fraction < 1 ? "Downloading \(Int(fraction * 100))%" : "Verifying..."
                    }
                }
                state.cleanupStatus = model == .none ? "Off" : "Ready"
            } catch {
                guard !Task.isCancelled else { return }
                state.cleanupStatus = "Failed: \(error.localizedDescription)"
                Log.pipeline.error("cleanup load failed: \(error)")
            }
        }
    }

    // MARK: - Dictation

    private func beginDictation() {
        if dictating { return } // already listening: what is said while the key is held is typed anyway
        wake.yield()
        if autoRecording {
            // Holding the key during hands-free: this turn now ends on release instead of on a pause.
            autoRecording = false
            pressedAt = .now
            if conversation.taskRunning { conversation.startListening() } // the key holds the task still
            conversation.speechBegan()
            return
        }
        guard phase == .idle else { return }
        readyUntil?.cancel()
        target = conversation.isOpen ? .conversation : .paste
        guard permissions.microphoneGranted else {
            permissions.requestMicrophone()
            return hud.showNotice("Capsay needs the microphone")
        }
        guard speechReady else {
            return hud.showNotice(speechError == nil ? "Speech model: \(state.speechStatus)" : "Speech model failed to load")
        }
        phase = .recording
        session += 1
        let current = session
        pressedAt = .now
        state.status = .listening
        let recorder = recorder
        switch target {
        case .paste: hud.showListening { recorder.level }
        case .conversation: conversation.startListening(); startPreview(session: current) // also stops any reply being read aloud
        }
        recorder.start { [weak self] error in
            guard let self, let error, self.session == current, self.phase == .recording else { return }
            self.fail(error)
        }
        holdLimit = Task {
            try? await Task.sleep(for: Self.maximumHold)
            if !Task.isCancelled { endDictation() }
        }
        // Save the clipboard while the person talks, after the microphone has started.
        if target == .paste { DispatchQueue.main.async { [paster] in paster.prepare() } }
    }

    private var tapToggledAt: ContinuousClock.Instant?

    /// Shift followed the talk key: throw away what was being recorded.
    private func cancelDictation() {
        // A quick tap had already switched Caps Lock; switch it back.
        if let at = tapToggledAt, ContinuousClock.now - at < .seconds(0.5) { CapsLockState.toggle() }
        tapToggledAt = nil
        guard phase == .recording, !dictating else { return }
        session += 1
        VolumeDip.up()
        autoRecording = false
        preview?.cancel()
        holdLimit?.cancel()
        Task { _ = await recorder.stop() }
        phase = .idle
        if target == .conversation { conversation.listeningStopped() } else { hud.hide() }
        refreshStatus()
    }

    private func endDictation() {
        guard phase == .recording, !dictating else { return }
        phase = .processing
        VolumeDip.up()
        holdLimit?.cancel()
        let current = session
        let target = target
        let released = ContinuousClock.now
        let automatic = autoRecording
        autoRecording = false
        let tooShort = released - pressedAt < Self.minimumHold
        // A quick tap is the normal Caps Lock (not in the AI panel, where Caps Lock is for talking).
        if tooShort, target == .paste, !automatic, TalkKey.current == .capsLock {
            CapsLockState.toggle()
            tapToggledAt = .now
        }
        if !tooShort {
            state.status = .processing
            switch target {
            case .paste: hud.showTranscribing()
            case .conversation: conversation.startTranscribing()
            }
        }
        // Look at the text before the cursor while the speech is transcribed, not after.
        let before = target == .paste && !tooShort ? textBeforeCursor() : nil
        preview?.cancel()
        let speaking = preview
        Task {
            let samples = await recorder.stop() // first, so a late stop can't end the next recording
            await speaking?.value // the speech model is free again
            // Leaving the conversation mid-turn abandons it; nothing may be sent or pasted afterwards.
            guard session == current else { return }
            guard !tooShort else { return finish(notice: nil) }
            do {
                let result = try await pipeline.process(
                    samples, vocabulary: settings.vocabularyTerms, bypassCleanup: settings.bypassCleanup,
                    namesMayChange: { target == .conversation && !CommandRouter.isCommand($0) })
                guard session == current else { return }
                if target == .paste, VoiceShortcuts.isScratch(result.raw) { return scratch() }
                let saved = target == .paste ? VoiceShortcuts.snippet(for: result.raw, in: settings.snippets) : nil
                // Cleanup may empty a bare "uh, okay", which can still answer a question.
                guard saved != nil || !result.text.isEmpty || (target == .conversation && !result.raw.isEmpty)
                else { return finish(notice: automatic ? nil : "Nothing heard") }
                if target == .conversation {
                    finish(notice: nil)
                    conversation.hear(result.text, raw: result.raw)
                    return
                }
                let text = await spaced(saved ?? result.text, before: before)
                guard session == current else { return }
                paster.paste(text)
                notePasted(text)
                let total = (ContinuousClock.now - released).milliseconds
                let seconds = Double(samples.count) / AudioRecorder.sampleRate
                state.lastTiming = String(
                    format: "%.1f s of speech: %.0f ms total (speech %.0f, cleanup %.0f)",
                    seconds, total, result.sttMs, result.cleanupMs)
                Log.pipeline.info("\(self.state.lastTiming, privacy: .public)")
                finish(notice: nil, pasted: true)
            } catch {
                guard session == current else { return }
                Log.pipeline.error("dictation failed: \(error)")
                fail(error)
            }
        }
    }

    // MARK: Hands-free dictation

    /// The talk key tapped twice: hands-free dictation on or off. In the AI panel the key is for talking to it.
    private func doubleTalkKey() {
        // The first tap switched Caps Lock; switch it back.
        if let at = tapToggledAt, ContinuousClock.now - at < .seconds(1) { CapsLockState.toggle() }
        tapToggledAt = nil
        if dictating { return stopDictating("Hands-free dictation off") }
        guard !conversation.isOpen else { return }
        if phase == .recording { cancelDictation() } // what the second tap began
        Task {
            // Its microphone has to be closed first, and a dictation still being typed comes first too.
            _ = await recorder.stop()
            while phase == .processing { try? await Task.sleep(for: .milliseconds(20)) }
            startDictating()
        }
    }

    private func startDictating() {
        guard !dictating, !conversation.isOpen, phase == .idle else { return }
        guard permissions.microphoneGranted else {
            permissions.requestMicrophone()
            return hud.showNotice("Capsay needs the microphone")
        }
        guard speechReady else {
            return hud.showNotice(speechError == nil ? "Speech model: \(state.speechStatus)" : "Speech model failed to load")
        }
        wake.yield()
        readyUntil?.cancel()
        dictating = true
        dictationTurn = false
        target = .paste
        phase = .recording
        session += 1
        let current = session
        state.status = .listening
        NSSound(named: "Tink")?.play()
        let recorder = recorder
        hud.staysListening = true
        hud.showListening { recorder.level }
        recorder.start { [weak self] error in
            guard let self, let error, self.session == current, self.dictating else { return }
            self.stopDictating(error.localizedDescription)
        }
        MusicDip.down()
        dictation.idleLimit = 120
        dictation.start()
    }

    /// What was said up to now is still typed.
    private func stopDictating(_ notice: String?) {
        guard dictating else { return }
        let midSentence = dictation.isHearing
        dictation.stop()
        MusicDip.up()
        dictating = false
        dictationTurn = false
        hud.staysListening = false
        let recorder = recorder, before = typing
        let rest = Task { await recorder.stop() }
        phase = .idle
        if midSentence { typing = Task { await before?.value; await self.type(await rest.value) } }
        if let notice { hud.showNotice(notice) } else { hud.hide() }
        refreshStatus()
    }

    private func typeWhatWasSaid() {
        dictationTurn = false // the loop starts on the next sentence at once
        let recorder = recorder, before = typing
        let said = Task { await recorder.take() }
        typing = Task { await before?.value; await self.type(await said.value) }
    }

    private func type(_ samples: [Float]) async {
        do {
            let result = try await pipeline.process(
                samples, vocabulary: settings.vocabularyTerms, bypassCleanup: settings.bypassCleanup, namesMayChange: { _ in false })
            if VoiceShortcuts.isScratch(result.raw) { return hud.showNotice(scratched()) }
            let saved = VoiceShortcuts.snippet(for: result.raw, in: settings.snippets)
            guard saved != nil || !result.text.isEmpty else { return }
            let text = await spaced(saved ?? result.text, before: textBeforeCursor())
            paster.paste(text)
            notePasted(text)
            try? await Task.sleep(for: .milliseconds(150)) // the paste lands before the next one looks at the text
        } catch {
            Log.pipeline.error("dictation failed: \(error)")
            hud.showNotice(error.localizedDescription)
        }
    }

    private func notePasted(_ text: String) {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let mark = keys.markPaste(in: pid)
        if text.last?.isWhitespace == false { keys.notePasted(in: pid) }
        pasted = (pid, text.count, text.last?.isWhitespace == false ? keys.pasteMark : mark)
    }

    private func textBeforeCursor() -> (pid: pid_t, read: Task<SmartSpace.Before, Never>)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier, browser = AXScanner.isBrowser(app)
        return (pid, Task.detached(priority: .userInitiated) { SmartSpace.read(pid: pid, isBrowser: browser) })
    }

    /// Takes back the last paste, but only if nothing has been typed or clicked since.
    private func scratch() { finish(notice: scratched()) }

    private func scratched() -> String {
        guard let last = pasted, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == last.pid, keys.untouched(since: last.mark)
        else { return "Nothing to remove: you've typed, clicked or changed apps since" }
        pasted = nil
        // Cmd-Z does nothing in a terminal, so erase the characters there.
        if ActionPolicy.terminals.contains(app.bundleIdentifier ?? "") {
            if let back = Shortcut(["delete"]) { for _ in 0..<last.length { _ = InputInjector.press(back) } }
        } else if let undo = Shortcut(["cmd", "z"]) {
            _ = InputInjector.press(undo)
        }
        return "Removed"
    }

    /// Adds a space in front when the cursor sits right after existing text.
    private func spaced(_ text: String, before: (pid: pid_t, read: Task<SmartSpace.Before, Never>)?) async -> String {
        guard let before, NSWorkspace.shared.frontmostApplication?.processIdentifier == before.pid else {
            // The app changed while transcribing: look again.
            guard let fresh = textBeforeCursor() else { return text }
            return await spaced(text, before: fresh)
        }
        let found = await before.read.value
        return SmartSpace.prefix(for: text, before: found, last: keys.lastInput(in: before.pid)) + text
    }

    private func fail(_ error: Error) {
        if target == .conversation {
            finish(notice: nil)
            conversation.cancelTurn(error: error)
        } else {
            finish(notice: error.localizedDescription)
        }
    }

    private func finish(notice: String?, pasted: Bool = false) {
        preview?.cancel()
        if phase == .recording { Task { _ = await recorder.stop() } }
        holdLimit?.cancel()
        phase = .idle
        if target == .conversation { conversation.cancelTurn() }
        if let notice { hud.showNotice(notice) } else { hud.hide() }
        guard pasted else { return refreshStatus() }
        state.status = .ready
        readyUntil = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { refreshStatus() }
        }
    }

    // MARK: - Conversation

    private func toggleConversation() {
        if conversation.isOpen { exitConversation() } else { enterConversation() }
    }

    private func enterConversation() {
        guard !conversation.isOpen else { return }
        stopDictating(nil)
        keys.conversationOpen = true
        conversationPanel.show()
        conversation.open()
    }

    // MARK: Name and interruptions

    private func setUpListeners() {
        let vocabulary: () -> [String] = { [settings] in settings.vocabularyTerms + [settings.assistantName] }
        wake.name = { [settings] in settings.assistantName }
        wake.mayListen = { [weak self] in
            guard let self else { return false }
            return self.speechReady && self.permissions.microphoneGranted && self.phase == .idle && !self.handsFree.isOn
                && !self.conversation.isSpeaking && (self.conversation.status == .ready || self.conversation.status == .confirming) && Date() > self.conversation.quietUntil && !self.screenAsleep
        }
        wake.transcribe = { [pipeline] samples in await pipeline.listen(samples, vocabulary: vocabulary()) }
        wake.onHeardName = { [weak self] in
            guard let self, self.phase == .idle else { return }
            self.announced = .now
            NSSound(named: "Tink")?.play()
            self.hud.showNotice("Listening…")
        }
        wake.onWake = { [weak self] rest in self?.called(rest) }
        interrupter.isSpeaking = { [weak self] in self?.conversation.isSpeaking == true && self?.handsFree.isOn == true }
        interrupter.spokenText = { [weak self] in self?.conversation.spokenText ?? "" }
        interrupter.name = { [settings] in settings.assistantName }
        interrupter.transcribe = { [pipeline] samples in await pipeline.listen(samples, vocabulary: vocabulary()) }
        interrupter.onInterrupt = { [weak self] in self?.conversation.interrupt() }
        settings.$wakeWord.removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async { if on { self?.wake.start() } else { self?.wake.stop() } }
        }.store(in: &subscriptions)
        settings.$interrupting.removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async { if on { self?.interrupter.start() } else { self?.interrupter.stop() } }
        }.store(in: &subscriptions)
        let center = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.willSleepNotification, true), (NSWorkspace.sessionDidResignActiveNotification, true),
                               (NSWorkspace.screensDidWakeNotification, false), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.screenAsleep = asleep } }
        }
    }

    /// Someone said the name. It buys one request: the next one needs the name again.
    private func called(_ rest: String) {
        guard phase == .idle, !handsFree.isOn else { return }
        if !conversation.isOpen { startedByName = true }
        if ContinuousClock.now - announced > .seconds(14) { NSSound(named: "Tink")?.play() }
        announced = .now - .seconds(60)
        enterConversation()
        closeWhenQuiet()
        guard !rest.isEmpty else {
            oneTurn = true
            conversation.handsFree = true
            handsFree.idleLimit = 8
            handsFree.start()
            return
        }
        Task {
            let text = settings.bypassCleanup ? rest : await pipeline.polish(rest)
            guard conversation.isOpen else { return }
            conversation.hear(text, raw: rest)
        }
    }

    /// A panel the name opened closes by itself after a quiet minute, so follow-ups still have the context.
    private func closeWhenQuiet() {
        closeAfterName?.cancel()
        closeAfterName = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, !Task.isCancelled, self.startedByName, self.conversation.isOpen else { return }
            if self.phase == .idle, !self.handsFree.isOn, self.conversation.status == .ready, !self.conversation.isSpeaking { self.exitConversation() }
            else { self.closeWhenQuiet() }
        }
    }

    // MARK: Hands-free

    /// With the panel open, Command tapped twice switches hands-free on or off and leaves the panel as it is.
    private func doubleCommand() {
        guard conversation.isOpen else { return }
        startedByName = false
        toggleHandsFree()
        if handsFree.isOn { NSSound(named: "Tink")?.play() }
    }

    private func toggleHandsFree() {
        if handsFree.isOn { return stopHandsFree(notice: nil) }
        guard permissions.microphoneGranted else {
            permissions.requestMicrophone()
            return hud.showNotice("Capsay needs the microphone")
        }
        guard speechReady else { return hud.showNotice("Speech model: \(state.speechStatus)") }
        enterConversation()
        conversation.handsFree = true
        startedByName = false
        handsFree.idleLimit = 120
        handsFree.start()
    }

    private func stopHandsFree(notice: String?) {
        guard handsFree.isOn else { return }
        handsFree.stop()
        MusicDip.up()
        oneTurn = false
        conversation.handsFree = false
        if let notice { hud.showNotice(notice) }
        refreshStatus()
    }

    private func handsFreeWentQuiet() {
        if conversation.taskRunning { return handsFree.stillHere() } // a long task isn't silence
        if oneTurn { return stopHandsFree(notice: nil) } // back to waiting for the name
        stopHandsFree(notice: handsFree.idleLimit > 60 ? "Hands-free off: nothing heard for 2 minutes" : nil)
    }

    private func beginHandsFreeTurn() {
        guard phase == .idle, conversation.isOpen else { return }
        MusicDip.down()
        target = .conversation
        phase = .recording
        autoRecording = true
        session += 1
        let current = session
        pressedAt = .now
        state.status = .listening
        conversation.waitForSpeech()
        if !conversation.taskRunning { startPreview(session: current) } // the panel is hidden during a task
        recorder.start { [weak self] error in
            guard let self, let error, self.session == current, self.phase == .recording else { return }
            self.stopHandsFree(notice: error.localizedDescription)
        }
    }

    private func abandonHandsFreeTurn() {
        guard autoRecording else { return }
        VolumeDip.up()
        autoRecording = false
        session += 1
        preview?.cancel()
        Task { _ = await recorder.stop() }
        phase = .idle
        conversation.listeningStopped()
        refreshStatus()
    }

    /// Also notices when something else took over, such as a click on Confirm.
    private func handsFreeLoudness() -> Double? {
        switch conversation.status {
        case .listening: break
        case .acting where conversation.hearsTask && !conversation.isSpeaking: break
        case .ready, .confirming: conversation.waitForSpeech() // a card opened or closed under the open microphone
        default:
            abandonHandsFreeTurn()
            return nil
        }
        return recorder.takeLoudness()
    }

    private func exitConversation() {
        guard conversation.isOpen else { return }
        // While a task works the Mac, Esc twice stops it instead of closing the panel.
        if conversation.taskRunning { return conversation.escapeDuringTask() }
        stopHandsFree(notice: nil)
        keys.conversationOpen = false
        if target == .conversation, phase != .idle {
            session += 1 // whatever this turn was doing is now stale
            holdLimit?.cancel()
            preview?.cancel()
            if phase == .recording { Task { _ = await recorder.stop() } }
            phase = .idle
        }
        conversation.close()
        conversationPanel.hide()
        refreshStatus()
    }

    private func refreshStatus() {
        guard phase == .idle else { return }
        if !permissions.allGranted {
            state.status = .needsPermission
        } else if let speechError {
            state.status = .failed(speechError)
        } else if !speechReady {
            state.status = .loading("Speech model: \(state.speechStatus)")
        } else {
            state.status = .idle
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func showIcon(_ status: AppStatus) {
        let image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: status.title)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "Capsay: \(status.title)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: state.status.title, action: nil, keyEquivalent: "").isEnabled = false
        if !state.lastTiming.isEmpty {
            menu.addItem(withTitle: state.lastTiming, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        let ask = menu.addItem(
            withTitle: conversation.isOpen ? "Close Ask AI (Shift + \(TalkKey.name))" : "Ask AI (Shift + \(TalkKey.name))",
            action: #selector(menuToggleConversation), keyEquivalent: "")
        ask.target = self
        let free = menu.addItem(
            withTitle: "Hands-Free (Command + Shift + \(TalkKey.name))", action: #selector(menuToggleHandsFree), keyEquivalent: "")
        free.target = self
        free.state = handsFree.isOn ? .on : .off
        let typed = menu.addItem(
            withTitle: "Hands-Free Dictation (tap \(TalkKey.name) twice)", action: #selector(menuToggleDictating), keyEquivalent: "")
        typed.target = self
        typed.state = dictating ? .on : .off
        let name = menu.addItem(withTitle: "Listen for \"Hey \(settings.assistantName)\"", action: #selector(toggleWakeWord), keyEquivalent: "")
        name.target = self
        name.state = settings.wakeWord ? .on : .off
        let control = menu.addItem(withTitle: "Mac Control", action: #selector(toggleMacControl), keyEquivalent: "")
        control.target = self
        control.state = settings.macControl ? .on : .off
        let speak = menu.addItem(withTitle: "Speak AI Replies", action: #selector(toggleSpeakReplies), keyEquivalent: "")
        speak.target = self
        speak.state = conversation.speakReplies ? .on : .off
        menu.addItem(.separator())
        let bypass = menu.addItem(withTitle: "Skip Cleanup (Fastest)", action: #selector(toggleBypass), keyEquivalent: "")
        bypass.target = self
        bypass.state = settings.bypassCleanup ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show Tour...", action: #selector(showTour), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Send Feedback...", action: #selector(sendFeedback), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings...", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Check for Updates... (\(Updater.current))", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Capsay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func checkForUpdates() {
        Task { await Updater.check { [weak self] text in self?.statusItem.button?.toolTip = text.isEmpty ? "Capsay" : text } }
    }

    @objc private func menuToggleConversation() { toggleConversation() }
    @objc private func menuToggleHandsFree() { toggleHandsFree() }
    @objc private func menuToggleDictating() {
        if dictating { return stopDictating("Hands-free dictation off") }
        exitConversation()
        startDictating()
    }
    @objc private func toggleWakeWord() { settings.wakeWord.toggle() }
    @objc private func toggleMacControl() { settings.macControl.toggle() }
    @objc private func toggleSpeakReplies() { conversation.speakReplies.toggle() }
    @objc private func toggleBypass() { settings.bypassCleanup.toggle() }

    private func addEditMenu() {
        // A menu bar app has no main menu, so Command-V (how dictation is typed) would do nothing in its own windows.
        if NSApp.mainMenu == nil {
            let main = NSMenu(), edit = NSMenu(title: "Edit")
            edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
            NSApp.mainMenu = main
        }
    }

    @objc func showTour() {
        addEditMenu()
        if tourWindow?.isVisible != true { // a reopened tour starts at the beginning
            let window = NSWindow(contentViewController: NSHostingController(rootView: TourView { [weak self] in
                self?.tourWindow?.close()
                if self?.permissions.allGranted == false { self?.showSettings() }
            }))
            window.title = "Capsay Tour"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            tourWindow = window
        }
        NSApp.activate()
        tourWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func sendFeedback() {
        addEditMenu()
        if feedbackWindow?.isVisible != true { // a reopened form starts empty
            let window = NSWindow(contentViewController: NSHostingController(rootView: FeedbackView { [weak self] in self?.feedbackWindow?.close() }))
            window.title = "Send Feedback"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            feedbackWindow = window
        }
        NSApp.activate()
        feedbackWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings() {
        addEditMenu()
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "Capsay Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
