import Foundation

/// Things said on their own while dictating, and which model fits this Mac. Pure code.
enum VoiceShortcuts {
    /// "Scratch that": take back what was just pasted.
    static func isScratch(_ heard: String) -> Bool {
        heard.range(of: #"(?i)^\W*(?:(?:ok(?:ay)?|um|uh)[,. ]+)?(?:scratch|undo|delete) that\W*$"#, options: .regularExpression) != nil
    }

    /// The saved text for "my email" or "type my address", when that is all that was said.
    /// `saved` is one "name = text" per line.
    static func snippet(for heard: String, in saved: String) -> String? {
        func key(_ s: String) -> String {
            s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        var said = key(heard)
        for verb in ["insert ", "type ", "paste "] where said.hasPrefix(verb) { said.removeFirst(verb.count) }
        for line in saved.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[1].isEmpty, !said.isEmpty, key(parts[0]) == said { return parts[1] }
        }
        return nil
    }

    static func modelAdvice(memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        let gb = Int((Double(memoryBytes) / 1_073_741_824).rounded())
        if gb >= 32 { return "This Mac has \(gb) GB of memory. Automatic is the fastest; for better answers you could try \"ollama pull gemma4:12b\" (about 8 GB)." }
        if gb >= 24 { return "This Mac has \(gb) GB of memory. Automatic is the fastest; for better answers you could try \"ollama pull qwen3-vl:8b-instruct\" (about 6 GB)." }
        return "This Mac has \(gb) GB of memory. Stay on Automatic: larger models would be slow here."
    }
}
