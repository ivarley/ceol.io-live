"""The open-data contract (spec 062).

specs/api/open-data.yaml lists the public read endpoints anyone's scripts may depend
on. Like the native surface (tests/contract/test_native_surface.py), they change
additively only, and this file holds them to it:

1. Every documented path+method is a registered Flask rule, marked @public_api.
2. Live responses, fetched signed out against the seeded test DB, validate against
   the documented schemas. Schemas name the required keys and their types and leave
   extra keys open, so this catches a removed or retyped field: the only change the
   additive-only rule forbids.
3. The CSV forms keep their columns.

Adding an endpoint: add it to the YAML, then a row to CHECKED_GETS.
"""

import os
import re
import warnings

import pytest
import yaml
from jsonschema import Draft202012Validator

with warnings.catch_warnings():
    warnings.simplefilter("ignore", DeprecationWarning)
    from jsonschema import RefResolver

SPEC_PATH = os.path.join(
    os.path.dirname(__file__), "..", "..", "specs", "api", "open-data.yaml"
)

CHECKED_GETS = [
    ("/api/places", "/api/places"),
    ("/api/places/{slug}/tunes", "/api/places/austin/tunes"),
    ("/api/places/{slug}/tunes", "/api/places/texas/tunes?detail=sessions&type=reels"),
    ("/api/sessions/{session_path}/tunes", "/api/sessions/austin/mueller/tunes"),
    (
        "/api/sessions/{session_path}/tunes",
        "/api/sessions/austin/mueller/tunes?type=jig",
    ),
    ("/api/sessions/with-today-status", "/api/sessions/with-today-status?place=texas"),
]

CSV_HEADERS = {
    "/api/sessions/austin/mueller/tunes?format=csv": "tune_id,name,type,plays,nights,share,tunebook_count,last_played",
    "/api/places/texas/tunes?format=csv": "tune_id,name,type,score,sessions,nights,plays",
    "/api/places/texas/tunes?format=csv&detail=sessions": "tune_id,name,type,score,session,session_nights,session_share",
}


@pytest.fixture(scope="module")
def spec():
    with open(SPEC_PATH) as f:
        return yaml.safe_load(f)


def _rules():
    from app import app

    out = {}
    for rule in app.url_map.iter_rules():
        template = re.sub(r"<(?:[a-z_]+:)?([a-zA-Z_]+)>", r"{\1}", rule.rule)
        for m in rule.methods - {"HEAD", "OPTIONS"}:
            out.setdefault((template, m.lower()), []).append(rule.endpoint)
    return out


def test_every_documented_operation_is_served_and_public(spec):
    from app import app

    rules = _rules()
    problems = []
    for path, ops in spec["paths"].items():
        for method in ops:
            endpoints = rules.get((path, method))
            if not endpoints:
                problems.append(f"{method.upper()} {path}: not served")
                continue
            for endpoint in endpoints:
                if not getattr(app.view_functions[endpoint], "_public_api", False):
                    problems.append(
                        f"{method.upper()} {path}: {endpoint} is not @public_api"
                    )
    assert not problems, "\n  ".join(problems)


def test_operation_ids_are_unique(spec):
    ids = [op["operationId"] for ops in spec["paths"].values() for op in ops.values()]
    assert len(ids) == len(set(ids))


@pytest.mark.parametrize("template,url", CHECKED_GETS)
def test_get_response_validates(spec, client, template, url):
    resp = client.get(url)  # signed out: this is a public surface
    assert resp.status_code == 200, (url, resp.get_data(as_text=True)[:300])
    schema = spec["paths"][template]["get"]["responses"]["200"]["content"][
        "application/json"
    ]["schema"]
    validator = Draft202012Validator(schema, resolver=RefResolver.from_schema(spec))
    errors = sorted(validator.iter_errors(resp.get_json()), key=lambda e: list(e.path))
    assert not errors, f"{url}:\n" + "\n".join(
        f"  {list(e.path)}: {e.message}" for e in errors[:10]
    )


@pytest.mark.parametrize("url,header", CSV_HEADERS.items())
def test_csv_columns(client, url, header):
    resp = client.get(url)
    assert resp.status_code == 200
    assert resp.mimetype == "text/csv"
    assert resp.get_data(as_text=True).lstrip("﻿").splitlines()[0] == header


def test_errors_use_the_envelope(spec, client):
    schema = spec["components"]["schemas"]["Error"]
    for url, code in (
        ("/api/places/nowhere/tunes", "not_found"),
        ("/api/sessions/nowhere/at-all/tunes", "not_found"),
        ("/api/places/austin/tunes?type=bogus", "bad_type"),
    ):
        body = client.get(url).get_json()
        assert not list(Draft202012Validator(schema).iter_errors(body)), url
        assert body["code"] == code
