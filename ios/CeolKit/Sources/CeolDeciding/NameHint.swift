// A name a person gives the meter ("it's called kesh", spec 059): its words against a
// tune's name, as the listener's name_words / name_matches (lab/tools/listen.py) and
// the web's meter.js nameWords / nameMatches, held to the same cases.

import Foundation

public enum NameHint {
    static let skip: Set<String> = ["the", "a", "an"]

    /// A name's words, for matching: lower case, accents and apostrophes gone
    /// ("Mason's" -> "masons"), and without "the", "a", "an".
    public static func words(_ text: String?) -> [String] {
        let ascii = String(String.UnicodeScalarView(
            (text ?? "").decomposedStringWithCompatibilityMapping.unicodeScalars.filter(\.isASCII)))
        let s = ascii.lowercased().replacingOccurrences(of: "'", with: "")
        return s.split { !(("a"..."z").contains($0) || ("0"..."9").contains($0)) }
            .map(String.init).filter { !skip.contains($0) }
    }

    /// Every word given starts a word of the name ("kesh" -> "The Kesh"). No words
    /// given, no match.
    public static func matches(_ hintWords: [String], _ name: String?) -> Bool {
        guard !hintWords.isEmpty else { return false }
        let ws = words(name)
        return hintWords.allSatisfy { h in ws.contains { $0.hasPrefix(h) } }
    }
}
