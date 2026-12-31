// A place page's Tunes tab (spec 062): a port of frontend/src/sessionsdir/placetunes.js.
// The server ranks (GET /api/places/<slug>/tunes); these only narrow and label, so they
// are tested without it.
//
// One deliberate difference, as in SessionsRules: the search also strips accents, on
// both sides (LogState.normName), so "maid" finds "Maíd".

import Foundation

public enum PlaceTunesRules {
    public struct Entry: Sendable {
        public var tuneID: Int
        public var name: String
        public var type: String?

        public init(tuneID: Int, name: String, type: String?) {
            self.tuneID = tuneID
            self.name = name
            self.type = type
        }
    }

    /// The order the type filter lists the types in: the common ones first.
    static let typeOrder = [
        "reel", "jig", "polka", "hornpipe", "slide", "slip jig", "waltz", "barndance", "strathspey", "march",
        "mazurka", "three-two",
    ]

    /// The tune types present, in `typeOrder` (unknown types after, by name). Values are
    /// lower-case, as the filter compares them.
    public static func typesPresent(_ tunes: [Entry]) -> [String] {
        let seen = Set(tunes.compactMap { $0.type?.lowercased() }.filter { !$0.isEmpty })
        return typeOrder.filter(seen.contains) + seen.filter { !typeOrder.contains($0) }.sorted()
    }

    /// "Kesh, The" and "The Kesh" are the same search: thesession.org's trailing article
    /// moves to the front, and quotes, accents and case are folded.
    public static func foldName(_ s: String) -> String {
        let n = LogState.normName(s)
        for article in ["the", "an", "a"] where n.hasSuffix(", \(article)") {
            return "\(article) \(n.dropLast(article.count + 2))"
        }
        return n
    }

    /// The indices of the tunes that pass the type filter ("" = all) and the search, in
    /// their order.
    public static func filter(_ tunes: [Entry], type: String = "", search: String = "") -> [Int] {
        let q = foldName(search)
        return tunes.indices.filter { i in
            let t = tunes[i]
            if !type.isEmpty, (t.type ?? "").lowercased() != type { return false }
            if !q.isEmpty, !foldName(t.name).contains(q) { return false }
            return true
        }
    }

    /// A session's share of nights as a whole percent, at least 1 when the tune was
    /// played there at all (0.004 is "played", not "0%").
    public static func sharePercent(_ share: Double) -> Int {
        share <= 0 ? 0 : max(1, Int((share * 100).rounded()))
    }
}
