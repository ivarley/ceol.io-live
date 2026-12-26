"""What a person says about what is playing, besides naming a tune: its type
("it's a jig": tunes of that type and its like only, until cleared) and that it
isn't a tune (a song, say: nothing named until they say otherwise). The
deciding half, on chunks made by hand, so no models are needed."""
import tempfile
from types import SimpleNamespace

from lab.bench.stream import NONE
from lab.tools.listen import Listener

TYPES = {1: "reel", 2: "Jig", 3: "slide", 4: "hornpipe"}


def listener():
    m = SimpleNamespace(frontends=[], names={k: f"Tune {k}" for k in TYPES}, types=TYPES, tempo=None,
                        merged=False, index=None, aligner=None, fallback=None, n_settings={},
                        tuneness=SimpleNamespace(meta={"gamma": 0.0, "kappa": 0.0}),
                        round_lengths=lambda tune_id: None)
    return Listener(tempfile.mkdtemp(), models=m, audio=False)


def chunk(t, scores):
    return {"t_ms": t, "scores": dict(scores), "floor": min(scores.values()), "n_notes": 40,
            "tune_logodds": 2.0}


def step(li, t, scores):
    li._decide(t, chunk(t, scores), False, 0.0)
    return li.state


SCORES = {1: 0.9, 2: 0.6, 3: 0.55, 4: 0.5}


def test_a_type_said_keeps_only_tunes_of_that_type_and_its_like():
    li = listener()
    assert step(li, 4000, SCORES)["shown"] == 1
    li.tap("type", types=["jig", "slide", "slip jig"])
    s = step(li, 8000, SCORES)
    assert {c["tune_id"] for c in s["top"]} <= {2, 3}
    assert s["shown"] in (2, 3)
    assert s["types"] == ["jig", "slide", "slip jig"]
    # the scorer aligns only those
    assert li.scorer.allow(2) and li.scorer.allow(3) and not li.scorer.allow(1)


def test_a_type_said_can_be_changed_and_cleared():
    li = listener()
    li.tap("type", types=["jig", "slide"])
    step(li, 4000, SCORES)
    li.tap("type", types=["reel", "hornpipe"])
    s = step(li, 8000, SCORES)
    assert {c["tune_id"] for c in s["top"]} <= {1, 4}
    li.tap("type", types=[])
    assert li.only_types is None and li.scorer.allow is None
    s = step(li, 12000, SCORES)
    assert "types" not in s
    assert 2 in {c["tune_id"] for c in s["top"]}


def test_not_a_tune_names_nothing_until_it_is_off():
    li = listener()
    step(li, 4000, SCORES)
    li.tap("not_tune", on=True)
    s = step(li, 8000, SCORES)
    assert s["not_tune"] is True and s["top"] == [] and s["shown"] is None and s["none"] == 1.0
    assert dict(li.decoder.belief(1))[NONE] > 0.99
    li.tap("not_tune", on=False)
    s = step(li, 12000, SCORES)
    assert "not_tune" not in s
    # it starts again from "not a tune", and hears the tune again
    for t in range(16000, 60000, 4000):
        s = step(li, t, SCORES)
    assert s["shown"] == 1


def test_taps_are_kept_with_what_was_said():
    import json
    import os

    li = listener()
    li.tap("type", types=["Jig"], why=None)
    li.tap("not_tune", on=True)
    li.tap("none", shown=[1], why="changed")
    with open(os.path.join(li.out_dir, "taps.jsonl")) as f:
        lines = [json.loads(x) for x in f]
    assert lines[0]["types"] == ["jig"]
    assert lines[1]["on"] is True
    assert lines[2]["why"] == "changed"


# The cases the web's meter.js and the phone's Decider are held to as well
# (frontend/tests/listenpage.test.js, CeolDecidingTests): a word given starts a
# word of the name; "the", apostrophes and accents don't count.
NAME_CASES = [
    ("kesh", "The Kesh", True),
    ("Kesh", "Kesh Jig, The", True),
    ("mason ap", "The Mason's Apron", True),
    ("masons", "The Mason’s Apron", True),
    ("apron mason", "The Mason's Apron", True),
    ("the", "The Kesh", False),
    ("esh", "The Kesh", False),
    ("cailin", "An Cailín Rua", True),
    ("", "The Kesh", False),
]


def test_a_name_given_matches_by_the_start_of_its_words():
    from lab.tools.listen import name_matches, name_words

    for hint, name, want in NAME_CASES:
        assert name_matches(name_words(hint), name) is want, (hint, name)


def test_a_name_given_names_only_tunes_it_matches_and_scores_them_all():
    li = listener()
    li.names.update({1: "The Silver Spear", 2: "The Kesh", 3: "The Star Above The Garter", 4: "Kesh Hornpipe"})
    li.tap("name", name="kesh")
    assert li.named == {2, 4}
    assert li.scorer.extra == {2, 4}
    s = step(li, 4000, SCORES)
    assert {c["tune_id"] for c in s["top"]} <= {2, 4}
    assert s["name"] == "kesh" and s["name_matches"] == 2
    # with a type too: both must hold
    li.tap("type", types=["jig", "slide", "slip jig"])
    assert li.scorer.extra == {2}
    assert {c["tune_id"] for c in step(li, 8000, SCORES)["top"]} <= {2}
    # cleared
    li.tap("name", name="")
    assert li.named is None and li.scorer.extra == set()
    assert "name" not in step(li, 12000, SCORES)


def test_a_name_that_matches_nothing_says_so():
    li = listener()
    li.tap("name", name="zzz")
    s = step(li, 4000, SCORES)
    assert s["name_matches"] == 0 and s["top"] == []
