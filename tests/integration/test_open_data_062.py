"""The open read API (spec 062): what a session plays, what a place plays, places."""

import pytest

from places_helpers import committed  # noqa: F401 (fixture)

pytestmark = pytest.mark.integration

COOLEYS, BUCKS, BLARNEY = 1, 2, 5  # seed tunes: two reels and a jig


@pytest.fixture
def area(committed):
    """probemetro > probetown; a regular session in each, plus a one-off.

    downtown (metro): 5 logged nights; Cooley's on 4 (twice on one), Blarney on 1.
    the-hall (town):  5 logged nights; Bucks on 5, Cooley's on 1; a break row, a
                      deleted row and an unlinked row that must not count as tunes.
    oneoff (town):    1 logged night; Cooley's. Under the threshold.
    """
    m = committed.place("probemetro", "Probemetro")
    t = committed.place("probetown", "Probetown", parent=m)
    downtown = committed.session("probemetro/downtown", m)
    hall = committed.session("probetown/the-hall", t)
    oneoff = committed.session("probetown/oneoff", t)

    nights = [committed.instance(downtown, f"2026-01-0{d}") for d in range(1, 6)]
    for n in nights[:4]:
        committed.logged_tune(n, COOLEYS)
    committed.logged_tune(nights[0], COOLEYS)  # twice on one night
    committed.logged_tune(nights[4], BLARNEY)

    nights = [committed.instance(hall, f"2026-02-0{d}") for d in range(1, 6)]
    for n in nights:
        committed.logged_tune(n, BUCKS)
    committed.logged_tune(nights[0], COOLEYS)
    committed.cur.execute(
        """INSERT INTO session_instance_tune (session_instance_id, tune_id, order_position, record_type)
           VALUES (%s, %s, 'b0', 'break')""",
        (nights[1], BLARNEY),
    )
    committed.cur.execute(
        """INSERT INTO session_instance_tune (session_instance_id, tune_id, order_position, deleted)
           VALUES (%s, %s, 'c0', TRUE)""",
        (nights[2], BLARNEY),
    )
    committed.cur.execute(
        """INSERT INTO session_instance_tune (session_instance_id, name, order_position)
           VALUES (%s, 'Some Unknown Reel', 'd0')""",
        (nights[3],),
    )
    committed.conn.commit()

    committed.logged_tune(committed.instance(oneoff, "2026-03-01"), COOLEYS)

    for sid, tune in (
        (downtown, COOLEYS),
        (downtown, BLARNEY),
        (hall, BUCKS),
        (hall, COOLEYS),
    ):
        committed.cur.execute(
            "INSERT INTO session_tune (session_id, tune_id) VALUES (%s, %s)",
            (sid, tune),
        )
    committed.cur.execute(
        "UPDATE session_tune SET alias = 'Cooley''s Reel' WHERE session_id = %s AND tune_id = %s",
        (hall, COOLEYS),
    )
    committed.conn.commit()
    yield {"metro": m, "town": t, "downtown": downtown, "hall": hall}
    committed.cur.execute(
        "DELETE FROM session_tune WHERE session_id = ANY(%s)",
        ([downtown, hall, oneoff],),
    )
    committed.conn.commit()


def _by_id(tunes):
    return {t["tune_id"]: t for t in tunes}


class TestSessionTunes:
    def test_whole_repertoire_in_one_call(self, client, area):
        resp = client.get("/api/sessions/probetown/the-hall/tunes")
        assert resp.status_code == 200
        data = resp.get_json()
        assert data["session"]["path"] == "probetown/the-hall"
        assert data["session"]["place"]["slug"] == "probetown"
        assert data["logged_nights"] == 5
        tunes = _by_id(data["tunes"])
        assert set(tunes) == {BUCKS, COOLEYS}
        assert tunes[BUCKS]["nights"] == 5 and tunes[BUCKS]["share"] == 1.0
        assert tunes[COOLEYS]["name"] == "Cooley's Reel"  # the session's alias
        assert tunes[BUCKS]["last_played"] == "2026-02-05"
        assert data["tunes"][0]["tune_id"] == BUCKS  # most played first

    def test_plays_count_twice_on_one_night_nights_once(self, client, area):
        tunes = _by_id(
            client.get("/api/sessions/probemetro/downtown/tunes").get_json()["tunes"]
        )
        assert tunes[COOLEYS]["plays"] == 5
        assert tunes[COOLEYS]["nights"] == 4
        assert tunes[COOLEYS]["share"] == 0.8

    def test_plays_match_the_tunes_tab(self, client, area):
        """The open API's plays are the session page's play_count."""
        detail = client.get("/api/sessions/probemetro/downtown/detail").get_json()
        tab = {t["tune_id"]: t["play_count"] for t in detail["tunes"]}
        api = {
            t["tune_id"]: t["plays"]
            for t in client.get("/api/sessions/probemetro/downtown/tunes").get_json()[
                "tunes"
            ]
        }
        assert tab == api

    def test_type_filter(self, client, area):
        data = client.get(
            "/api/sessions/probemetro/downtown/tunes?type=jigs"
        ).get_json()
        assert [t["tune_id"] for t in data["tunes"]] == [BLARNEY]

    def test_bad_type_is_400(self, client, area):
        resp = client.get("/api/sessions/probemetro/downtown/tunes?type=bogus")
        assert resp.status_code == 400
        assert resp.get_json()["code"] == "bad_type"

    def test_csv(self, client, area):
        resp = client.get("/api/sessions/probetown/the-hall/tunes?format=csv")
        assert resp.status_code == 200
        assert resp.mimetype == "text/csv"
        assert (
            'filename="probetown-the-hall.csv"' in resp.headers["Content-Disposition"]
        )
        lines = resp.get_data(as_text=True).lstrip("﻿").splitlines()
        assert (
            lines[0]
            == "tune_id,name,type,plays,nights,share,tunebook_count,last_played"
        )
        assert len(lines) == 3

    def test_unknown_session_is_404(self, client):
        resp = client.get("/api/sessions/nowhere/at-all/tunes")
        assert resp.status_code == 404
        assert resp.get_json()["code"] == "not_found"

    def test_a_nights_tune_list_still_routes_to_its_own_handler(self, client, area):
        # /api/sessions/<path>/<date>/tunes is a different endpoint (login required).
        resp = client.get("/api/sessions/probetown/the-hall/2026-02-01/tunes")
        assert resp.status_code == 401

    def test_cacheable_and_cookieless(self, client, area):
        resp = client.get("/api/sessions/probetown/the-hall/tunes")
        assert resp.headers["Cache-Control"] == "public, max-age=300"
        assert "Set-Cookie" not in resp.headers


class TestPlaceTunes:
    def test_the_metro_rolls_up_its_town(self, client, area):
        data = client.get("/api/places/probemetro/tunes").get_json()
        assert data["min_logged_nights"] == 5
        sessions = {s["path"]: s for s in data["sessions"]}
        assert set(sessions) == {
            "probemetro/downtown",
            "probetown/the-hall",
            "probetown/oneoff",
        }
        assert sessions["probetown/oneoff"]["scored"] is False
        assert data["place"]["children"] == [
            {"slug": "probetown", "name": "Probetown", "kind": "place"}
        ]

        tunes = _by_id(data["tunes"])
        # Cooley's: 4/5 at downtown + 1/5 at the hall; the one-off doesn't score.
        assert tunes[COOLEYS]["score"] == 1.0
        assert tunes[COOLEYS]["sessions"] == 3
        assert tunes[COOLEYS]["nights"] == 6
        assert tunes[COOLEYS]["plays"] == 7
        assert tunes[BUCKS]["score"] == 1.0
        # Break and deleted rows don't count: Blarney is downtown's one night only.
        assert tunes[BLARNEY]["nights"] == 1
        assert "by_session" not in tunes[COOLEYS]
        # Equal scores: more sessions first.
        assert [t["tune_id"] for t in data["tunes"]][:2] == [COOLEYS, BUCKS]

    def test_the_town_is_only_its_own(self, client, area):
        data = client.get("/api/places/probetown/tunes").get_json()
        assert {s["path"] for s in data["sessions"]} == {
            "probetown/the-hall",
            "probetown/oneoff",
        }

    def test_detail_sessions(self, client, area):
        data = client.get("/api/places/probemetro/tunes?detail=sessions").get_json()
        by = {b["path"]: b for b in _by_id(data["tunes"])[COOLEYS]["by_session"]}
        assert by["probemetro/downtown"] == {
            "path": "probemetro/downtown",
            "nights": 4,
            "share": 0.8,
        }
        assert by["probetown/oneoff"]["share"] == 1.0

    def test_type_and_limit(self, client, area):
        data = client.get("/api/places/probemetro/tunes?type=reel&limit=1").get_json()
        assert len(data["tunes"]) == 1
        assert data["total_tunes"] == 2
        assert data["tunes"][0]["type"].lower() == "reel"

    def test_csv_long_form(self, client, area):
        resp = client.get(
            "/api/places/probemetro/tunes?format=csv&detail=sessions&type=reel"
        )
        lines = resp.get_data(as_text=True).lstrip("﻿").splitlines()
        assert (
            lines[0] == "tune_id,name,type,score,session,session_nights,session_share"
        )
        assert len(lines) == 1 + 3 + 1  # Cooley's at three sessions, Bucks at one

    def test_festival_and_unknown_are_404(self, client, committed):
        committed.place("probefest", "Probe Fest", kind="festival")
        assert client.get("/api/places/probefest/tunes").status_code == 404
        assert client.get("/api/places/nowhere/tunes").status_code == 404


def test_places_lists_everything(client, area):
    data = client.get("/api/places").get_json()
    rows = {p["slug"]: p for p in data["places"]}
    assert rows["probetown"]["parent"] == {"slug": "probemetro", "name": "Probemetro"}
    assert rows["probetown"]["sessions"] == 2
    assert rows["probemetro"]["children"] == 1
