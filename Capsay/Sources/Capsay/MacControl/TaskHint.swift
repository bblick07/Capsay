import Foundation

/// Requests that are jobs of several steps on screen, recognized without asking a model: neither
/// local model reliably chose a task for "add double A batteries to my cart".
enum TaskHint {
    private static let patterns = [
        // Answering what is open: only the screen says whom and where.
        #"^(?:(?:can you|could you|please|ok|okay)\s+)*(?:reply|respond|write back)\b(?! to me\b)"#,
        // Carts, baskets, wishlists, playlists on a site
        // "card" is how the speech model often hears "cart".
        #"\b(?:add|put|throw|get|place)\b.+\b(?:to|in|into) (?:(?:my|the|our|an?) )?(?:[\w.]+ )?(?:shopping )?(?:cart|card|basket|bag|wish ?list|registry)\b"#,
        // "go to Amazon and get/find/buy ...", "on YouTube find ..."
        #"^(?:(?:can you|could you|please|hey)\s+)*(?:go to|open|on|use|visit|head to)\s+[\w.' -]{2,30}?\s+(?:and|then|,)\s+(?:then\s+)?(?:get|find|buy|order|look for|look up|add|book|reserve|sign up|subscribe|pick|choose|check|compare|fill|apply|schedule|download|watch|play|like|follow|save|change|set|turn|make|create|write|post|send|reply|delete|remove|cancel)\b"#,
        // Shopping and booking
        #"\b(?:buy|order|purchase|book|reserve)\b.+\b(?:on|from|at)\s+(?:amazon|ebay|target|walmart|best buy|etsy|doordash|uber ?eats|instacart|opentable|expedia|airbnb|booking|kayak|google flights)\b"#,
        #"\bfind (?:me )?(?:the )?(?:cheapest|best|lowest|highest|top|nearest|closest)\b"#,
        // Forms and settings that take clicking around
        #"\b(?:fill (?:in|out)|sign (?:me )?up for|apply for|register for|unsubscribe from)\b"#,
        #"\b(?:in|on|using) (?:system settings|system preferences|settings app)\b"#,
        // Handing over control
        #"\b(?:take over|take control|do (?:it|this|that) for me|handle (?:it|this|that) for me|you do it)\b"#,
        #"\b(?:control|use|drive) (?:my |the )?(?:screen|computer|mac|mouse)\b"#,
        // Games and puzzles on screen
        #"\b(?:finish|solve|complete|do|play|beat|fill in|fill out)\b.*\b(?:puzzle|sudoku|crossword|wordle|game|level|quiz|worksheet)\b"#,
    ]

    /// The person asked for something done on a site or in an app, not just for it to open.
    /// When the model only opens a page for such a request, the job is run as a task instead.
    static func asksForMoreThanOpening(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.range(of: #"\b(?:add|buy|order|purchase|book|reserve|sign up|subscribe|fill (?:in|out)|apply|register|post|reply|comment|like|follow|download|upload|compare|find (?:me )?(?:the )?(?:cheapest|best))\b"#,
                       options: .regularExpression) != nil
    }

    static func isTask(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        // Questions about how to do something are answered, not done.
        if t.range(of: #"^(?:how (?:do|can|would|should) (?:i|you)|what(?:'s| is) the (?:best|easiest) way|is it possible|can i)\b"#, options: .regularExpression) != nil { return false }
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }
}
