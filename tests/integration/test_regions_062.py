"""Regions (spec 062 "Regions"): a state or other area is a place of kind 'region',
the parent of its top-level towns and metros, never a path prefix."""

import pytest

import places
from places_helpers import committed, logged_in  # noqa: F401 (fixture)

pytestmark = pytest.mark.integration


def _place(committed, slug):
    return places.get_place_by_slug(committed.cur, slug)


def test_a_new_town_lands_under_its_region(committed):
    town, created = places.resolve_town(committed.cur, "Probeville", "TX", "USA")
    committed.conn.commit()
    assert created
    parent = places.get_place(committed.cur, town["parent_place_id"])
    assert (parent["slug"], parent["kind"]) == ("texas", "region")


def test_a_new_area_makes_its_region(committed):
    town, _ = places.resolve_town(committed.cur, "Probeburg", "Probeshire", "Probeland")
    committed.conn.commit()
    region = places.get_place(committed.cur, town["parent_place_id"])
    assert region["kind"] == "region"
    assert (region["name"], region["area"], region["country"]) == (
        "Probeshire",
        "Probeshire",
        "Probeland",
    )


def test_no_area_stays_top_level(committed):
    town, _ = places.resolve_town(committed.cur, "Probehamlet", None, "Probeland")
    committed.conn.commit()
    assert town["parent_place_id"] is None


def test_region_slug_takes_the_country_on_a_clash(committed):
    committed.place("probestate", "Probestate")  # a town holds the bare slug
    region = places.region_for(committed.cur, "Probestate", "United States")
    committed.conn.commit()
    assert region["slug"] == "probestate-united-states"


def test_a_region_is_never_a_path_prefix(committed):
    austin = _place(committed, "austin")
    assert places.path_prefixes(committed.cur, austin["place_id"]) == ["austin"]
    assert austin["parent_place_id"] == _place(committed, "texas")["place_id"]


def test_a_town_under_a_metro_is_left_alone(committed):
    texas = _place(committed, "texas")["place_id"]
    metro = committed.place("probemetro", "Probemetro", parent=texas)
    town = committed.place("probetown", "Probetown", parent=metro)
    after = places.attach_region(committed.cur, places.get_place(committed.cur, town))
    assert after["parent_place_id"] == metro


def test_changing_the_area_moves_the_region(committed):
    texas = _place(committed, "texas")["place_id"]
    town_id = committed.place("probetown", "Probetown", parent=texas)
    town = places.get_place(committed.cur, town_id)
    assert (
        places.update_place(
            committed.cur, town, "Probetown", "OK", "United States", None
        )
        is None
    )
    committed.conn.commit()
    parent = places.get_place(
        committed.cur, places.get_place(committed.cur, town_id)["parent_place_id"]
    )
    assert (parent["slug"], parent["kind"]) == ("oklahoma", "region")


class TestParents:
    def test_a_festival_cannot_sit_under_a_region(self, committed):
        fest = places.get_place(
            committed.cur,
            committed.place("probefest", "Probe Fest", kind="festival", parent=1),
        )
        error = places.check_parent(
            committed.cur, fest, _place(committed, "texas")["place_id"]
        )
        assert error

    def test_a_region_cannot_sit_under_a_town(self, committed):
        texas = _place(committed, "texas")
        assert places.check_parent(
            committed.cur, texas, _place(committed, "austin")["place_id"]
        )

    def test_a_town_may_sit_under_a_region(self, committed):
        assert (
            places.check_parent(
                committed.cur, None, _place(committed, "texas")["place_id"]
            )
            is None
        )


class TestPages:
    def test_the_region_page(self, client):
        resp = client.get("/sessions/texas")
        assert resp.status_code == 200
        assert "<title>Sessions in Texas</title>" in resp.get_data(as_text=True)

    def test_the_directory_scoped_to_a_region(self, client):
        data = client.get("/api/sessions/with-today-status?place=texas").get_json()
        austin = client.get("/api/sessions/with-today-status?place=austin").get_json()
        texas_paths = {s["path"] for s in data["sessions"]}
        assert austin["sessions"]
        assert {s["path"] for s in austin["sessions"]} <= texas_paths
        assert "boston/" not in " ".join(texas_paths)
        assert {"slug": "austin", "name": "Austin"} in data["place"]["children"]

    def test_a_towns_parent_is_its_region(self, client):
        data = client.get("/api/sessions/with-today-status?place=austin").get_json()
        assert data["place"]["parent"] == {"slug": "texas", "name": "Texas"}

    def test_the_region_rolls_up_its_tunes(self, client):
        texas = client.get("/api/places/texas/tunes").get_json()
        austin = client.get("/api/places/austin/tunes").get_json()
        texas_sessions = {s["path"] for s in texas["sessions"]}
        assert {s["path"] for s in austin["sessions"]} <= texas_sessions
        assert texas["place"]["kind"] == "region"
        assert {"slug": "austin", "name": "Austin", "kind": "place"} in texas["place"][
            "children"
        ]


def test_the_admin_create_attaches_the_region(client, committed):
    with logged_in(client):
        resp = client.post(
            "/api/admin/places",
            json={"name": "Probeplex", "area": "Texas", "country": "United States"},
        )
    assert resp.status_code == 201
    made = _place(committed, "probeplex")
    assert made["parent_place_id"] == _place(committed, "texas")["place_id"]
