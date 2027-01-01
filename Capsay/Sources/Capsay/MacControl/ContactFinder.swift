import Contacts

/// Looks up one person's number. Nothing from Contacts is given to a model, logged or kept.
enum ContactFinder {
    struct Person: Equatable, Sendable { let name: String; let number: String }

    enum Failure: LocalizedError {
        case denied, unknown(String), several(String, Int), noNumber(String)
        var errorDescription: String? {
            switch self {
            case .denied: return "Allow Capsay under System Settings > Privacy & Security > Contacts."
            case .unknown(let name): return "I couldn't find \(name) in Contacts."
            case .several(let name, let n): return "\(n) contacts match \(name). Say the full name."
            case .noNumber(let name): return "\(name) has no phone number in Contacts."
            }
        }
    }

    static func find(_ said: String) async throws -> Person {
        let name = said.replacingOccurrences(of: #"^(?i)my\s+(?=\S)"#, with: "", options: .regularExpression) // "my mom" is saved as Mom
        let store = CNContactStore()
        guard (try? await store.requestAccess(for: .contacts)) == true else { throw Failure.denied }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                    CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        var people: [(names: [String], contact: CNContact)] = []
        try store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let full = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            people.append(([full, contact.nickname, contact.givenName, contact.organizationName], contact))
        }
        let names = people.map(\.names)
        guard let index = try choose(name, from: names) ?? soundalike(name, from: names.map { $0[0] }) ?? spelledOtherwise(name, from: names.map { $0[2] }) else { throw Failure.unknown(name) }
        let contact = people[index].contact
        let shown = people[index].names.first { !$0.isEmpty } ?? name
        let wanted = [CNLabelPhoneNumberiPhone, CNLabelPhoneNumberMobile, CNLabelPhoneNumberMain]
        let numbers = contact.phoneNumbers
        let best = wanted.lazy.compactMap { label in numbers.first { $0.label == label } }.first ?? numbers.first
        guard let best, let clean = normalize(best.value.stringValue) else { throw Failure.noNumber(shown) }
        return Person(name: shown, number: clean)
    }

    /// Each entry is [full, nickname, first, company]. A whole full name or nickname beats a
    /// first name; more than one match at the same level is an error, never a guess.
    static func choose(_ name: String, from people: [[String]]) throws -> Int? {
        func key(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        let wanted = key(name)
        guard !wanted.isEmpty else { return nil }
        for level in [[0, 1], [2], [3]] {
            let hits = people.indices.filter { i in level.contains { key(people[i][$0]) == wanted } }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { throw Failure.several(name, hits.count) }
        }
        return nil
    }

    /// "Lena" for Laina, "Jon" for John: a first name alone, when just one contact's starts and ends the same way
    /// and differs only in its vowels or a silent letter. The real name is shown before anything is sent.
    static func spelledOtherwise(_ name: String, from firsts: [String]) -> Int? {
        func bones(_ s: String) -> String {
            let letters = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().filter(\.isLetter)
                .replacingOccurrences(of: "h$", with: "", options: .regularExpression)
            var out = ""
            for (i, c) in letters.enumerated() where i == 0 || !"aeiouyh".contains(c) {
                let c: Character = c == "c" || c == "q" ? "k" : c == "z" ? "s" : c
                if out.last != c { out.append(c) }
            }
            return out + (letters.last.map { "aeiouy".contains($0) ? ($0 == "a" ? "a" : "e") : "" } ?? "")
        }
        func length(_ s: String) -> Int { s.filter(\.isLetter).count }
        guard !name.contains(" "), length(name) >= 3 else { return nil }
        let hits = firsts.indices.filter { length(firsts[$0]) >= 3 && abs(length(firsts[$0]) - length(name)) <= 2 && bones(firsts[$0]) == bones(name) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// A full name that sounds the same ("Jordan Delanie", "Jordan D. Laney"). The first name must
    /// match and nobody else may come close. The real name and number are shown before sending.
    static func soundalike(_ name: String, from fullNames: [String]) -> Int? {
        func parts(_ s: String) -> [String] {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
                .split(whereSeparator: { !$0.isLetter }).map(String.init)
        }
        let said = parts(name)
        func sound(_ words: [String]) -> [UInt8] { HardWords.sounds(Array(words.joined().utf8.filter { $0 < 128 })) }
        func gap(_ a: [UInt8], _ b: [UInt8]) -> Double {
            let n = Double(max(a.count, b.count, 1))
            return (HardWords.distance(a, b, limit: n) ?? n) / n
        }
        // "Jordandelanie": a full name heard as one word, compared as one.
        let run = said.count == 1 && said[0].count >= 7
        guard said.count >= 2 || run else { return nil }
        let scored = fullNames.indices.compactMap { i -> (Int, Double)? in
            let words = parts(fullNames[i])
            if run { return words.count >= 2 && abs(words.joined().count - said[0].count) <= 2 ? (i, gap(sound(words), sound(said))) : nil }
            guard words.count >= 2, abs(words.dropFirst().joined().count - said.dropFirst().joined().count) <= 2, gap(sound([words[0]]), sound([said[0]])) <= 0.1 else { return nil }
            return (i, gap(sound(Array(words.dropFirst())), sound(Array(said.dropFirst()))))
        }.sorted { $0.1 < $1.1 }
        guard let best = scored.first, best.1 <= (run ? 0.2 : 0.34) else { return nil }
        if scored.count > 1, scored[1].1 - best.1 < 0.15 { return nil }
        return best.0
    }

    static func normalize(_ number: String) -> String? {
        let clean = number.filter { $0.isASCII && ($0.isNumber || $0 == "+") }
        return clean.filter(\.isNumber).count >= 3 && !clean.dropFirst().contains("+") ? clean : nil
    }
}
