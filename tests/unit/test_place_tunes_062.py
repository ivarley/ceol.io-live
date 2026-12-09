"""The score behind what a place plays (spec 062 "Score"): pure arithmetic."""

import pytest

from services.place_tunes import normalize_type, rank


def _sessions(**nights):
    return {
        i: {"path": path, "logged_nights": n}
        for i, (path, n) in enumerate(nights.items(), start=1)
    }


TUNES = {
    1: {"name": "Cooley's", "type": "Reel"},
    2: {"name": "Kesh, The", "type": "Jig"},
}


def test_each_session_weighs_the_same():
    # A big session that plays Cooley's every night of 200, and two small ones that
    # play The Kesh every night of 10: the Kesh is commoner across the place.
    s = _sessions(big=200, small_a=10, small_b=10)
    rows = [
        {"session_id": 1, "tune_id": 1, "nights": 200, "plays": 400},
        {"session_id": 2, "tune_id": 2, "nights": 10, "plays": 10},
        {"session_id": 3, "tune_id": 2, "nights": 10, "plays": 10},
    ]
    out = rank(s, rows, TUNES)
    assert [t["tune_id"] for t in out] == [2, 1]
    assert out[0]["score"] == 2.0
    assert out[1]["score"] == 1.0
    assert out[1]["plays"] == 400  # raw counts still there


def test_a_session_under_the_threshold_counts_toward_sessions_not_score():
    s = _sessions(regular=10, oneoff=2)
    rows = [
        {"session_id": 1, "tune_id": 1, "nights": 5, "plays": 5},
        {"session_id": 2, "tune_id": 1, "nights": 2, "plays": 3},
    ]
    (t,) = rank(s, rows, TUNES, min_logged_nights=5)
    assert t["score"] == 0.5
    assert t["sessions"] == 2
    assert t["nights"] == 7
    assert t["plays"] == 8
    assert {b["path"]: b["share"] for b in t["by_session"]} == {
        "regular": 0.5,
        "oneoff": 1.0,
    }


def test_ties_break_on_sessions_then_name():
    s = _sessions(a=10, b=10, c=10)
    rows = [
        {"session_id": 1, "tune_id": 1, "nights": 10, "plays": 10},  # 1.0 at one
        {"session_id": 2, "tune_id": 2, "nights": 5, "plays": 5},  # 0.5 + 0.5
        {"session_id": 3, "tune_id": 2, "nights": 5, "plays": 5},
    ]
    out = rank(s, rows, TUNES)
    assert [t["tune_id"] for t in out] == [2, 1]


def test_rows_for_unknown_sessions_are_ignored():
    out = rank(
        _sessions(a=10),
        [{"session_id": 99, "tune_id": 1, "nights": 1, "plays": 1}],
        TUNES,
    )
    assert out == []


@pytest.mark.parametrize(
    "given,expected",
    [
        ("reel", "reel"),
        ("Reels", "reel"),
        ("slip-jig", "slip jig"),
        ("Slip Jigs", "slip jig"),
        ("three-two", "three-two"),
        ("", None),
        (None, None),
    ],
)
def test_type_filter_values(given, expected):
    assert normalize_type(given) == expected


def test_unknown_type_is_refused():
    with pytest.raises(ValueError):
        normalize_type("bogus")
