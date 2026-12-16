import Foundation

/// A spoken reply to a confirmation card. Only a whole, plain yes or no counts;
/// anything longer or mixed ("yes but not yet") is not an answer.
enum SpokenAnswer {
    case yes, no

    /// What the card is about, so "send it" answers a text and "quit Safari" does not answer "Quit Spotify?".
    struct Topic: Equatable, Sendable {
        let verbs: [String]
        let subject: String
    }

    private static let yesWords: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "confirm", "confirmed", "correct", "do it", "go ahead", "go for it",
        "yes do it", "yes go ahead", "yes confirm", "i confirm", "yes i confirm", "confirm it", "yes i'm sure", "i'm sure", "absolutely",
        "definitely", "yes sure", "yeah sure", "yes yes", "yeah do it"]
    /// Things people say in passing. They count while Caps Lock is held, but in hands-free
    /// mode the microphone hears the whole room, so they are ignored there.
    private static let casualWords: Set<String> = [
        "yeah", "yep", "yup", "sure", "ok", "okay", "correct", "absolutely", "definitely", "yeah sure", "yes yes", "i'm sure", "quit", "close", "send", "type", "press", "text", "click", "tap"]

    static func isCasual(_ text: String) -> Bool { casualWords.contains(words(text)) }

    private static let yesTokens: Set<String> = ["yes", "yeah", "yep", "yup", "sure", "okay", "ok", "confirm", "absolutely", "definitely"]
    private static let linkWords: Set<String> = ["i", "do", "it", "that", "that's", "the", "to", "go", "ahead", "and", "right", "correct", "now", "please", "app", "text", "message", "fine", "good", "for", "me", "i'm"]

    private static let noWords: Set<String> = [
        "no", "nope", "nah", "cancel", "cancel it", "cancel that", "stop", "don't", "do not", "don't do it", "no don't", "never mind",
        "nevermind", "no cancel", "no stop", "no no", "no way", "leave it", "forget it", "wait", "no wait"]

    static func parse(_ text: String, topic: Topic) -> SpokenAnswer? {
        if let plain = bare(text) { return plain }
        let said = words(text), subject = words(topic.subject)
        // "Yes, send it please", "yep go ahead and send the text": every word agrees, none objects.
        let list = said.split(separator: " ").map(String.init)
        let agree = yesTokens.union(topic.verbs)
        let allowed = agree.union(linkWords).union(subject.split(separator: " ").map(String.init))
        if list.count <= 8, list.contains(where: yesTokens.contains), list.allSatisfy(allowed.contains) { return .yes }
        for verb in topic.verbs {
            let objects = ["", " it", " that"] + (subject.isEmpty ? [] : [" \(subject)", " to \(subject)", " the \(subject)"])
            for object in objects {
                let phrase = verb + object
                if said == phrase || said == "yes \(phrase)" || said == "yeah \(phrase)" { return .yes }
                if ["don't \(phrase)", "do not \(phrase)", "no don't \(phrase)"].contains(said) { return .no }
            }
        }
        return nil
    }

    /// A yes or no that means the same whatever was asked.
    static func bare(_ text: String) -> SpokenAnswer? {
        let said = words(text)
        return yesWords.contains(said) ? .yes : noWords.contains(said) ? .no : nil
    }

    private static func words(_ s: String) -> String {
        var said = String(s.lowercased().replacingOccurrences(of: "’", with: "'")
            .map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
        // Courtesy and filler do not change the answer.
        for filler in ["um", "uh", "please", "thanks", "thank you"] {
            said = (" " + said + " ").replacingOccurrences(of: " \(filler) ", with: " ").trimmingCharacters(in: .whitespaces)
        }
        return said
    }
}
