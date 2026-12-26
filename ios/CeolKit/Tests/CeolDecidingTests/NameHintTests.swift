// A name a person gives the meter, against a tune's name: the same cases the listener
// (lab/tests/test_listen_hints.py NAME_CASES) and the web's meter.js are held to.

import Testing

@testable import CeolDeciding

@Suite("A name given to the meter")
struct NameHintTests {
    @Test("Each word given starts a word of the name; the, apostrophes and accents don't count",
          arguments: [
              ("kesh", "The Kesh", true),
              ("Kesh", "Kesh Jig, The", true),
              ("mason ap", "The Mason's Apron", true),
              ("masons", "The Mason’s Apron", true),
              ("apron mason", "The Mason's Apron", true),
              ("the", "The Kesh", false),
              ("esh", "The Kesh", false),
              ("cailin", "An Cailín Rua", true),
              ("", "The Kesh", false),
          ])
    func matches(_ c: (String, String, Bool)) {
        #expect(NameHint.matches(NameHint.words(c.0), c.1) == c.2)
    }
}
