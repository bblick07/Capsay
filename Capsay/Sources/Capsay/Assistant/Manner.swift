import Foundation

/// How replies sound. Style only: it never reaches the instructions that decide actions.
enum Manner {
    static func prompt(butler: Bool) -> String? {
        butler ? "Manner: speak like a composed British butler, calm, precise and courteous, with a touch of dry wit. No emoji, no gushing, no stage directions. "
            + "Always give the actual answer first, correct and complete, in one or two short sentences. The manner must never change the facts." : nil
    }

    /// What is said aloud after something was done. The politeness is added here, in code:
    /// asking a small model to add it made it garble answers.
    static func done(_ text: String, butler: Bool, addressAs: String, turn: Int) -> String {
        guard butler else { return text }
        let name = addressAs.trimmingCharacters(in: .whitespaces).prefix(24).filter { $0.isLetter || $0 == " " || $0 == "." || $0 == "'" }
        let lines = ["Very good", "Done", "As you wish", "Right away"]
        return lines[abs(turn) % lines.count] + (name.isEmpty ? "" : ", " + name) + ". " + text
    }
}
