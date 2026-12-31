// The cases frontend/tests/sessionsdir.placetunes.test.js pins.

import Testing

@testable import CeolLogic

private let tunes: [PlaceTunesRules.Entry] = [
    .init(tuneID: 1, name: "Cooley's", type: "Reel"),
    .init(tuneID: 2, name: "Kesh, The", type: "Jig"),
    .init(tuneID: 3, name: "Silver Spear, The", type: "Reel"),
    .init(tuneID: 4, name: "Dennis Murphy's", type: "Polka"),
    .init(tuneID: 5, name: "Odd One", type: "Schottische"),
    .init(tuneID: 6, name: "Maíd Behind the Bar, The", type: nil),
]

private func ids(type: String = "", search: String = "") -> [Int] {
    PlaceTunesRules.filter(tunes, type: type, search: search).map { tunes[$0].tuneID }
}

@Suite("PlaceTunesRules")
struct PlaceTunesRulesTests {
    @Test("the types present, common ones first, unknown ones last")
    func types() {
        #expect(PlaceTunesRules.typesPresent(tunes) == ["reel", "jig", "polka", "schottische"])
        #expect(PlaceTunesRules.typesPresent([]) == [])
    }

    @Test("filters by type, and finds \"the kesh\" in \"Kesh, The\"")
    func filters() {
        #expect(ids(type: "reel") == [1, 3])
        #expect(ids(search: "the kesh") == [2])
        #expect(ids(search: "kesh") == [2])
        #expect(ids(search: "Cooley\u{2019}s") == [1])
        #expect(ids(type: "reel", search: "s") == [1, 3])
        #expect(ids() == [1, 2, 3, 4, 5, 6])
    }

    @Test("the search strips accents, on both sides")
    func accents() {
        #expect(ids(search: "maid") == [6])
        #expect(ids(search: "the maíd") == [6])
    }

    @Test("a trailing article moves to the front")
    func fold() {
        #expect(PlaceTunesRules.foldName("Silver Spear, The") == "the silver spear")
        #expect(PlaceTunesRules.foldName("Bucks of Oranmore, The") == "the bucks of oranmore")
        #expect(PlaceTunesRules.foldName("Cooley's") == "cooley's")
    }

    @Test("a share rounds, but a played tune is never 0%")
    func share() {
        #expect(PlaceTunesRules.sharePercent(0.634) == 63)
        #expect(PlaceTunesRules.sharePercent(0.004) == 1)
        #expect(PlaceTunesRules.sharePercent(0) == 0)
    }
}
