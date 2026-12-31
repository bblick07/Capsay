import SwiftUI

/// The guided tour of every feature, shown on first launch and from the menu.
struct TourView: View {
    struct Step { let title, text: String; var say: [String] = []; var practice = false; var allow = false }

    static var steps: [Step] { [
        Step(title: "Welcome to Capsay", text: "Capsay turns \(TalkKey.name) into a voice key. It lives in the menu bar at the top of the screen.\(TalkKey.current == .capsLock ? " A quick tap on it still works as usual." : "") The first time, the models need a few minutes to download."),
        Step(title: "Two permissions", text: "Your Mac will ask you to allow these. It does that for any app that listens or types, and you can turn them off again in System Settings.", allow: true),
        Step(title: "Type with your voice", text: "Click in the box below, hold \(TalkKey.name), talk, and let go. Corrections and \"um\"s are cleaned up.", say: ["Let's meet at three, actually make it four."], practice: true),
        Step(title: "Fix and reuse", text: "Say \"scratch that\" right after dictating to remove it. In Settings you can save snippets, then say a snippet's name to type it.", say: ["Scratch that", "my email"], practice: true),
        Step(title: "Ask AI", text: "Press Shift + \(TalkKey.name) to open the chat, then hold \(TalkKey.name) to talk. Ask anything, or ask about what's on your screen. Esc closes it.", say: ["Why is the sky blue?", "Summarize this page."]),
        Step(title: "Voice commands", text: "In the chat, tell your Mac what to do. This needs Mac Control, which you can switch on in the menu.", say: ["Open Safari", "Volume down", "Set a timer for ten minutes", "Play a cooking video"]),
        Step(title: "Screen tasks", text: "Capsay can work through a website or app step by step. Move the mouse to pause, hold \(TalkKey.name) to change course, press Esc twice to stop. It asks before sending, buying or deleting, so you can answer \"yes\" or \"no\" out loud. It can make mistakes, so watch it.", say: ["Go to Wikipedia and look up the Eiffel Tower."]),
        Step(title: "Hands-free and wake word", text: "Tap \(TalkKey.name) twice to type hands-free: just talk, and tap it twice again to stop. For the AI, press Cmd + Shift + \(TalkKey.name) to keep listening without holding a key. Or turn on \"Listen for Hey Jarvis\" in the menu and just say the name before each request.", say: ["Jarvis, what time is it?"]),
        Step(title: "You're ready", text: "Open this tour again any time from the Capsay menu (Show Tour). Settings lets you change models, voice, vocabulary and more. By default, the speech and AI models run on your Mac."),
    ] }

    let close: () -> Void
    @State private var index = 0
    @State private var typed = ""
    @FocusState private var typing: Bool
    @ObservedObject private var permissions = Permissions.shared

    var body: some View {
        let step = Self.steps[index]
        VStack(alignment: .leading, spacing: 14) {
            Text("\(index + 1) of \(Self.steps.count)").font(.caption).foregroundStyle(.secondary)
            Text(step.title).font(.title2.bold())
            Text(step.text).fixedSize(horizontal: false, vertical: true)
            if !step.say.isEmpty {
                Text("Try saying:").font(.headline)
                ForEach(step.say, id: \.self) { Text("\u{201C}\($0)\u{201D}").foregroundStyle(.secondary) }
            }
            if step.allow {
                allowRow("Microphone", "So Capsay can hear you. It records while you hold the key, hands-free, or if you turn on the wake word.",
                         granted: permissions.microphoneGranted, ask: permissions.requestMicrophone)
                allowRow("Accessibility", "So Capsay can notice the key and type your words. In the list that opens, switch Capsay on.",
                         granted: permissions.accessibility, ask: permissions.requestAccessibility)
                Text("Later, if you ask about your screen, your Mac may ask to allow Screen Recording. Capsay looks at the screen only when a request needs it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if step.practice {
                TextEditor(text: $typed).focused($typing).frame(height: 70).border(.separator)
                    .onAppear { typing = true }
            }
            Spacer()
            HStack {
                Button("Skip Tour", action: close)
                Spacer()
                Button("Back") { index -= 1 }.disabled(index == 0)
                Button(index == Self.steps.count - 1 ? "Finish" : "Next") {
                    if index == Self.steps.count - 1 { close() } else { index += 1; typed = "" }
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 480, height: 430, alignment: .topLeading)
    }

    private func allowRow(_ title: String, _ why: String, granted: Bool, ask: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else { Button("Allow", action: ask) }
        }
    }
}
