import Foundation

/// Pure helpers for drafting a text.
enum TextMessage {
    /// Opens Messages with a draft addressed to this number. Nothing is sent by opening it.
    static func draftURL(number: String, text: String) -> URL? {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        guard let body = text.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        return URL(string: text.isEmpty ? "sms:\(number)" : "sms:\(number)&body=\(body)")
    }

    /// Whether the compose field holds exactly this draft (Messages may curl quotes and join dashes).
    static func matches(_ field: String?, _ text: String) -> Bool {
        func plain(_ s: String) -> String {
            var t = s.replacingOccurrences(of: "\u{FFFC}", with: "")
            for (from, to) in ["’": "'", "‘": "'", "“": "\"", "”": "\"", "—": "--", "…": "..."] { t = t.replacingOccurrences(of: from, with: to) }
            return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard let field else { return false }
        let wanted = plain(text)
        return !wanted.isEmpty && plain(field) == wanted
    }

    /// Whether the compose field holds one picture and exactly these words. An attachment reads as U+FFFC.
    static func holdsPicture(_ field: String?, _ text: String) -> Bool {
        guard let field, field.filter({ $0 == "\u{FFFC}" }).count == 1 else { return false }
        let words = field.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? words.isEmpty : matches(words, text)
    }

    /// Last four digits, enough to tell numbers apart on screen.
    static func tail(_ number: String) -> String { "ending in " + number.filter(\.isNumber).suffix(4) }
}
