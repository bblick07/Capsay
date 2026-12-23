import SwiftUI
import UniformTypeIdentifiers

/// Sends feedback to the developer's Google script, which emails it. Only when Send is pressed.
enum Feedback {
    static let endpoint = URL(string: "https://script.google.com/macros/s/AKfycbxlWE1be6jAc0Tbkswudmi8Hxr6Wsv14PSXs6AAH3NLIX4RpJ-kMwz4_aiqZu98YRri/exec")!
    static let maxBytes = 15_000_000, maxFiles = 5

    static func size(_ file: URL) -> Int { (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    static func body(message: String, email: String, files: [URL]) throws -> Data {
        let attached = try files.map { file in
            ["name": file.lastPathComponent,
             "type": UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
             "data": try Data(contentsOf: file).base64EncodedString()]
        }
        return try JSONSerialization.data(withJSONObject: ["message": message, "email": email, "platform": "Mac", "version": Updater.current, "files": attached] as [String: Any])
    }

    static func send(message: String, email: String, files: [URL]) async -> Bool {
        do {
            var request = URLRequest(url: endpoint, timeoutInterval: 120)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try body(message: message, email: email, files: files)
            let (reply, _) = try await URLSession.shared.data(for: request)
            return String(data: reply, encoding: .utf8) == "ok"
        } catch {
            return false
        }
    }
}

struct FeedbackView: View {
    let close: () -> Void
    @State private var message = ""
    @State private var email = ""
    @State private var files: [URL] = []
    @State private var note = ""
    @State private var sending = false
    @State private var sent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sent {
                Text("Thank you, your feedback was sent.").font(.title3)
                Button("Close", action: close)
            } else {
                Text("What happened, or what would you like?").font(.headline)
                TextEditor(text: $message).frame(height: 130).border(.separator)
                TextField("Your email, if you'd like a reply (optional)", text: $email)
                HStack {
                    Button("Add Screenshot or Video...", action: pick)
                    Text("optional").foregroundStyle(.secondary)
                }
                ForEach(files, id: \.self) { file in
                    HStack {
                        Text(file.lastPathComponent).lineLimit(1)
                        Button("Remove") { files.removeAll { $0 == file } }.buttonStyle(.link)
                    }
                }
                Text("This is sent to Capsay's developer over the internet, only when you press Send.").font(.caption).foregroundStyle(.secondary)
                if !note.isEmpty { Text(note).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("Cancel", action: close)
                    Button(sending ? "Sending..." : "Send", action: submit).buttonStyle(.borderedProminent)
                        .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 460, alignment: .leading)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let all = files + panel.urls.filter { !files.contains($0) }
        if all.count > Feedback.maxFiles || all.map(Feedback.size).reduce(0, +) > Feedback.maxBytes {
            note = "Attach up to \(Feedback.maxFiles) files, 15 MB in total."
        } else {
            files = all
            note = ""
        }
    }

    private func submit() {
        sending = true
        note = ""
        Task {
            sent = await Feedback.send(message: message, email: email, files: files)
            sending = false
            if !sent { note = "That didn't send. Check your internet connection and try again." }
        }
    }
}
