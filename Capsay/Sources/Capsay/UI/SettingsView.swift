import AVFoundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var permissions = Permissions.shared
    @ObservedObject private var state = AppState.shared

    @State private var ollamaModels: [OllamaModel] = []
    @State private var ollamaError: String?
    @State private var voices: [VoiceOption] = []
    @State private var preview = VoicePreview()
    @ObservedObject private var routines = RoutineStore.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @AppStorage("serverAddress") private var serverAddress = ""
    @AppStorage("serverModel") private var serverModel = ""
    @AppStorage("serverSees") private var serverSees = false
    @AppStorage("serverShareScreen") private var serverShareScreen = false
    @AppStorage("serverShareMemory") private var serverShareMemory = false
    @State private var serverKey = ""
    @State private var serverStatus: (passed: Bool, message: String)?

    var body: some View {
        TabView {
            tab("General", "gearshape") {
                generalSections
            }
            tab("Dictation", "mic") {
                dictationSections
            }
            tab("Ask AI", "bubble.left") {
                askAISections
            }
            tab("Control", "cursorarrow") {
                controlSections
            }
        }
        .frame(width: 520, height: 720)
        .task { await refreshVoices() }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in
            Task { await refreshVoices() }
        }
        .task(id: settings.cleanupModel) { await refreshOllama() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await refreshOllama(); await refreshVoices() } // models may have been added while the window was in the background
        }
    }

    @ViewBuilder private var generalSections: some View {
        Section("Permissions") {
            permissionRow("Microphone", "Records while \(TalkKey.name) is held, or while a hands-free mode is on.",
                          granted: permissions.microphoneGranted, action: permissions.requestMicrophone)
            permissionRow("Accessibility", "Detects \(TalkKey.name) and pastes the text.",
                          granted: permissions.accessibility, action: permissions.requestAccessibility)
        }

        Section("Keys") {
            Picker("Hold to talk", selection: $settings.talkKey) {
                ForEach(TalkKey.allCases) { Text($0.title).tag($0) }
            }
            Picker("Tap twice for hands-free", selection: $settings.tapKey) {
                ForEach(TapKey.allCases) { Text($0.title).tag($0) }
            }
            Text("With Shift, the talk key opens Ask AI; with Command + Shift, it starts hands-free. Tapping twice works while Ask AI is open.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section("General") {
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
            if let loginError {
                Text(loginError).font(.caption).foregroundStyle(.red)
            }
            if !state.lastTiming.isEmpty {
                LabeledContent("Last dictation", value: state.lastTiming)
            }
        }
    }

    @ViewBuilder private var dictationSections: some View {
        Section("Models") {
            Picker("Speech to text", selection: $settings.sttModel) {
                ForEach(STTModel.allCases) { Text($0.title).tag($0) }
            }
            statusLine(state.speechStatus)

            Picker("Cleanup", selection: $settings.cleanupModel) {
                ForEach(CleanupModel.allCases) { Text($0.title).tag($0) }
            }
            .disabled(settings.bypassCleanup)
            if settings.cleanupModel == .s1Mini {
                Picker("Writing style", selection: $settings.s1Styling) {
                    ForEach(S1Styling.allCases) { Text($0.title).tag($0) }
                }
                .disabled(settings.bypassCleanup)
            }
            if settings.cleanupModel == .ollama { ollamaPicker }
            statusLine(settings.bypassCleanup ? "Skipped" : state.cleanupStatus)

            Toggle(isOn: $settings.bypassCleanup) {
                Text("Skip cleanup")
                Text("Pastes the raw transcript for maximum speed.")
            }
        }

        Section {
            TextEditor(text: $settings.vocabulary)
                .font(.body)
                .frame(height: 64)
                .accessibilityLabel("Custom vocabulary")
        } header: {
            Text("Vocabulary")
        } footer: {
            Text("Names, acronyms and terms, separated by commas. Example: MLX, SwiftUI, CSE. \(settings.sttModel.vocabularyNote)")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        Section {
            TextEditor(text: $settings.snippets)
                .font(.body)
                .frame(height: 64)
                .accessibilityLabel("Voice snippets")
        } header: {
            Text("Voice snippets")
        } footer: {
            Text("One per line, as name = text. Example: my email = you@example.com. While dictating, say just the name to type the text. Say \"scratch that\" to remove what was just pasted.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var askAISections: some View {
        Section {
            Picker("Ask AI model", selection: $settings.askModel) {
                Text("Automatic (same as the action model)").tag("")
                ForEach(ollamaModels.filter(\.canChat)) { Text("\($0.name) (\($0.sizeLabel))").tag($0.name) }
                if !settings.askModel.isEmpty, !ollamaModels.contains(where: { $0.name == settings.askModel }) {
                    Text("\(settings.askModel) (not installed)").tag(settings.askModel)
                }
            }
            Text("Any model you've downloaded in Ollama works (\"ollama pull <name>\" adds one). Answering about your screen uses the action model. Ollama's cloud models are hidden.")
                .font(.caption).foregroundStyle(.secondary)
            if let ollamaError { Text(ollamaError).font(.caption).foregroundStyle(.red) }
            Toggle("Speak AI replies by default", isOn: $settings.speakRepliesByDefault)
            Toggle(isOn: $settings.butler) {
                Text("Butler style")
                Text("Prefers a British man's voice and answers calmly, with dry wit.")
            }
            .onChange(of: settings.butler) { _, on in
                if on { settings.voiceID = "" } // an earlier pick would win over the British voice
                settings.voicePitch = on ? 0.92 : 1
                settings.voiceSpeed = on ? 1.02 : 1
                Task { await refreshVoices() }
            }
            if settings.butler { TextField("Address me as", text: $settings.addressAs, prompt: Text("sir, ma'am, boss, or a name")) }
            Picker("Voice", selection: $settings.voiceID) {
                Text(voices.first.map { "Best installed: \($0.title)" } ?? "Best installed").tag("")
                ForEach(voices) { Text($0.title).tag($0.id) }
                if !settings.voiceID.isEmpty, !voices.isEmpty, !voices.contains(where: { $0.id == settings.voiceID }) {
                    Text("Removed voice").tag(settings.voiceID)
                }
            }
            Slider(value: $settings.voiceSpeed, in: 0.5...1.6) {
                Text("Speed")
            } minimumValueLabel: {
                Text("Slow").font(.caption)
            } maximumValueLabel: {
                Text("Fast").font(.caption)
            }
            Slider(value: $settings.voicePitch, in: 0.75...1.25) {
                Text("Pitch")
            } minimumValueLabel: {
                Text("Low").font(.caption)
            } maximumValueLabel: {
                Text("High").font(.caption)
            }
            HStack {
                if !voices.isEmpty, voices.allSatisfy({ $0.quality == 1 }) {
                    Text("Only standard voices are installed. Download a Premium one for natural speech.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Preview") { preview.play(settings.voiceID, speed: settings.voiceSpeed, pitch: settings.voicePitch, british: settings.butler) }
                Button("Get More Voices...") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
                }
            }
            Slider(value: $settings.panelBacking, in: 0...1) {
                Text("Panel background")
            } minimumValueLabel: {
                Text("Clear").font(.caption)
            } maximumValueLabel: {
                Text("Frosted").font(.caption)
            }
        } header: {
            Text("Ask AI")
        } footer: {
            Text("Press Shift + \(TalkKey.name) to open or close, or Command + Shift + \(TalkKey.name) for hands-free. The model leaves memory after 5 idle minutes.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        Section {
            Picker("Model", selection: $settings.modelTier) {
                ForEach(ModelTier.allCases) { Text($0.title).tag($0) }
            }
            Text(settings.modelTier == .speed
                ? "The quickest. About 4.5 GB of memory while Ask AI is open; downloads 3.3 GB the first time."
                : "Understands more, a little slower: usually under 2 seconds per request. Takes about 15 seconds to get ready, and about 5 GB of memory while in use. Downloads 3.3 GB the first time.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Either one answers, runs commands and works the screen as a single model, so nothing reloads between them. Tasks work from the text on screen and look at a picture only when they need to. A model picked below, or another AI server, is used instead.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("AI Power")
        } footer: {
            Text("Memory is used only while Ask AI is open, and freed after 5 idle minutes.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        Section("Other AI server (optional)") {
            TextField("Address", text: $serverAddress, prompt: Text("localhost:1234"))
            if !serverAddress.isEmpty {
                if let url = LocalServer.url(serverAddress) {
                    if !LocalServer.isLocal(url) {
                        Text(LocalServer.warning).font(.caption).foregroundStyle(.red)
                        Toggle("Allow sending screen text & screenshots to remote endpoint", isOn: $serverShareScreen)
                        Toggle("Allow sending saved memories to remote endpoint", isOn: $serverShareMemory)
                    }
                } else {
                    Text("That address can't be used (online servers need https). Capsay is using Ollama.").font(.caption).foregroundStyle(.red)
                }
                SecureField("API key", text: $serverKey, prompt: Text("only if the server needs one"))
                TextField("Model", text: $serverModel, prompt: Text("needed if the server has several"))
                Toggle("This model can read pictures", isOn: $serverSees)
                HStack {
                    Button("Test Connection") {
                        serverStatus = (true, "Testing...")
                        Task { serverStatus = await LocalServer.test() }
                    }
                    if let serverStatus {
                        Text(serverStatus.message).font(.caption).foregroundStyle(serverStatus.passed ? .green : .red)
                    }
                }
            }
            Text("For LM Studio, llama.cpp, online services and other OpenAI-compatible servers. Leave the address empty to use Ollama. Load the model with at least 8,000 tokens of context. The model choices below are then ignored.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { loadServerKey() }
        .onChange(of: serverAddress) { loadServerKey() }
        .onChange(of: serverKey) {
            if let url = LocalServer.url(serverAddress), !ServerKey.set(serverKey, LocalServer.account(url)) {
                serverStatus = (false, "The Keychain didn't save the key.")
            }
        }
        .onChange(of: serverModel) { serverStatus = nil }
    }

    private func loadServerKey() {
        serverKey = LocalServer.url(serverAddress).map { ServerKey.get(LocalServer.account($0)) } ?? ""
        serverStatus = nil
    }

    @ViewBuilder private var controlSections: some View {
        Section {
            Toggle(isOn: $settings.macControl) {
                Text("Mac Control")
                Text("Capsay works out whether you are asking or giving a command, and loads the right model. Off means it only answers.")
            }
            Picker("Action model", selection: $settings.actionModel) {
                Text("Automatic (\(ActionEngine.automatic(from: ollamaModels)?.name ?? ActionEngine.fallback))").tag("")
                ForEach(ollamaModels.filter(\.canChat)) { Text("\($0.name) (\($0.sizeLabel))").tag($0.name) }
                if !settings.actionModel.isEmpty, !ollamaModels.contains(where: { $0.name == settings.actionModel }) {
                    Text("\(settings.actionModel) (not installed)").tag(settings.actionModel)
                }
            }
            if let model = settings.actionModel.isEmpty
                ? ActionEngine.automatic(from: ollamaModels) : ollamaModels.first(where: { $0.name == settings.actionModel }),
               model.size > ActionEngine.maxSize {
                Text("\(model.name) goes over the 5.5 GB memory budget. Choose Automatic for a smaller copy.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text(VoiceShortcuts.modelAdvice()).font(.caption).foregroundStyle(.secondary)
            Picker("Pointer speed", selection: $settings.pointerSpeed) {
                ForEach(PointerSpeed.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text("Longer jobs (\u{201C}add AA batteries to my Amazon cart\u{201D}) run step by step while Capsay watches the screen. Moving the mouse or typing pauses; hold \(TalkKey.name) to change course; press Esc twice to stop.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Mac Control")
        } footer: {
            Text("Quitting, sending, deleting, buying, and anything typed in a terminal ask first. Password fields are never typed into.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        Section {
            Toggle(isOn: $settings.wakeWord) {
                Text("Listen for \"\(settings.assistantName)\" or \"Hey \(settings.assistantName)\"")
                Text("Keeps the microphone open. Speech is checked on this Mac and dropped unless it starts with the name. Say the name before each request.")
            }
            TextField("Name", text: $settings.assistantName)
            Toggle(isOn: $settings.interrupting) {
                Text("Interrupt by voice")
                Text("In hands-free, say \"stop\", \"wait\" or the name while it talks. With headphones, anything you say works.")
            }
            Toggle(isOn: $settings.talkDuringTasks) {
                Text("Talk during tasks (beta)")
                Text("Hands-free keeps listening while a task runs. A change is made right away; another job waits its turn. The Mac's volume drops while you speak. It can mistake what it hears, so it's off until you turn it on. Capsay's own models only.")
            }
            HStack {
                Text("What it remembers (\(MemoryStore.facts().count))")
                Spacer()
                Button("Edit File") {
                    if !FileManager.default.fileExists(atPath: MemoryStore.file.path) { try? Data().write(to: MemoryStore.file) }
                    NSWorkspace.shared.open(MemoryStore.file)
                }
            }
            HStack {
                Text("Smart home, Focus, Bluetooth and Find My go to Siri, through Type to Siri.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Siri Settings...") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!) }
            }
        } header: {
            Text("Assistant")
        }

        Section {
            ForEach($routines.routines) { $routine in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("Name", text: $routine.name, prompt: Text("Study mode")).labelsHidden()
                        Button("Delete", role: .destructive) { routines.routines.removeAll { $0.id == routine.id } }
                    }
                    TextEditor(text: Binding(
                        get: { routine.steps.joined(separator: "\n") },
                        set: { routine.steps = $0.components(separatedBy: "\n") }))
                        .font(.body).frame(height: 70)
                        .accessibilityLabel("Steps for \(routine.name)")
                }
            }
            Button("Add Routine") { routines.routines.append(Routine(name: "Study mode", steps: ["open Notes", "put this on the left"])) }
        } header: {
            Text("Routines")
        } footer: {
            Text("One command per line, worded as you would say it. Say the name to run it, or say \"When I say study mode, open Notes and play music\".")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tab(_ title: String, _ icon: String, @ViewBuilder content: () -> some View) -> some View {
        Form(content: content)
            .formStyle(.grouped)
            .tabItem { Label(title, systemImage: icon) }
    }

    private func permissionRow(_ title: String, _ detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(granted ? .green : .red)
                .accessibilityLabel(granted ? "Granted" : "Not granted")
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(granted ? "Open Settings" : "Grant Access", action: action)
        }
    }

    private func statusLine(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(text.hasPrefix("Failed") ? Color.red : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private var ollamaPicker: some View {
        if ollamaModels.isEmpty {
            Text("No local Ollama models found.").font(.caption).foregroundStyle(.red)
        } else {
            Picker("Ollama model", selection: $settings.ollamaModel) {
                Text("Choose...").tag("")
                ForEach(ollamaModels) { Text($0.name).tag($0.name) }
            }
            Text("Cloud-hosted Ollama models are hidden so dictation never leaves this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func refreshVoices() async {
        let british = settings.butler
        voices = await Task.detached { Voices.installed(british: british) }.value
    }

    private func refreshOllama() async {
        do {
            ollamaModels = try await OllamaClient.localModels()
            ollamaError = nil
            if settings.cleanupModel == .ollama, !settings.ollamaModel.isEmpty,
               !ollamaModels.contains(where: { $0.name == settings.ollamaModel }) { settings.ollamaModel = "" }
        } catch {
            ollamaError = error.localizedDescription
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        guard on != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
