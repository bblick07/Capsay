import AppKit
import Combine
import Foundation

@MainActor
final class ConversationModel: ObservableObject {
    enum Status: Equatable {
        case ready, listening, thinking, replying, acting, confirming, preparing(String)

        var label: String {
            switch self {
            case .ready: return "Hold \(TalkKey.name) to speak"
            case .listening: return "Listening..."
            case .thinking: return "Thinking..."
            case .replying: return "Replying..."
            case .acting: return "Working..."
            case .confirming: return "Waiting for you"
            case .preparing(let what): return what
            }
        }
    }

    @Published private(set) var messages: [ChatMessage] = [] { didSet { DebugFeed.chat(messages) } }
    @Published private(set) var status: Status = .ready
    @Published private(set) var isOpen = false
    @Published private(set) var modelName = ""
    /// Listening by itself, turn after turn. Driven by HandsFreeLoop.
    @Published var handsFree = false
    /// Set by the app: "stop listening" turns hands-free off.
    var stopListeningForGood: () -> Void = {}
    /// What is being said, as far as it is understood, while the person is still talking.
    @Published var liveWords = ""
    @Published var speakReplies: Bool { didSet { if !speakReplies { speaker.stop() } } }
    /// A step that needs the user's click before it runs.
    struct Confirmation: Equatable, Identifiable {
        let id = UUID()
        let question: String
        let topic: SpokenAnswer.Topic
        let shown = ContinuousClock.now
    }
    @Published private(set) var confirmation: Confirmation?
    /// What was heard instead of a yes or no, shown on the card.
    @Published private(set) var unclearAnswer: String?
    private var answer: CheckedContinuation<Bool, Never>?
    private var confirmationTimeout: Task<Void, Never>?
    let executor = ActionExecutor()
    private let direct = DirectControls()

    /// Live mic level while listening, for the status pill.
    var level: () -> Float = { 0 }

    private let settings = Settings.shared
    private let speaker = ReplySpeaker()
    private var reply: Task<Void, Never>?
    private var preparation: Task<OllamaModel, Error>?
    private var lastSearch: String?
    /// Loading the small model in the background; must finish before another is loaded beside it.
    private var warming: Task<Void, Never>?
    /// When a model last answered; Ollama unloads it after five idle minutes.
    private var lastModelUse = Date()
    /// The day the last calendar answer was about, so "no, Thursday the 17th" corrects it.
    private var lastAgendaDay: Date?
    /// Streamed text not yet on screen. Showing it every 50 ms instead of every token keeps
    /// the panel from redrawing (and re-parsing the Markdown) a hundred times a second.
    private var unshown = ""
    private var unshownID: UUID?
    private var showing: Task<Void, Never>?

    /// The chosen voice changed, or one was downloaded.
    func refreshVoice() { speaker.refreshVoice(); if isOpen { speaker.prepareVoice() } }

    init() {
        speakReplies = Settings.shared.speakRepliesByDefault
        executor.remind = { [direct] text in
            return try await direct.run(DirectRequest.reminding(text) ?? .reminder(text, nil))?.text ?? ""
        }
        direct.confirm = { [weak self] question, topic in await self?.ask(question, topic) ?? false }
        executor.confirm = { [weak self] question, topic in await self?.ask(question, topic) ?? false }
    }

    // MARK: Lifecycle

    func open() {
        isOpen = true
        AppWatcher.prepareBrowsers = true
        status = .ready
        Task { await direct.refreshShortcuts() }
        speaker.prepareVoice()
        lastModelUse = Date()
        prepare()
    }

    func close() {
        liveWords = ""
        isOpen = false
        waiting = []
        unsure = nil
        VolumeDip.up()
        AppWatcher.prepareBrowsers = false
        warming?.cancel()
        cancelReply()
        executor.releaseBrowsers()
        status = .ready
    }

    private enum Kind { case ask, act }

    /// Loads the small model so the first question is quick. If the action model is still
    /// warm from a moment ago, it answers instead and nothing is reloaded.
    private func prepare() {
        let max = ModelTier.current.oneModel
        let task = Task { () -> OllamaModel in
            if settings.macControl, let warm = await warmActionModel() { return warm }
            // Gemma E4B has one model for both: load it with the actions checkpoint, so commands stay quick.
            return try await resolve(max && settings.macControl ? .act : .ask)
        }
        preparation = task
        warming = Task {
            do {
                let model = try await task.value
                if case .preparing = status { status = reply == nil ? .ready : .thinking }
                guard isOpen, preparation == task, reply == nil, await !OllamaClient.running().contains(model.name) else { return }
                if max && settings.macControl { await ActionEngine.warm(model) } else { await ConversationEngine.warm(model) }
            } catch {
                guard preparation == task, isOpen else { return }
                if case .preparing = status { status = reply == nil ? .ready : .thinking }
                if reply == nil { fail(error) }
            }
        }
    }

    private func resolve(_ kind: Kind) async throws -> OllamaModel {
        let name = kind == .act || ModelTier.current.oneModel ? ActionEngine.fallback : ConversationEngine.defaultModel
        let progress: ProgressFn = { [weak self] fraction in Task { @MainActor in self?.showDownload(name, fraction) } }
        return kind == .act
            ? try await ActionEngine.resolve(settings.actionModel, progress: progress)
            : try await ConversationEngine.resolve(askChoice, progress: progress)
    }

    /// No model picked for questions: they go to the one picked for actions.
    private var askChoice: String { settings.askModel.isEmpty ? settings.actionModel : settings.askModel }

    private func warmActionModel() async -> OllamaModel? {
        let running = await OllamaClient.running()
        guard LocalServer.base == nil, !running.isEmpty, let installed = try? await OllamaClient.localModels() else { return nil }
        let model = settings.actionModel.isEmpty ? ActionEngine.automatic(from: installed) : installed.first { $0.name == settings.actionModel }
        return model.flatMap { running.contains($0.name) ? $0 : nil }
    }

    /// Loads what is needed after freeing the other model: only one is ever in memory.
    private func ready(_ kind: Kind) async throws -> OllamaModel {
        await warming?.value
        let model = try await resolve(kind)
        try Task.checkCancellation()
        let running = await OllamaClient.running()
        // A local server loads its own model.
        if !running.contains(model.name), !model.name.hasPrefix(LocalServer.prefix) {
            let other = try await resolveInstalled(kind == .act ? .ask : .act)
            if let other, other != model.name, running.contains(other) { await OllamaClient.unload(other) }
            // After switching between Standard and Gemma E4B, the other tier's model may still be loaded.
            for name in running where name != model.name && name != other && ModelTier.capsayModels.contains(name) {
                await OllamaClient.unload(name)
            }
            try Task.checkCancellation()
            status = .preparing("Loading \(model.name)...")
            // Also leaves the checkpoint that keeps later commands fast.
            if kind == .act { await ActionEngine.warm(model) }
        }
        try Task.checkCancellation()
        status = .thinking
        modelName = model.name
        lastModelUse = Date()
        return model
    }

    private func resolveInstalled(_ kind: Kind) async throws -> String? {
        let installed = try await OllamaClient.localModels()
        return kind == .act
            ? (settings.actionModel.isEmpty ? ActionEngine.automatic(from: installed)?.name : settings.actionModel)
            : (askChoice.isEmpty ? ConversationEngine.automatic(from: installed)?.name : askChoice)
    }

    private func showDownload(_ name: String, _ fraction: Double) {
        guard isOpen, status != .listening, status != .replying else { return }
        status = .preparing("Downloading \(name) \(Int(fraction * 100))%")
    }

    // MARK: Turns

    func startListening() {
        if taskRunning, confirmation == nil, let agent {
            // Talking to a running task steers it: hold the next step, keep everything done so far.
            steering += 1
            agent.pause()
            TaskOverlay.shared.caption = "Listening..."
            status = .listening
            return
        }
        if confirmation != nil {
            // Answering the question: keep it up, and do not let it time out mid-word.
            confirmationTimeout?.cancel()
            speaker.stop()
        } else {
            cancelReply()
        }
        status = .listening
        rewarmIfIdle()
    }

    /// Ollama frees the model after five quiet minutes. If the panel stayed open that long,
    /// start loading again while the person talks rather than after.
    private func rewarmIfIdle() {
        if reply == nil, Date().timeIntervalSince(lastModelUse) > 240 { lastModelUse = Date(); prepare() }
    }

    /// Hands-free: the microphone is open but nobody has spoken yet, so an open question keeps its time limit.
    func waitForSpeech() { if !hearsTask { status = .listening } }

    func listeningStopped() {
        liveWords = ""
        if taskRunning, confirmation == nil { return cancelTurn() } // a held task goes on
        if status == .listening { status = confirmation == nil ? .ready : .confirming }
    }

    /// Hands-free: someone started talking.
    func speechBegan() {
        if handsFree, settings.talkDuringTasks || !AudioOutput.isPrivate { VolumeDip.down() }
        if confirmation != nil { confirmationTimeout?.cancel() }
        rewarmIfIdle()
    }

    var isSpeaking: Bool { speaker.isSpeaking }

    /// Ready for the next hands-free turn: nothing running and nothing being read aloud.
    var canListen: Bool { Date() > quietUntil && (status == .ready || status == .confirming || hearsTask) && !speaker.isSpeaking }

    /// The beta: hands-free keeps the microphone open while a task works. Only with Capsay's own
    /// models, which can tell a change from another job and from someone else in the room.
    var hearsTask: Bool { settings.talkDuringTasks && handsFree && taskRunning && confirmation == nil && !sorting && agent.map { ActionEngine.sturdy($0.model) } == true }

    func startTranscribing() { if !(handsFree && taskRunning && confirmation == nil) { status = .thinking } }

    func cancelTurn(error: Error? = nil) {
        liveWords = ""
        if taskRunning, confirmation == nil {
            // Nothing usable was heard: carry on, unless the words are still on their way to hear().
            status = .acting
            let turn = steering
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.steering == turn, self.taskRunning, !TaskOverlay.shared.paused else { return }
                self.agent?.resume()
            }
            return
        }
        if confirmation != nil {
            status = .confirming
            startConfirmationTimeout()
        } else {
            status = .ready
        }
        if let error { fail(error) }
    }

    /// What the user just said: an answer to the open question if it is one, otherwise a new message.
    func hear(_ text: String, raw: String) {
        liveWords = ""
        DebugFeed.note("heard", "\(raw)\(raw == text ? "" : " -> \(text)")\(taskRunning ? " (during a job)" : "")\(handsFree ? " (hands-free)" : "")")
        if handsFree, text.range(of: #"(?i)^\W*(?:(?:ok|okay|please|you can|hey)\W+)*(?:stop listening(?: to me)?|(?:turn|switch) off (?:the )?hands[- ]free(?: mode)?|(?:turn |switch )?hands[- ]free (?:mode )?off)(?:\W+(?:now|please|thanks|thank you))*\W*$"#, options: .regularExpression) != nil {
            messages.append(ChatMessage(role: .action, text: "Hands-free is off."))
            if taskRunning, confirmation == nil { resumeTask() } // the job itself goes on
            return stopListeningForGood()
        }
        if taskRunning, confirmation == nil, let agent {
            steering += 1
            if text.range(of: #"(?i)^(?:please )?(?:stop|cancel|never ?mind|quit|abort|that's enough)\b"#, options: .regularExpression) != nil,
               !hearsTask || text.split(separator: " ").count <= 3 { // "stop pulling the dog's tail" is for someone else
                return stopTask("Stopped.")
            }
            guard !text.isEmpty else { return resumeTask() }
            if settings.talkDuringTasks, ActionEngine.sturdy(agent.model) { return sort(text, agent) }
            // Told as one more note, a job whose steps Capsay had already lined up went on as before.
            if ActionEngine.sturdy(agent.model) { Task { await turn(text, agent) } } else { change(text, agent) }
            return
        }
        if let topic = confirmation?.topic {
            // The whole room can be heard in hands-free. Right after the card appears "okay" is an
            // answer; much later it is more likely someone talking.
            if handsFree, SpokenAnswer.isCasual(raw), let shown = confirmation?.shown, ContinuousClock.now - shown > .seconds(15) {
                unclearAnswer = raw
                return
            }
            if let spoken = SpokenAnswer.parse(raw, topic: topic) ?? SpokenAnswer.parse(text, topic: topic) {
                resolveConfirmation(spoken == .yes)
                return
            }
            // Other voices must not cancel the card. A new command still does.
            if handsFree, !CommandRouter.isCommand(text), Correction.strip(text).map(CommandRouter.isCommand) != true {
                unclearAnswer = raw
                return
            }
        } else if settings.macControl, SpokenAnswer.bare(raw) != nil, messages.last.map({ $0.role == .action }) ?? true {
            // A late yes must not reach the model, which could repeat the last command.
            if !handsFree { messages.append(ChatMessage(role: .action, text: "Nothing is waiting for a yes or no.", isError: true)) }
            return
        }
        // "Actually", "wait", "hmm" on their own: the thought isn't finished, so do nothing yet.
        if confirmation == nil, text.range(of: #"(?i)^\W*(?:actually|wait|hold on|hmm+|um+|uh+|so|okay so|well|and|but)\W*$"#, options: .regularExpression) != nil {
            return
        }
        if !text.isEmpty {
            submit(text) // also declines an open question
        }
    }

    // MARK: Talking to a running task (beta)

    /// Jobs said during a task, waiting for it to finish.
    @Published private(set) var waiting: [String] = [] { didSet { TaskOverlay.shared.next = waiting.first.map { "Next: \($0)" + (waiting.count > 1 ? " (+\(waiting.count - 1))" : "") } ?? "" } }
    /// Working out what was just said.
    private var sorting = false
    /// Words that could be either, until "Now, or after this?" is answered.
    private var unsure: String?

    private func change(_ text: String, _ agent: TaskAgent) {
        messages.append(ChatMessage(role: .user, text: text))
        agent.steer(text)
        TaskOverlay.shared.caption = "Got it: \(text)"
        resumeTask()
    }

    private func sort(_ text: String, _ agent: TaskAgent) {
        let asked = unsure
        if let asked, let answer = TaskWords.answer(text) {
            unsure = nil
            DebugFeed.note("taken as", "\(answer): \(asked)")
            return take(answer, asked, agent)
        }
        let byHand = TaskOverlay.shared.paused // paused by the mouse or a question: other voices don't resume it
        let doing = TaskOverlay.shared.caption, held = !handsFree
        agent.pause()
        sorting = true
        let turn = steering
        Task {
            defer { sorting = false }
            var kind = (try? await TaskWords.sort(text, goal: executor.taskGoal ?? "", doing: doing, waiting: waiting, model: agent.model)) ?? .unsure
            guard taskRunning, self.agent === agent, steering == turn else { return }
            DebugFeed.note("taken as", "\(kind): \(text)")
            if held, kind == .other { kind = .unsure } // holding the key means it is for Capsay
            // Someone else talking leaves the question open; its own timer still ends it.
            if kind == .other, byHand { return }
            if unsure == asked { unsure = nil } // said again, more clearly
            if kind == .change { return await self.turn(text, agent) }
            take(kind, text, agent)
        }
    }

    /// The running job, rewritten with the change; without a usable rewrite the task just hears the words.
    private func turn(_ text: String, _ agent: TaskAgent) async {
        let goal = executor.taskGoal ?? "", at = steering
        let new = try? await TaskWords.rewrite(goal, with: text, model: agent.model)
        guard taskRunning, self.agent === agent, steering == at else { return }
        guard let new else { return change(text, agent) }
        if new == goal {
            messages.append(ChatMessage(role: .action, text: "I heard \u{201C}\(text)\u{201D}, which didn't fit, so I carried on. Say it again if it was for me."))
            return resumeTask()
        }
        messages.append(ChatMessage(role: .user, text: text))
        messages.append(ChatMessage(role: .action, text: "Changed to: \(new)"))
        executor.taskGoal = new
        TaskOverlay.shared.goal = new.prefix(1).uppercased() + new.dropFirst()
        TaskOverlay.shared.caption = "Got it: \(text)"
        agent.turn(to: new, words: text)
        resumeTask()
    }

    private func take(_ kind: TaskWords, _ text: String, _ agent: TaskAgent) {
        switch kind {
        case .change: Task { await turn(text, agent) }
        case .after:
            waiting.append(TaskWords.job(text))
            messages.append(ChatMessage(role: .action, text: "Next: \(waiting.last!)"))
            resumeTask()
        case .other: resumeTask()
        case .unsure:
            unsure = text
            TaskOverlay.shared.caption = "Now, or after this?"
            TaskOverlay.shared.hint = "\u{201C}\(text)\u{201D}"
            TaskOverlay.shared.paused = true
            if speakReplies { speaker.add("Now, or after this?\n") }
            // Nobody answers: it waits its turn, and the task goes on.
            Task {
                try? await Task.sleep(for: .seconds(12))
                if unsure == text, taskRunning, self.agent === agent { unsure = nil; take(.after, text, agent) }
            }
        }
    }

    /// The task is over: the next job goes through everything a new request does, confirmations included.
    private func startNext() {
        guard !waiting.isEmpty, reply == nil, isOpen else { return }
        let next = waiting.removeFirst()
        begin(next)
    }

    func submit(_ text: String) {
        cancelReply()
        begin(text)
    }

    private func begin(_ text: String) {
        messages.append(ChatMessage(role: .user, text: text))
        status = .thinking
        reply = Task {
            do {
                try await respond(to: text)
                flushText()
                try Task.checkCancellation()
                if speakReplies { speaker.finish() }
                reply = nil
                status = .ready
                startNext()
            } catch {
                guard !Task.isCancelled else { return }
                flushText()
                speaker.stop()
                reply = nil
                status = .ready
                fail(error)
                startNext()
            }
        }
    }

    /// The last thing asked for, in full, and the timer or event it made.
    private var lastRequest: (text: String, at: Date, made: UUID?)?
    /// The full request behind a follow-up, for the models, which read what was said last.
    private var meant: String?

    /// The last reply was talk, not something done or looked up: the model that wrote it reads what comes next itself.
    private var chatting = false

    /// "Type see you at 5" and "no, 6": the words just typed go first, if they are still right before the cursor.
    private func takeBackTyping(for request: String) async {
        guard let last = lastSteps, last.steps.count == 1, case .type(let typed) = last.steps[0], typed.count <= 400, !typed.contains("\n"),
              request.range(of: #"(?i)^\W*(?:type|write|enter|put)\b"#, options: .regularExpression) != nil,
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, let delete = Shortcut(["delete"]),
              await Task.detached(operation: { AXScanner.isBeforeCursor(typed, pid: pid) }).value else { return }
        for _ in typed { guard (try? InputInjector.check()) != nil, InputInjector.press(delete) else { return } }
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// Understood on its own, so it never needs the request before.
    static func isComplete(_ text: String, shortcuts: [String]) -> Bool {
        PhraseBook.match(text) != nil || PhraseBook.isEdit(text) || DirectRequest.parse(text, shortcuts: shortcuts) != nil || TaskExtras.isJob(text)
            || AssistantRequest.parse(text, routines: RoutineStore.shared.routines.map(\.name)) != nil
            || QuickCommand.parse(text, appExists: { AppFinder.installed($0) != nil }) != nil
    }

    /// Picks what handles this: nothing but code, the action model, or the question model.
    private func respond(to heard: String) async throws {
        let said = Correction.misheard(heard)
        var replaces = false
        meant = nil
        var text = said
        if let waiting = waitingForText {
            waitingForText = nil
            // The message itself, unless it is plainly something else: a command or a question.
            if Date().timeIntervalSince(waiting.at) < 60, !CommandRouter.isCommand(said), !Self.isQuestion(said),
               QuickCommand.parse(said, appExists: { _ in false }) == nil {
                return try await perform([.message(to: waiting.to, text: MacAction.unquote(said))])
            }
        }
        if let rest = Correction.strip(said) {
            // A change of mind: act on what it asks for, never on the "no" or "actually" in front.
            text = rest
            if let day = lastAgendaDay {
                let cal = Calendar.current
                if let when = When.find(in: rest), when.rest.range(of: #"(?i)^(?:(?:on|for|the|it's|its|it is|i meant|my|calendar|check|what's|what is)\s*)*$"#, options: .regularExpression) != nil {
                    // Only a date: the same question about another day.
                    if try await handle(.agenda(.day(cal.startOfDay(for: when.date)))) { return }
                } else if case .agenda(.day)? = DirectRequest.parse(rest, shortcuts: direct.shortcuts), When.find(in: rest) == nil {
                    // "Actually check the calendar": look again at the day we were talking about.
                    if try await handle(.agenda(.day(day))) { return }
                }
            }
        }
        // "Never mind" asks for nothing; a model would make something of it.
        if PhraseBook.tidy(text).range(of: #"^(?:never ?mind|forget it|nothing)$"#, options: .regularExpression) != nil { return say("Okay.") }
        if CommandRouter.asksWhatHappened(text) {
            // The record, not a model's opinion of it.
            guard let last = messages.last(where: { $0.role == .action }) else { return say("I haven't done anything on your Mac in this conversation.") }
            return say(last.isError ? "No. \(last.text)" : "Yes: \(last.text)")
        }
        // "Send it to Jordan", right after a screenshot, means the screenshot.
        if messages.last(where: { $0.role == .action })?.text.range(of: #"(?i)screenshot|Shift-Command-3"#, options: .regularExpression) != nil {
            text = text.replacingOccurrences(of: #"(?i)^((?:(?:ok|okay|now|please|and|then|can you|could you)[,]?\s+)*(?:send|text|share|message)\s+)(?:it|that|this)(?=\s+to\s)"#, with: "$1that screenshot", options: .regularExpression)
        }
        // "Actually make it radius 4": about the graph made last, while it is still in front.
        if settings.macControl, let last = executor.lastFormula, GraphChange.mayBe(text, isShape: executor.shapes[last] != nil),
           await TabSwitcher.frontURL()?.contains("desmos.com/calculator") == true, try await changeGraph(text, last: last) { return }
        // "Make it 10", "what about New York": the whole request those words stand for.
        let chatted = chatting
        chatting = false
        if let last = lastRequest, !chatted, Date().timeIntervalSince(last.at) < 900, !Self.isComplete(FollowUp.bare(text), shortcuts: direct.shortcuts), FollowUp.mayBe(said),
           let model = try? await ready(.act), ActionEngine.sturdy(model) {
            try Task.checkCancellation()
            let done = messages.last(where: { $0.role != .user })?.text ?? ""
            let (kind, whole) = try await FollowUp.read(said, after: .init(request: last.text, done: done), model: model)
            if kind != .new {
                text = whole; meant = whole
                replaces = kind == .change && !FollowUp.adds(said)
                if replaces { await takeBackTyping(for: whole) }
            }
        } else if text != said { replaces = !FollowUp.adds(text) }
        let made = Made.last
        defer {
            // The new one is in place: the one it corrects goes. Nothing is removed when nothing took its place.
            if replaces, let made, made.id == lastRequest?.made, let now = Made.last, now.id != made.id, now.kind == made.kind { made.remove() }
            lastRequest = (text, Date(), Made.last?.id == made?.id ? nil : Made.last?.id)
        }
        // Looking at the browser's tab costs a moment, so only for words that could be a graph.
        if settings.macControl, text.range(of: #"(?i)\b(?:graph|plot|desmos|type|enter|put|add)\b"#, options: .regularExpression) != nil {
            let onDesmos = await TabSwitcher.frontURL()?.contains("desmos.com/calculator") == true
            if let formula = SpokenMath.request(text, onDesmos: onDesmos, last: executor.lastFormula) { return try await graph(formula) }
            // Left to the command model, it types the words onto the end of the last formula.
            if onDesmos, text.range(of: #"(?i)^(?:(?:ok|okay|now|please|and)[,]?\s+)*(?:graph|plot)\b"#, options: .regularExpression) != nil {
                // More than one formula, or something to do afterwards: a job of its own, with a step for each graph.
                if ActionEngine.sturdy(try await ready(.act)) { return try await runTask(text) }
                return report("I couldn't turn that into a formula, so I didn't type anything.")
            }
        }
        // Graph this, then its derivative, a screenshot, send it: one job from the start, whatever is on the screen now.
        if settings.macControl, TaskExtras.isJob(text), ActionEngine.sturdy(try await ready(.act)) { return try await runTask(text) }
        if settings.macControl, PhraseBook.isEdit(text), try await editSelection(text) { return }
        // Capsay's own picture leaves this panel out, is of the screen in use, and is known when "that screenshot" is asked for.
        if settings.macControl, ScreenGrab.allowed, case .shortcut(let keys)? = PhraseBook.match(text), keys == Shortcut(["cmd", "shift", "3"]) {
            let front = NSWorkspace.shared.frontmostApplication
            let app = front?.processIdentifier == getpid() ? AppWatcher.forReading : front
            do {
                messages.append(ChatMessage(role: .action, text: try await executor.screenshot(showing: app.flatMap { AXScanner.window($0.processIdentifier) }.map(AXScanner.frame))))
                if speakReplies { speaker.add("Took a screenshot.\n") }
            } catch let error as ActionExecutor.Failure { report(error.localizedDescription) }
            return
        }
        if settings.macControl, let step = PhraseBook.match(text) { return try await perform([step]) }
        if settings.macControl, let steps = QuickCommand.searchThenClick(text) ?? QuickCommand.playVideo(text) ?? QuickCommand.watchOnYouTube(text)
            ?? QuickCommand.sideBySide(text, appExists: { AppFinder.installed($0) != nil }) { return try await perform(steps) }
        let assistant = AssistantRequest.parse(text, routines: RoutineStore.shared.routines.map(\.name))
        if let assistant, !assistant.isSiri, try await handle(assistant) { return }
        // macOS itself first; Siri only for what is left.
        if let request = DirectRequest.parse(text, shortcuts: direct.shortcuts), try await handle(request) { return }
        if settings.macControl, FileFinder.mayAsk(text), !ActionEngine.performing, QuickCommand.parse(text, appExists: { AppFinder.installed($0) != nil }) == nil, let model = try? await ready(.act), model.name == ModelTier.speed.model,
           let search = try? await FileFinder.ask(text, model: model) {
            try Task.checkCancellation()
            return try await find(search)
        }
        if let assistant, assistant.isSiri, try await handle(assistant) { return }
        direct.forgetFound()
        let command = CommandRouter.isCommand(text)
        let kind = QuestionKind.of(text)
        if case .clock(let answer) = kind { return say(answer) }
        guard settings.macControl else {
            if kind == .live { return report("I don't have live information. Turn on Mac Control and I can look it up.") }
            if kind == .page { return report("Turn on Mac Control and I can read the page for you.") }
            // The question model cannot act, but would say it had.
            if command { return report("Mac Control is off, so I can't do that. Turn it on at the top of this panel.") }
            return try await answer(.ask)
        }
        if CommandRouter.sendsFile(text) {
            if TaskExtras(goal: text).send, ActionEngine.sturdy(try await ready(.act)) { return try await runTask(text) }
            return report("I can text words and screenshots, but I can't send photos or files.")
        }
        // "Go to my Gemini tab": chosen from the tabs that are really open, never guessed by number.
        let tabRequest = TabSwitcher.wanted(text) ?? TabSwitcher.closing(text).map { ($0, true) }
            ?? TabSwitcher.loose(text).flatMap { AppFinder.installed($0, fuzzy: false) == nil && ActionExecutor.sites[$0.lowercased().filter { $0.isLetter || $0.isNumber }] == nil ? ($0, false) : nil }
        if let (name, closing) = tabRequest.map({ ($0.0, $0.1) }), let open = await TabSwitcher.frontTabs(),
           TabSwitcher.wanted(text) != nil || closing || TabSwitcher.choose(name, among: open.tabs) != nil {
            status = .acting
            let fits = TabSwitcher.candidates(name, among: open.tabs)
            if fits.count > 1 {
                let titles = fits.prefix(4).map { ActionPolicy.brief(open.tabs[$0].title) }
                return report("\(fits.count) tabs fit \"\(name)\": " + titles.joined(separator: "; ") + ". Say more of its name, or its number.")
            }
            guard let i = fits.first else {
                let titles = open.tabs.map { ActionPolicy.brief($0.title.components(separatedBy: " - ").first ?? $0.title) }
                return report("I don't see a \(name) tab. Open: " + titles.prefix(8).joined(separator: "; ") + ".")
            }
            guard await TabSwitcher.select(i) else { return report("\(open.browser) didn't let me switch tabs. Allow Capsay to control it in Privacy & Security > Automation.") }
            if closing {
                try await Task.sleep(for: .milliseconds(150))
                guard let w = Shortcut(["cmd", "w"]) else { return }
                return try await perform([.shortcut(w)])
            }
            messages.append(ChatMessage(role: .action, text: "Switched to \(ActionPolicy.brief(open.tabs[i].title))"))
            if speakReplies { speaker.add("Switched tabs.\n") }
            return
        }
        // "Go back to the first app": worked out from what was opened here, not left to the model.
        if let app = ActionEngine.appByOrder(text, history: messages) { return try await perform([.openApp(app)]) }
        // Jobs that take several steps on screen go straight to a task, whichever model is chosen.
        if let there = TaskAgent.siteSearch(text), ActionEngine.sturdy(try await ready(.act)) { return try await perform([.browse(there.url, label: there.label)]) }
        if let question = TaskAgent.askedOnline(text), ActionEngine.sturdy(try await ready(.act)) { return try await runTask("look up \(question) and tell me") }
        if TaskHint.isTask(text) { return try await runTask(text) }
        // "Open the page about Saturn and tell me ...", on a site: not about the page in front.
        if TaskAgent.surelyOnSite(text) || TaskAgent.theirSite(text) || ActionEngine.tellsAfter(text) && (TaskAgent.someWebsite(in: text) ?? TaskAgent.unknownPlace(in: text)) != nil, !ActionPolicy.asksToDeleteFiles(text), ActionEngine.sturdy(try await ready(.act)) { return try await runTask(text) }
        if TaskAgent.asksWeb(text), ActionEngine.sturdy(try await ready(.act)) { return try await runTask(ActionEngine.tellsAfter(text) ? text : text.trimmingCharacters(in: CharacterSet(charactersIn: " .?!")) + " and tell me") }
        if let step = QuickCommand.parse(text, appExists: { AppFinder.installed($0) != nil }) { return try await perform([step]) }
        // "Study mode" with no such routine: a model would say it was running it.
        if text.range(of: #"(?i)^(?:(?:run|start|begin|activate|turn on|go into|enter) )?(?:my |the )?(?:\w+ ){1,2}(?:mode|routine)[.!]?$"#, options: .regularExpression) != nil {
            return report("There's no routine with that name. Add one in Settings, or say \"When I say ..., open Notes and play music\".")
        }
        if kind == .page { return try await readPage(text) }
        let lookup = text.range(of: #"(?i)\b(?:check|look up|find out|see)\b"#, options: .regularExpression) != nil
        if kind == .live, !command || lookup { return try await lookUp(text) }
        if command { return try await answer(.act) }
        // A plain question goes to the model that answers: it sees what was looked up (the weather
        // just read out), which the acting model never does, and it cannot act by mistake.
        // Performance answers in words or looks for itself: without its tools it made up "what did I
        // download this week". A follow-up on something just looked up still goes to the one that saw it.
        if Self.isQuestion(text) {
            let looksItUp = ActionEngine.performing && messages.dropLast().last(where: { $0.role != .user })?.fromPage != true
            return try await answer(looksItUp ? .act : .ask)
        }
        // Already in memory, and the better of the two: no reason to swap it out for a question.
        // Gemma E4B answers questions with the action model anyway; going through it keeps its checkpoint.
        let act = ModelTier.current.oneModel ? true : await warmActionModel() != nil
        try await answer(act ? .act : .ask)
    }

    // MARK: Siri, routines and memory

    /// When Siri may be talking, hands-free should not listen to it.
    private(set) var quietUntil = Date.distantPast
    private var routineDepth = 0

    private func handle(_ request: DirectRequest) async throws -> Bool {
        if !settings.macControl {
            switch request {
            case .runShortcut, .openFound, .wifi, .brightness, .call, .directions, .playMusic, .shuffle: report("Mac Control is off, so I can't do that."); return true
            default: break
            }
        }
        status = .acting
        if case .agenda(.day(let day)) = request { lastAgendaDay = day } else if case .agenda = request {} else { lastAgendaDay = nil }
        do {
            guard let reply = try await direct.run(request) else { return false }
            try Task.checkCancellation()
            if reply.isAction { messages.append(ChatMessage(role: .action, text: reply.text)); if speakReplies { speaker.add(polite(reply.text) + ".\n") } }
            else { say(reply.text, data: reply.data) }
        } catch is CancellationError { throw CancellationError() } catch {
            try Task.checkCancellation()
            report(error.localizedDescription)
        }
        return true
    }

    private func handle(_ request: AssistantRequest) async throws -> Bool {
        switch request {
        case .siri(let words):
            guard settings.macControl else { report("Mac Control is off, so I can't hand that to Siri."); return true }
            // Siri acts at once, and hands-free hears the whole room: doors, locks and deletions ask first.
            if ActionPolicy.isRisky(words) || words.range(of: #"(?i)\b(unlock|lock|open|garage|gate|door|cancel|reschedule|move)\b"#, options: .regularExpression) != nil {
                guard await ask("Ask Siri to \"\(words)\"?", .init(verbs: ["ask", "do", "tell"], subject: "")) else {
                    report("Okay, I didn't ask Siri.")
                    return true
                }
            }
            status = .acting
            do {
                let done = try await SiriBridge.send(words)
                quietUntil = Date().addingTimeInterval(9)
                messages.append(ChatMessage(role: .action, text: done))
            } catch is CancellationError { throw CancellationError() } catch {
                try Task.checkCancellation()
                report(error.localizedDescription)
            }
        case .runRoutine(let name):
            guard settings.macControl else { report("Mac Control is off, so I can't run routines."); return true }
            guard let routine = RoutineStore.shared.named(name) else { return false }
            guard routineDepth == 0 else { report("A routine can't start another routine."); return true }
            routineDepth += 1
            defer { routineDepth -= 1 }
            messages.append(ChatMessage(role: .action, text: "Starting \(routine.name)"))
            for step in routine.steps.map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
                try Task.checkCancellation()
                let failed = messages.filter { $0.role == .action && $0.isError }.count
                try await respond(to: step) // the same checks and questions as if it were spoken
                try Task.checkCancellation()
                if messages.filter({ $0.role == .action && $0.isError }).count > failed { report("Stopped \(routine.name) at \"\(step)\"."); return true }
                try await Task.sleep(for: .milliseconds(500))
            }
        case .newRoutine(let name, let steps):
            guard !steps.isEmpty else { return false }
            guard await ask("Save routine \"\(name)\"?\n" + steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"),
                            .init(verbs: ["save"], subject: name)) else { report("Not saved."); return true }
            try Task.checkCancellation()
            RoutineStore.shared.put(name, steps)
            messages.append(ChatMessage(role: .action, text: "Saved. Say \"\(name)\" to run it."))
        case .remember(let fact):
            try MemoryStore.add(fact)
            say("I'll remember that.")
        case .forget(let words):
            if let gone = try MemoryStore.remove(words) { say("Forgotten: \(gone)") } else { say("I don't have one clear memory matching that.") }
        case .recall:
            let facts = MemoryStore.facts()
            say(facts.isEmpty ? "You haven't asked me to remember anything yet." : "You asked me to remember: " + facts.suffix(12).joined(separator: ". ") + ".")
        }
        return true
    }

    /// Everything said aloud lately, for telling it apart from an interruption.
    var spokenText: String { speaker.recent.joined(separator: " ") }

    /// A timer went off. Spoken only if replies are.
    func announce(_ text: String) {
        if speakReplies, isOpen { speaker.add(text + ".\n") }
    }

    /// Someone cut in while a reply was being read.
    func interrupt() {
        cancelReply()
        status = .ready
    }

    // MARK: Reading

    private func lookUp(_ text: String) async throws {
        let words = QuestionKind.searchWords(text)
        // The larger model reads tables and dates correctly where the small one guesses. Loads while the page does.
        async let model = ready(.act)
        status = .preparing("Looking it up...")
        guard let page = try await reading({ try await self.executor.lookUp(words) }) else { _ = try? await model; return }
        lastSearch = words
        try await answer(from: page, question: text, about: words, model: try await model)
    }

    private func readPage(_ text: String) async throws {
        async let model = ready(.act)
        status = .preparing("Reading the screen...")
        let app = AppWatcher.forReading?.localizedName
        // Gemma E4B can also look: a window with no text (a photo, a video) is still worth a picture.
        let look = ModelTier.current.seesScreen && QuestionKind.wantsPicture(text)
        // "What did my dad send me?" in Messages: open Dad's conversation first, if it is listed.
        if AppWatcher.forReading?.bundleIdentifier == "com.apple.MobileSMS", let person = Self.personAsked(text),
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.MobileSMS",
           (try? await executor.run(.click(person))) != nil {
            try await Task.sleep(for: .milliseconds(600))
        }
        let whole = QuestionKind.wantsWholePage(text)
        let page: PageReader.Page
        do {
            page = try await executor.readFront(whole: whole)
        } catch ActionExecutor.Failure.refused(let why) where look && why.hasPrefix("I couldn't read any text") {
            page = PageReader.Page(text: "", url: "")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            report(error.localizedDescription)
            _ = try? await model
            return
        }
        let loaded = try await model
        // A PDF or drawing often gives Accessibility nothing but the page around it. Asked about "the screen",
        // read what is visibly there.
        var shown = page
        if QuestionKind.aboutScreen(text), ScreenGrab.allowed, let front = AppWatcher.forReading,
           let window = AXScanner.window(front.processIdentifier) {
            let seen = await ScreenGrab.recognizeText(in: AXScanner.frame(window)).map(\.text).joined(separator: "\n")
            if seen.count > 200 { shown = PageReader.Page(text: String(seen.prefix(5200)), url: page.url) }
        }
        var picture: String?
        if look, loaded.canSee {
            if ScreenGrab.allowed {
                picture = try? await ScreenGrab.jpeg(showing: AppWatcher.forReading.flatMap { AXScanner.window($0.processIdentifier) }.map { AXScanner.frame($0) }, marks: [])
            } else {
                say("To look at pictures on your screen, turn on Capsay in System Settings, Privacy and Security, Screen Recording. For now I'll go by the text.")
                ScreenGrab.ask()
            }
        }
        // "What does it say?" means about the thing just searched for, if that page is still in front.
        let about = lastSearch.flatMap { ActionExecutor.isResults(shown.url, for: $0) ? $0 : nil } ?? Self.searched(shown.url)
        try await answer(from: shown, question: text, about: about, app: app, picture: picture, model: loaded)
    }

    /// The person in "what did my dad send me?" or "did Laina text me?".
    static func personAsked(_ text: String) -> String? {
        let patterns = [#"(?i)^what (?:did|does|has) (?:my |the )?(.{2,30}?) (?:send|sent|text|texted|say|said|write|wrote|reply|replied|ask|asked)\b"#,
                        #"(?i)^did (?:my )?(.{2,30}?) (?:text|message|reply|write)(?: to)? me\b"#,
                        #"(?i)^read (?:me )?(?:my |the )?(?:last |latest |new )?(?:texts?|messages?) from (?:my )?(.{2,30}?)[?.!]*$"#]
        for pattern in patterns {
            guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            return String(text[range])
        }
        return nil
    }

    private static func searched(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), parts.host?.contains("google.") == true, parts.path == "/search" else { return nil }
        return parts.queryItems?.first { $0.name == "q" }?.value?.replacingOccurrences(of: "+", with: " ")
    }

    private func reading(_ work: () async throws -> PageReader.Page) async throws -> PageReader.Page? {
        do { return try await work() } catch is CancellationError { throw CancellationError() } catch {
            try Task.checkCancellation()
            report(error.localizedDescription)
            return nil
        }
    }

    private var lastPage: PageFocus.Sent?

    private func answer(from page: PageReader.Page, question: String, about: String?, app: String? = nil, picture: String? = nil,
                        model: OllamaModel) async throws {
        try Task.checkCancellation()
        status = page.text.count > PageFocus.most + 400 ? .preparing("Reading the whole page...") : .thinking
        let excerpt = QuestionKind.wantsWholePage(question) ? page.text : PageFocus.excerpt(page.text, question: question, after: lastPage)
        lastPage = PageFocus.Sent(page: page.text, text: excerpt)
        let partial = excerpt != page.text
        var bubble: UUID?
        var held = "", holding = partial, missing = false
        func show(_ piece: String) {
            if bubble == nil {
                var first = ChatMessage(role: .assistant, text: "")
                first.fromPage = true
                bubble = first.id
                messages.append(first)
                status = .replying
            }
            if let bubble { self.show(piece, in: bubble) }
            if speakReplies { speaker.add(piece) }
        }
        // The first sentence of an answer from part of the page is checked before it is shown.
        func release() {
            holding = false
            missing = PageFocus.saysMissing(held)
            if !missing { show(held) }
        }
        try await ConversationEngine.read(excerpt, question: question, about: about, app: app, picture: picture, model: model) { piece in
            guard !Task.isCancelled, !missing else { return }
            guard holding else { return show(piece) }
            held += piece
            if held.count >= 100 || held.range(of: #"[.!?]\s"#, options: .regularExpression) != nil { release() }
        }
        try Task.checkCancellation()
        if holding, !held.isEmpty { release() }
        guard missing else { return }
        // Not in that part: read the whole page.
        lastPage = PageFocus.Sent(page: page.text, text: page.text)
        try await ConversationEngine.read(page.text, question: question, about: about, app: app, picture: picture, model: model) { piece in
            guard !Task.isCancelled else { return }
            show(piece)
        }
    }

    private func say(_ text: String, data: Bool = false) {
        var message = ChatMessage(role: .assistant, text: text)
        message.fromPage = data
        messages.append(message)
        if speakReplies { speaker.add(text + "\n") }
    }

    private func report(_ text: String) {
        messages.append(ChatMessage(role: .action, text: text, isError: true))
        if speakReplies { speaker.add(text + "\n") }
    }

    /// "Share this with Sam": the page in front, and no words of its own.
    nonisolated static func sharesThis(_ text: String) -> Bool {
        text.range(of: #"(?i)^\W*(?:(?:ok|okay|now|please|can you|could you)\W+)*(?:send|share|text|message) (?:this(?: (?:link|page|web ?page|site|website|article|video|url|tab|post|recipe))?|(?:that|the|my) (?:link|page|web ?page|site|website|article|video|url|tab|post|recipe)) (?:with|to) [\w' ]{2,30}\W*$"#, options: .regularExpression) != nil
    }

    private func find(_ search: FileFinder) async throws {
        status = .acting
        let reply = await direct.find(search)
        try Task.checkCancellation()
        if reply.isAction { messages.append(ChatMessage(role: .action, text: reply.text)); if speakReplies { speaker.add(polite(reply.text) + ".\n") } }
        else { say(reply.text, data: reply.data) }
    }

    private func answer(_ kind: Kind) async throws {
        let acting = kind == .act
        let model = try await ready(kind)
        var history = messages
        if let meant, let i = history.lastIndex(where: { $0.role == .user }) { history[i].text = meant }
        var bubble: UUID?
        var whole = ""
        // Strong on purpose: it lives only as long as this call.
        let receive: @MainActor (String) -> Void = { [self] piece in
            guard !Task.isCancelled else { return }
            whole += piece
            // A command arrives as JSON; keep it off the screen and out of the speaker.
            if acting, MacAction.looksLikeJSON(whole) || whole.allSatisfy(\.isWhitespace) { return }
            if bubble == nil {
                let first = ChatMessage(role: .assistant, text: "")
                bubble = first.id
                messages.append(first)
                status = .replying
            }
            chatting = true
            if let bubble { show(piece, in: bubble) }
            if speakReplies { speaker.add(piece) }
        }
        if acting {
            try await ActionEngine.reply(to: history, model: model, onText: receive)
            try Task.checkCancellation()
            // The model can't see the screen, but it can ask for it to be read.
            if bubble == nil, whole.contains("\"read_screen\""), let asked = history.last(where: { $0.role == .user })?.text {
                // "Open Reuters, then read the screen": only the reading was done, of whatever was in front.
                if settings.macControl, ActionEngine.sturdyNow, whole.contains("\"browser_action\"") || whole.contains("\"open_app\"") { return try await runTask(asked) }
                return try await readPage(asked)
            }
            if bubble == nil, let search = FileFinder(reply: whole) {
                return try await find(search)
            }
            // A job of many steps, or one that needs to look between steps, runs as a task.
            if bubble == nil, let asked = history.last(where: { $0.role == .user })?.text, Self.taskGoal(whole) == asked, ActionEngine.isRemark(asked) { return try await answer(.ask) }
            if bubble == nil, let goal = Self.taskGoal(whole) ?? (Self.tooManySteps(whole) ? history.last(where: { $0.role == .user })?.text : nil) {
                return try await runTask(goal)
            }
            if bubble == nil {
                let steps = try MacAction.parse(whole)
                // "Add batteries to my cart" answered with only "open Amazon": do the whole job.
                let onlyOpens = steps.allSatisfy { if case .browse = $0 { return true }; if case .openApp = $0 { return true }; return false }
                if onlyOpens, let asked = history.last(where: { $0.role == .user })?.text, TaskHint.asksForMoreThanOpening(asked) {
                    return try await runTask(asked)
                }
                // A stray word ("actually", "fourth time") must not make the model redo the last thing.
                if let asked = history.last(where: { $0.role == .user })?.text {
                    // "What clothes should I wear?" answered with "dark mode on": a question gets an answer,
                    // unless the action is about what was asked.
                    if Self.isQuestion(asked), !CommandRouter.isCommand(asked), !Self.asksAgain(asked, for: steps) {
                        return try await answer(.ask)
                    }
                    if let last = lastSteps, last.steps == steps, Date().timeIntervalSince(last.at) < 120, !Self.asksAgain(asked, for: steps) {
                        if !CommandRouter.isCommand(asked) { return try await answer(.ask) }
                        return report("That's already done. Say \"again\" if you want it once more.")
                    }
                }
                // "Send this link to Mom": the model can't see it and wrote one of its own, or "Check out this link!".
                if case .message(let to, let written)? = steps.first, steps.count == 1, let asked = history.last(where: { $0.role == .user })?.text,
                   case let words = Self.sharesThis(asked) ? "https://this" : written,
                   let link = words.range(of: #"https?://\S+|\bwww\.\S+"#, options: .regularExpression), !asked.contains(words[link]) {
                    guard let url = await TabSwitcher.frontURL() else {
                        if written.range(of: #"(?i)https?://|\b(?:link|page|site|article|video)\b"#, options: .regularExpression) == nil { return try await perform(steps) }
                        return report("I couldn't see a link to send. Open the page in your browser, then ask again.")
                    }
                    return try await perform([.message(to: to, text: words.replacingCharacters(in: link, with: url))])
                }
                // "23", "×", "19" typed blind, one after another: a job that looks at the screen checks itself and can be changed halfway.
                if settings.macControl, ActionEngine.sturdyNow, steps.filter({ if case .type = $0 { true } else { false } }).count > 1,
                   let asked = history.last(where: { $0.role == .user })?.text { return try await runTask(asked) }
                try await perform(steps)
            }
        } else {
            try await ConversationEngine.reply(to: history, model: model, onText: receive)
        }
    }

    // MARK: Mac Control

    /// "Fix the grammar in what I just wrote": rewrites the selected text and pastes it back.
    /// False when nothing is selected and "that" can only mean the last answer, which the model then redoes.
    private func editSelection(_ instruction: String) async throws -> Bool {
        let paster = PasteManager()
        guard let text = await paster.copySelection() else {
            if messages.dropLast().last(where: { $0.role != .user })?.role == .assistant { return false }
            report("Select the text first, then ask again.")
            return true
        }
        guard text.count <= 2000 else { report("That's a lot of text. Select a few paragraphs at a time."); return true }
        let model = try await ready(.act)
        if LocalServer.hidesScreen(from: model.name) { report(LocalServer.screenRefused); return true }
        status = .acting
        let result = try await ConversationEngine.rewrite(text, instruction: instruction, model: model)
        try Task.checkCancellation()
        guard !result.isEmpty else { report("I couldn't rewrite that, so I left it alone."); return true }
        paster.paste(result)
        messages.append(ChatMessage(role: .action, text: "Rewrote the selected text. Undo brings the old one back."))
        if speakReplies { speaker.add("Done.\n") }
        try await Task.sleep(for: .milliseconds(600)) // the clipboard is put back after the paste
        return true
    }

    private func polite(_ done: String) -> String {
        Manner.done(done, butler: settings.butler, addressAs: settings.addressAs, turn: messages.count)
    }

    /// Stops at the first step that fails or is declined.
    // MARK: Tasks

    /// True while a task is working the Mac.
    @Published private(set) var taskRunning = false
    private var escapeAt = Date.distantPast
    private var mouseWatch: Any?
    private var recentInput = TakeoverMeter.Recent()
    /// The task working the Mac now, if any.
    private var agent: TaskAgent?
    /// Input from the person is ignored until then (right after Resume, the hand is still on the mouse).
    private var takeoverQuietUntil = Date.distantPast
    /// Bumped whenever the person starts talking to a running task.
    private var steering = 0

    static func taskGoal(_ reply: String) -> String? {
        guard reply.contains("\"do_task\""), let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any],
              let goal = object["goal"] as? String, !goal.isEmpty else { return nil }
        return goal
    }

    private static func tooManySteps(_ reply: String) -> Bool {
        do { _ = try MacAction.parse(reply) } catch MacAction.Failure.tooMany { return true } catch {}
        return false
    }

    /// Works on the Mac step by step, looking at the screen between steps, until the goal is met.
    func runTask(_ goal: String) async throws {
        guard settings.macControl else { return report("Mac Control is off, so I can't do that.") }
        // The same model that answers works the screen: nothing is swapped in.
        let model = try await ready(.act)
        let canSee = model.canSee
        let sees = canSee && ScreenGrab.allowed
        if canSee && !ScreenGrab.allowed { ScreenGrab.ask() } // works without it, by reading the window
        let agent = TaskAgent(executor: executor, model: model, sees: sees)
        agent.earlier = messages.filter { $0.role == .user }.map(\.text).dropLast().suffix(4).map { String($0.prefix(300)) }
        let overlay = TaskOverlay.shared
        self.agent = agent
        overlay.onPause = { [weak self] in self?.pauseTask(nil) }
        overlay.onResume = { [weak self] in self?.resumeTask() }
        overlay.onStop = { [weak self] in self?.stopTask("Stopped.") }
        agent.onStep = { caption, rect in overlay.step(caption, rect: rect) }
        agent.onProgress = { overlay.progress = TaskOverlay.progress(part: $0, parts: $1, step: $2) }
        agent.onNeedsPerson = { [weak self] why in
            self?.pauseTask(why)
            TaskOverlay.shared.hint = why // the panel is hidden during a task, so say it on the bar
            NSSound.beep()
            if self?.speakReplies == true { self?.speaker.add(why + "\n") }
        }
        agent.onPersonDone = { [weak self] in
            self?.resumeTask()
            self?.takeoverQuietUntil = Date().addingTimeInterval(4) // their hand is still on the mouse
        }
        agent.onDone = { [weak self] text, failed in self?.messages.append(ChatMessage(role: .action, text: text, isError: failed)) }
        messages.append(ChatMessage(role: .action, text: "Working on it: \(goal)"))
        if speakReplies { speaker.add("On it.\n") }
        taskRunning = true
        status = .acting
        let front = NSWorkspace.shared.frontmostApplication
        let app = front?.processIdentifier == getpid() ? AppWatcher.forReading : front
        overlay.show(on: app.flatMap { AXScanner.window($0.processIdentifier) }.map(AXScanner.frame))
        watchMouse()
        overlay.goal = goal.prefix(1).uppercased() + goal.dropFirst()
        executor.taskGoal = goal
        defer {
            stopWatchingMouse()
            overlay.hide()
            taskRunning = false
            self.agent = nil
            unsure = nil
            executor.taskGoal = nil
        }
        let summary = try await agent.run(goal)
        try Task.checkCancellation()
        say(summary)
    }

    /// Esc once shows how to stop; twice within two seconds stops.
    func escapeDuringTask() {
        if Date().timeIntervalSince(escapeAt) < 2 {
            stopTask("Stopped.")
        } else {
            escapeAt = Date()
            TaskOverlay.shared.hint = "Press Esc again to stop"
        }
    }

    /// Holds the task before its next step. `why` goes in the chat.
    private func pauseTask(_ why: String?) {
        guard taskRunning, let agent, !agent.isPaused else { return }
        agent.pause()
        TaskOverlay.shared.paused = true
        TaskOverlay.shared.hint = "Resume when you're ready, or Stop"
        if let why { messages.append(ChatMessage(role: .action, text: why)) }
    }

    private func resumeTask() {
        guard taskRunning, let agent else { return }
        recentInput.reset()
        takeoverQuietUntil = Date().addingTimeInterval(1.5)
        TaskOverlay.shared.paused = false
        TaskOverlay.shared.hint = TaskOverlay.runningHint
        status = .acting
        agent.resume()
    }

    private func stopTask(_ why: String) {
        guard taskRunning else { return }
        agent?.resume() // let a paused task see that it was cancelled
        cancelReply()
        stopWatchingMouse()
        TaskOverlay.shared.hide()
        taskRunning = false
        messages.append(ChatMessage(role: .action, text: waiting.isEmpty ? why : "\(why) What was waiting is dropped too."))
        waiting = []
        status = .ready
    }

    /// The person moving the mouse or typing means they want the Mac for a moment: pause.
    private func watchMouse() {
        recentInput.reset()
        mouseWatch = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged, .keyDown]) { [weak self] event in
            // Capsay's own input is tagged, and arrives right after it posts it.
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == InputInjector.tag { return }
            if Date().timeIntervalSince(InputInjector.lastPosted) < 0.4 { return }
            let moved = TakeoverMeter.weight(of: event.type, dx: event.deltaX, dy: event.deltaY)
            MainActor.assumeIsolated {
                guard let self, self.taskRunning, self.confirmation == nil, Date() > self.takeoverQuietUntil else { return }
                if self.recentInput.add(moved) {
                    self.pauseTask(event.type == .keyDown ? "You started typing, so I paused." : "You moved the mouse, so I paused.")
                }
            }
        }
    }

    private func stopWatchingMouse() {
        if let mouseWatch { NSEvent.removeMonitor(mouseWatch) }
        mouseWatch = nil
    }

    private var lastSteps: (steps: [MacAction], at: Date)?
    /// Who "text Jordan" (with no message) opened, for the next minute.
    private var waitingForText: (to: String, at: Date)?

    /// Whether the words ask for these steps themselves, rather than being taken as a repeat.
    nonisolated static func isQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasSuffix("?") || t.range(of: #"(?i)^(?:(?:ok(?:ay)?|so|and|but|um|well)[,]?\s+)*(?:what|how|why|who|when|where|which|should|would|is|are|do|does|did|can i|could i|will it|am i)\b"#, options: .regularExpression) != nil
    }

    nonisolated static func asksAgain(_ text: String, for steps: [MacAction]) -> Bool {
        let lower = text.lowercased()
        if lower.range(of: #"\b(?:again|another|once more|one more|repeat|redo)\b"#, options: .regularExpression) != nil { return true }
        let words = Set(lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        let named = steps.map { "\($0)".lowercased() }.joined(separator: " ")
        return words.contains { named.contains($0) && !["the", "and", "open", "app"].contains($0) }
    }

    /// False when the words turn out to be about something else.
    private func changeGraph(_ text: String, last: String) async throws -> Bool {
        let (words, rest) = GraphChange.split(text)
        // A formula of its own is a new graph, not a change: "graph y equals 2x".
        if SpokenMath.request(words, onDesmos: true) != nil || TaskExtras.isJob(words) && !GraphChange.refersBack(words) { return false }
        let model = try await ready(.act)
        guard ActionEngine.sturdy(model) else { return false }
        if GraphChange.anotherLine(words) { report("I can only change the last graph I made. Say the new one, and I'll add it."); return true }
        status = .acting
        let done: String
        do {
            switch try await GraphChange.ask(words, last: last, shape: executor.shapes[last], model: model) {
            case .other: return false
            case .change(let formula, let shape):
                done = try await executor.changeGraph(to: formula)
                executor.shapes[formula] = shape
            case .add(let formula, let shape):
                done = try await executor.graph(formula)
                executor.shapes[formula] = shape
            }
        } catch let error as ActionExecutor.Failure { report(error.localizedDescription); return true }
        messages.append(ChatMessage(role: .action, text: done))
        if let rest { try await runTask(rest) } else if speakReplies { speaker.add("Done.\n") }
        return true
    }

    private func graph(_ formula: String) async throws {
        status = .acting
        do {
            messages.append(ChatMessage(role: .action, text: try await executor.graph(formula)))
            if speakReplies { speaker.add("Graphed.\n") }
        } catch let error as ActionExecutor.Failure { report(error.localizedDescription) }
    }

    private func perform(_ steps: [MacAction]) async throws {
        lastSteps = (steps, Date())
        for (i, step) in steps.enumerated() {
            try Task.checkCancellation()
            status = .acting
            // A click right after opening a page must not land on the page that was there before.
            if i > 0, case .browse(let url, _) = steps[i - 1], case .click = step { try await ScreenSettle.waitForPage(url, most: .milliseconds(2500)) }
            else if i > 0 { try await Task.sleep(for: .milliseconds(300)) } // let the previous step take effect
            do {
                let done = try await executor.run(step)
                try Task.checkCancellation()
                // "Text Jordan" with no words: the next thing said is the message.
                // Only looking at a conversation ("open my messages with Sam") doesn't make the next words a text.
                if case .message(let to, let words) = step, words.isEmpty, QuickCommand.parse(messages.last { $0.role == .user }?.text ?? "", appExists: { _ in false }) != step { waitingForText = (to, Date()) } else { waitingForText = nil }
                messages.append(ChatMessage(role: .action, text: done))
                if speakReplies { speaker.add(polite(done) + ".\n") }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                let left = steps.count - i - 1
                messages.append(ChatMessage(
                    role: .action, text: error.localizedDescription + (left > 0 ? " (\(left) more step\(left == 1 ? "" : "s") skipped)" : ""), isError: true))
                return
            }
        }
    }

    private func ask(_ question: String, _ topic: SpokenAnswer.Topic) async -> Bool {
        resolveConfirmation(false)
        guard isOpen else { return false }
        status = .confirming
        if speakReplies { speaker.add(question + " Say yes or no.\n") }
        return await withCheckedContinuation { continuation in
            answer = continuation
            unclearAnswer = nil
            confirmation = Confirmation(question: question, topic: topic)
            startConfirmationTimeout()
        }
    }

    private func startConfirmationTimeout() {
        confirmationTimeout?.cancel()
        confirmationTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { self?.resolveConfirmation(false) }
        }
    }

    func resolveConfirmation(_ approved: Bool) {
        confirmationTimeout?.cancel()
        confirmation = nil
        let waiting = answer
        answer = nil
        if waiting != nil { status = .acting }
        waiting?.resume(returning: approved)
    }

    func clear() {
        cancelReply()
        messages = []
        lastRequest = nil
        if status != .listening { status = .ready }
    }

    /// Settings changed which model to use, or Mac Control was switched.
    func modelChanged() {
        warming?.cancel()
        cancelReply()
        preparation = nil
        modelName = ""
        if isOpen { prepare() }
    }

    private func show(_ piece: String, in id: UUID) {
        if unshownID != id { flushText() }
        unshownID = id
        unshown += piece
        guard showing == nil else { return }
        showing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.showing = nil
            self?.flushText()
        }
    }

    private func flushText() {
        showing?.cancel()
        showing = nil
        if let id = unshownID, !unshown.isEmpty, let i = messages.lastIndex(where: { $0.id == id }) { messages[i].text += unshown }
        unshown = ""
        unshownID = nil
    }

    private func cancelReply() {
        flushText()
        InputInjector.holds += 1 // a step already under way must not finish its click
        reply?.cancel()
        reply = nil
        resolveConfirmation(false) // cancelled first, so a declined step cannot continue
        speaker.stop()
        if status != .listening { status = .ready }
    }

    private func fail(_ error: Error) {
        Log.pipeline.error("conversation: \(error.localizedDescription)")
        messages.append(ChatMessage(role: .assistant, text: error.localizedDescription, isError: true))
    }
}
