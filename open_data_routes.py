"""The open read API (spec 062): what a session plays, what a place plays, and the
places. Public, no personal data, and additive-only: specs/api/open-data.yaml
describes every field and tests/contract/test_open_data.py holds them to it. A new
field is fine; renaming or removing one breaks other people's scripts.

Every endpoint answers JSON, or CSV with ?format=csv. Responses are cacheable for
five minutes: they are aggregates, and a little staleness costs nothing.
"""

# i18n-converted
import csv
import io
import re

from flask import Response, jsonify, request
from flask_babel import gettext as _

from api_auth import api_error, public_api
from database import get_db_connection

CACHE_SECONDS = 300
MAX_LIMIT = 1000
DEFAULT_LIMIT = 200


def _cached(resp):
    resp.headers["Cache-Control"] = f"public, max-age={CACHE_SECONDS}"
    resp.headers["Access-Control-Allow-Origin"] = "*"
    return resp


def _wants_csv():
    return (request.args.get("format") or "").strip().lower() == "csv"


def _csv(columns, rows, stem):
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\r\n")
    writer.writerow(columns)
    for row in rows:
        writer.writerow(["" if row.get(c) is None else row.get(c) for c in columns])
    resp = Response(
        "﻿" + buf.getvalue(),  # a BOM so spreadsheets read the accents
        mimetype="text/csv",
        headers={"Content-Disposition": f'attachment; filename="{stem}.csv"'},
    )
    resp.charset = "utf-8"
    return _cached(resp)


def _stem(text):
    return re.sub(r"[^a-z0-9]+", "-", (text or "").lower()).strip("-") or "ceol"


def _tune_type():
    """The ?type= filter, normalized; raises ValueError for an unknown type."""
    from services.place_tunes import normalize_type

    return normalize_type(request.args.get("type"))


def _bad_type():
    from services.place_tunes import TUNE_TYPES

    # The type names are the values the API accepts, so they stay as they are.
    return api_error(
        _("Unknown tune type. Use one of: %(types)s", types=", ".join(TUNE_TYPES)),
        400,
        code="bad_type",
    )


SESSION_CSV = [
    "tune_id",
    "name",
    "type",
    "plays",
    "nights",
    "share",
    "tunebook_count",
    "last_played",
]


@public_api  # spec 062: the open read API; a session's tunes are public on its page
def get_session_tunes_open(session_path):
    """GET /api/sessions/<path>/tunes — a session's whole repertoire in one call."""
    from places import resolve_session_path
    from serializers import build_session_tunes_payload

    try:
        tune_type = _tune_type()
    except ValueError:
        return _bad_type()

    conn = get_db_connection()
    try:
        cur = conn.cursor()
        hit = resolve_session_path(cur, session_path)
        if not hit or hit.get("kind") != "session":
            return api_error(_("Session not found"), 404, code="not_found")
        payload = build_session_tunes_payload(conn, hit["session_id"], tune_type)
    finally:
        conn.close()

    if _wants_csv():
        return _csv(SESSION_CSV, payload["tunes"], _stem(payload["session"]["path"]))
    return _cached(jsonify(payload))


PLACE_CSV = ["tune_id", "name", "type", "score", "sessions", "nights", "plays"]
PLACE_CSV_LONG = [
    "tune_id",
    "name",
    "type",
    "score",
    "session",
    "session_nights",
    "session_share",
]


@public_api  # spec 062: the open read API; aggregates only, no people
def get_place_tunes(slug):
    """GET /api/places/<slug>/tunes — what a place and everything under it plays."""
    import places
    from serializers import GEOGRAPHY_KINDS, build_place_tunes_payload

    try:
        tune_type = _tune_type()
    except ValueError:
        return _bad_type()
    try:
        limit = int(request.args.get("limit", DEFAULT_LIMIT))
    except (TypeError, ValueError):
        limit = DEFAULT_LIMIT
    limit = min(max(limit, 1), MAX_LIMIT)
    detail = (request.args.get("detail") or "").strip().lower() == "sessions"

    conn = get_db_connection()
    try:
        place = places.get_place_by_slug(conn.cursor(), slug)
        if place is None or place["kind"] not in GEOGRAPHY_KINDS:
            return api_error(_("No such place"), 404, code="not_found")
        payload = build_place_tunes_payload(
            conn, place, tune_type, limit=limit, detail_sessions=detail
        )
    finally:
        conn.close()

    if _wants_csv():
        stem = f"{_stem(slug)}-tunes"
        if not detail:
            return _csv(PLACE_CSV, payload["tunes"], stem)
        rows = [
            {
                "tune_id": t["tune_id"],
                "name": t["name"],
                "type": t["type"],
                "score": t["score"],
                "session": b["path"],
                "session_nights": b["nights"],
                "session_share": b["share"],
            }
            for t in payload["tunes"]
            for b in t["by_session"]
        ]
        return _csv(PLACE_CSV_LONG, rows, stem)
    return _cached(jsonify(payload))


@public_api  # spec 062: the open read API; the places are public on their pages
def get_places_open():
    """GET /api/places — every place: towns, metros, regions and festivals."""
    from serializers import build_places_payload

    conn = get_db_connection()
    try:
        return _cached(jsonify(build_places_payload(conn)))
    finally:
        conn.close()


@public_api  # spec 062: the open API's own description
def get_open_data_spec():
    """GET /api/open-data.yaml — specs/api/open-data.yaml, as /help/data links it."""
    import os

    path = os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "specs", "api", "open-data.yaml"
    )
    with open(path, encoding="utf-8") as f:
        return _cached(Response(f.read(), mimetype="application/yaml"))
