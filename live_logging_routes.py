"""
Live logging — the referee (sync Flask side) for spec 024.

Phase 1: the full op vocabulary (§C) over one generic, idempotent op endpoint.
The referee is server-authoritative (§A2): a client POSTs an intent-op carrying a
client-generated `op_id` (UUID) and a relational anchor; the server computes the
authoritative `order_position`, mutates the canonical `session_instance_tune` (or
instance metadata), appends the `session_event` feed row, and `pg_notify`s the
per-instance channel — all in ONE transaction. The async streaming service
re-reads the event and fans it out over SSE (§B / §A4).

Ops (this build):
  Tune/set:  add_tune, remove_tune (soft tombstone), change_tune (relink/rename/
             unlink/key/setting), set_confidence, set_break (insert/remove),
             attribute_set_starter
  Metadata:  edit_notes, set_date, set_name, mark_complete, mark_incomplete, set_cancelled

Idempotency (§C): every op carries `op_id`; a retried POST whose ack was lost
dedupes to the same `session_event` row (UNIQUE on op_id) and returns the cached
ack. Conflicts surface as a "rejected + reason" ack the affected client renders
itself (§E) — no per-recipient channel.

Still ahead (Phase 1 tail / later): attendance ops (they have active-session side
effects), server-generated corroborate/merge detection (§H30), presence (§F).
"""

# i18n-converted
import base64
import datetime
import json
import re
import uuid
from urllib.parse import quote

import psycopg2
import requests
from flask import request, jsonify
from flask_babel import gettext as _
from flask_login import current_user

from database import (
    get_db_connection,
    get_current_user_id,
    save_to_history,
    key_echoes_setting,
    find_matching_tune,
    normalize_override_name,
    normalize_quotes,
    normalize_quotes_sql,
    check_in_person as db_check_in_person,
    remove_person_attendance as db_remove_person_attendance,
    create_person_with_instruments as db_create_person_with_instruments,
    extract_abc_incipit,
    ABC_MATCH_SQL,
    abc_search_terms,
)
from auth import create_session
from api_routes import (
    api_login_required,
    segment_records_into_sets,
    render_abc_to_png,
    bytea_to_base64,
    match_tune_core,
    _fetch_thesession_tune,
    TuneImportError,
    default_setting_id,
)
from rate_limit import rate_limited
from api_auth import public_api
from fractional_indexing import generate_append_position, generate_position_between
from tune_names import display_names, name_key


# One global LISTEN/NOTIFY channel for the whole feed (spec 024 §A4). The payload
# is "<instance_id>:<event_id>"; the streaming service filters by instance. A single
# channel means the streaming service holds ONE listener connection total, instead of
# one per SSE client (which would cap concurrent clients at the DB pool size).
LIVE_EVENT_CHANNEL = "live_session_events"

# Size of the local vocabulary shipped in the bootstrap for the §024 offline / fast-match
# index (resolved client-side with NO network in the hot path). Two tiers:
#   N = the most-played tunes of THIS session (the names most likely to be typed)
#   M = globally-popular tunes (by tunebook count) NOT already in the session tier, so a
#       well-known tune the session hasn't played yet still resolves/links (incl. offline)
# Tune these as we learn the real byte / bootstrap-latency cost; the vocabulary rides the
# (blocking) bootstrap today, so very large N would argue for a deferred background fetch.
LOCAL_VOCAB_SESSION_LIMIT = 200  # N
LOCAL_VOCAB_GLOBAL_LIMIT = 25  # M


class OpRejected(Exception):
    """A processed-but-rejected op (§E): no-op, with a machine reason for the actor."""

    def __init__(self, reason, message=None):
        super().__init__(message or reason)
        self.reason = reason
        self.message = message or reason


# --- Serialization --------------------------------------------------------

# Column order for the record SELECTs below; one place to keep them in sync.
# Aliased to `sit` because every SELECT LEFT JOINs `tune t` to surface tune_type
# (the catalog type drives the per-set "Reels/Jigs/Mixed" label in the UI).
_RECORD_COLS = (
    "sit.session_instance_tune_id, sit.tune_id, sit.name, sit.order_position, sit.record_type, "
    "sit.source, sit.confidence, sit.deleted, sit.started_by_person_id, sit.key_override, "
    "sit.setting_override, t.tune_type, sit.inserted_timestamp, cp.first_name, "
    "sp.first_name, sp.last_name, cp.person_id, slc.color, st.alias, t.name, cp.last_name, "
    "sit.confidence_model"
)
# LEFT JOIN tune (type/name), the creating user -> person (who logged it, for the per-set
# "Logged by X · time" tray AND the per-row logger color tint), the started-by person
# (the set starter; §19/§F), that logger's persisted per-session color (so a row carries
# its logger's color even when they're not currently present; §F), and the session_tune
# alias — so the display name falls back COALESCE(sit.name, st.alias, t.name) like the
# legacy editor (older rows store only tune_id, with sit.name NULL).
_RECORD_FROM = (
    "FROM session_instance_tune sit "
    "LEFT JOIN tune t ON t.tune_id = sit.tune_id "
    "LEFT JOIN user_account cu ON cu.user_id = sit.created_by_user_id "
    "LEFT JOIN person cp ON cp.person_id = cu.person_id "
    "LEFT JOIN person sp ON sp.person_id = sit.started_by_person_id "
    "LEFT JOIN session_instance si ON si.session_instance_id = sit.session_instance_id "
    "LEFT JOIN session_logger_color slc ON slc.session_id = si.session_id AND slc.person_id = cp.person_id "
    "LEFT JOIN session_tune st ON st.session_id = si.session_id AND st.tune_id = sit.tune_id"
)


def _display_name(first, last):
    if not first:
        return None
    return f"{first} {last[0]}" if last else first


def _record_to_dict(row):
    return {
        "session_instance_tune_id": row[0],
        "tune_id": row[1],
        # Display name: per-record override, else session alias, else catalog name
        # (older rows store only tune_id with sit.name NULL — matches the legacy editor).
        "name": row[2] or row[18] or row[19],
        "order_position": row[3],
        "record_type": row[4],
        "source": row[5],
        "confidence": row[6],
        # which calibration model made `confidence` (schema 060); None when a person set it
        "confidence_model": row[21],
        "deleted": row[7],
        "started_by_person_id": row[8],
        "key_override": row[9],
        "setting_override": row[10],
        "tune_type": row[11],
        # ISO string (not a datetime) so the event payload is json.dumps-able and
        # the client can new Date() it.
        "logged_at": row[12].isoformat() if row[12] else None,
        "logged_by": _display_name(row[13], row[20]),
        "started_by_name": _display_name(row[14], row[15]),
        "logged_by_person_id": row[16],
        # Persisted palette index of the logger's per-session color (NULL if they have
        # no color yet, e.g. logged via the legacy UI); the client maps index -> color
        # for the subtle per-row attribution tint.
        "logged_by_color": row[17],
    }


# Every people-bearing key on a record dict. A signed-out viewer sees the tune log and
# nothing about who was there or who logged it — the same bar the public session-instance
# page has always held. Scrubbed in ONE place (here) and applied at both exits: the
# bootstrap below, and the SSE fan-out for anonymous connections (streaming/service.py).
_PEOPLE_KEYS = (
    "started_by_person_id",
    "started_by_name",
    "logged_by",
    "logged_by_person_id",
    "logged_by_color",
)


def strip_people(record):
    """A copy of `record` with every people field dropped (see _PEOPLE_KEYS)."""
    return {k: v for k, v in record.items() if k not in _PEOPLE_KEYS}


def _load_record(cur, session_instance_id, record_id):
    cur.execute(
        f"""
        SELECT {_RECORD_COLS} {_RECORD_FROM}
        WHERE sit.session_instance_tune_id = %s AND sit.session_instance_id = %s
        """,
        (record_id, session_instance_id),
    )
    return cur.fetchone()


def _reselect(cur, record_id):
    cur.execute(
        f"SELECT {_RECORD_COLS} {_RECORD_FROM} WHERE sit.session_instance_tune_id = %s",
        (record_id,),
    )
    return _record_to_dict(cur.fetchone())


def _instance_exists(cur, session_instance_id):
    cur.execute(
        "SELECT 1 FROM session_instance WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    return cur.fetchone() is not None


def _session_id_of(cur, session_instance_id):
    cur.execute(
        "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    row = cur.fetchone()
    return row[0] if row else None


def emit_change_tune(cur, session_instance_id, record_id, user_id):
    """Append a `change_tune` feed event for a record + NOTIFY, so connected SSE
    clients update in real time. Use this when a session_instance_tune row is edited
    OUTSIDE the op endpoint (e.g. the shared tune-detail modal's REST save) so the
    live screen still stays in sync. Must run inside the editing transaction (so the
    event and the row change commit atomically). No-op if the record vanished.
    Returns the event_id, or None.
    """
    record = _reselect(cur, record_id)
    if not record:
        return None
    payload = {
        "record": record,
        "actor": {
            "person_id": getattr(current_user, "person_id", None),
            "name": _display_name(
                getattr(current_user, "first_name", None),
                getattr(current_user, "last_name", None),
            )
            or "",
        },
    }
    cur.execute(
        """
        INSERT INTO session_event (session_instance_id, op_type, payload, op_id, created_by_user_id)
        VALUES (%s, 'change_tune', %s, NULL, %s) RETURNING event_id
        """,
        (session_instance_id, json.dumps(payload), user_id),
    )
    event_id = cur.fetchone()[0]
    cur.execute(
        "SELECT pg_notify(%s, %s)",
        (LIVE_EVENT_CHANNEL, f"{session_instance_id}:{event_id}"),
    )
    return event_id


# --- Positioning (relational anchor -> authoritative order_position, §C) ---


def _position_for(cur, session_instance_id, after_record_id, before_record_id=None):
    """Authoritative order_position from a relational anchor (§C):
      - before_record_id: insert just before that record (enables insert-at-start);
      - else after_record_id: insert just after it;
      - else append to the end.
    A vanished anchor degrades to append rather than dropping the op silently.

    Only LIVE rows bound the gap. A tombstone keeps its key so restore can put it
    back where it was, but it must not act as a neighbour: with tombstones counted,
    removing the last tune and logging on bisected every later key toward the dead
    row instead of appending -- the segmenter's mark/delete/mark rhythm did exactly
    that and ran a key into the column's 32-character limit (Sept 2026). The price
    is that a new key may equal a tombstone's; restore_tunes re-keys on collision.
    """
    if before_record_id is not None:
        cur.execute(
            "SELECT order_position FROM session_instance_tune WHERE session_instance_tune_id = %s AND session_instance_id = %s",
            (before_record_id, session_instance_id),
        )
        row = cur.fetchone()
        if row:
            before_position = row[0]
            cur.execute(
                "SELECT MAX(order_position) FROM session_instance_tune "
                "WHERE session_instance_id = %s AND deleted = FALSE AND order_position < %s",
                (session_instance_id, before_position),
            )
            pred = cur.fetchone()[0]  # None if before_record is the very first
            return generate_position_between(pred, before_position)
        # before-anchor vanished -> fall through to after/append

    after_position = None
    if after_record_id is not None:
        cur.execute(
            "SELECT order_position FROM session_instance_tune WHERE session_instance_tune_id = %s AND session_instance_id = %s",
            (after_record_id, session_instance_id),
        )
        row = cur.fetchone()
        after_position = row[0] if row else None

    if after_position is None:
        cur.execute(
            "SELECT MAX(order_position) FROM session_instance_tune WHERE session_instance_id = %s AND deleted = FALSE",
            (session_instance_id,),
        )
        return generate_append_position(cur.fetchone()[0])

    cur.execute(
        "SELECT MIN(order_position) FROM session_instance_tune "
        "WHERE session_instance_id = %s AND deleted = FALSE AND order_position > %s",
        (session_instance_id, after_position),
    )
    return generate_position_between(after_position, cur.fetchone()[0])


# --- Op handlers: (cur, session_instance_id, data, user_id) -> payload dict --
# Each performs the mutation and returns the payload stored in session_event AND
# returned to the caller. Raise OpRejected for a deterministic no-op rejection.


def _require_live_record(cur, session_instance_id, record_id, *, allow_break=False):
    rec = _load_record(cur, session_instance_id, record_id)
    if rec is None:
        raise OpRejected("not_found", _("That record no longer exists."))
    if rec[7]:  # deleted -> removal beats a concurrent edit (§E2)
        raise OpRejected("target_deleted", _("That tune was removed by someone else."))
    if rec[4] == "break" and not allow_break:
        raise OpRejected("wrong_record_type", _("That record is a set break."))
    return rec


# A record is in the "open set" if it sits after the last break (or there is no
# break). One place to express it; the per-instance break subquery is appended.
_OPEN_SET = """order_position > COALESCE(
    (SELECT MAX(order_position) FROM session_instance_tune
     WHERE session_instance_id = %s AND record_type = 'break'), '')"""


def _find_corroboration_target(cur, session_instance_id, tune_id, name):
    """The same tune already live in the *open set* (after the last break).

    The realistic concurrency case (§H30): two loggers both append the same tune
    at once; the second collapses into the first (credit the earliest row). Identity
    is the resolved `tune_id` when linked; otherwise — when tune-matching fully
    failed — an identical normalized raw name among the *also-unlinked* rows. Scoped
    to appends; mid-set anchored inserts are not merged.
    """
    if tune_id is not None:
        cur.execute(
            f"""
            SELECT session_instance_tune_id, created_by_user_id
            FROM session_instance_tune
            WHERE session_instance_id = %s AND record_type = 'tune'
              AND deleted = FALSE AND tune_id = %s AND {_OPEN_SET}
            ORDER BY order_position LIMIT 1
            """,
            (session_instance_id, tune_id, session_instance_id),
        )
    elif name:
        cur.execute(
            f"""
            SELECT session_instance_tune_id, created_by_user_id
            FROM session_instance_tune
            WHERE session_instance_id = %s AND record_type = 'tune'
              AND deleted = FALSE AND tune_id IS NULL
              AND LOWER(unaccent(name)) = LOWER(unaccent(%s)) AND {_OPEN_SET}
            ORDER BY order_position LIMIT 1
            """,
            (session_instance_id, name, session_instance_id),
        )
    else:
        return None
    return cur.fetchone()


# A change that waited on a device (no signal, a locked phone) arrives late, carrying
# its age (`age_ms`: how long ago it was made, by the device's own clock difference, so
# a wrong clock doesn't matter). Past LATE_AFTER_MS it is placed by when it was made,
# not by what the log looks like when it arrives.
LATE_AFTER_MS = 30_000
# A late add is the same play as a row of that tune logged within this long of it.
LATE_SAME_PLAY_SECONDS = 300
_MAX_AGE_MS = 7 * 24 * 3600 * 1000


def _late_age_ms(data):
    """The op's age in ms when it is late (over LATE_AFTER_MS), else None."""
    try:
        age = int(data.get("age_ms"))
    except (TypeError, ValueError):
        return None
    if age <= LATE_AFTER_MS:
        return None
    return min(age, _MAX_AGE_MS)


def _find_late_target(cur, session_instance_id, tune_id, name, age_ms):
    """The same tune logged around the time a late add was made, in any set.

    Two loggers at one session, one of them cut off: its queued adds arrive after the
    other has moved on to later sets, so the open-set check sees nothing to merge with
    and whole sets were logged twice. A row's time is when it was heard
    (`logged_timestamp`, set for a late add) or else when it arrived."""
    made = "((NOW() AT TIME ZONE 'UTC') - make_interval(secs => %s))"
    # (the same clock expression inserted_timestamp is written with)
    when = "COALESCE(logged_timestamp, inserted_timestamp)"
    if tune_id is not None:
        match, value = "tune_id = %s", tune_id
    elif name:
        match, value = (
            "tune_id IS NULL AND LOWER(unaccent(name)) = LOWER(unaccent(%s))",
            name,
        )
    else:
        return None
    secs = age_ms / 1000.0
    cur.execute(
        f"""
        SELECT session_instance_tune_id, created_by_user_id
        FROM session_instance_tune
        WHERE session_instance_id = %s AND record_type = 'tune'
          AND deleted = FALSE AND {match}
          AND ABS(EXTRACT(EPOCH FROM ({when} - {made}))) <= %s
        ORDER BY ABS(EXTRACT(EPOCH FROM ({when} - {made}))) LIMIT 1
        """,
        (session_instance_id, value, secs, LATE_SAME_PLAY_SECONDS, secs),
    )
    return cur.fetchone()


def _late_break_is_stale(cur, session_instance_id, user_id):
    """A late "end the set" ends the set its sender was logging. If the log's last row
    is not a tune that user logged (or also logged), the log has moved on: someone
    else ended that set already, and a break at the end would cut theirs short."""
    cur.execute(
        """
        SELECT sit.record_type,
               sit.created_by_user_id = %s
               OR EXISTS (SELECT 1 FROM corroboration c
                          WHERE c.record_id = sit.session_instance_tune_id AND c.user_id = %s)
        FROM session_instance_tune sit
        WHERE sit.session_instance_id = %s AND sit.deleted = FALSE
        ORDER BY sit.order_position DESC LIMIT 1
        """,
        (user_id, user_id, session_instance_id),
    )
    row = cur.fetchone()
    return row is None or row[0] != "tune" or not row[1]


def _corroborate(cur, session_instance_id, target_id, data, user_id):
    """Record a corroboration on an existing record + bump its confidence (§H30).

    Emits a server-generated `corroborate` event (op_type override) carrying the
    updated record, instead of inserting a duplicate tune row."""
    source = data.get("source") or "human"
    cur.execute(
        """
        INSERT INTO corroboration (record_id, user_id, source, confidence, client_asserted_ts)
        VALUES (%s, %s, %s, %s, (NOW() AT TIME ZONE 'UTC'))
        ON CONFLICT (record_id, user_id)
        DO UPDATE SET source = EXCLUDED.source, confidence = EXCLUDED.confidence,
                      client_asserted_ts = EXCLUDED.client_asserted_ts
        """,
        (target_id, user_id, source, data.get("confidence")),
    )
    cur.execute(
        "SELECT COUNT(DISTINCT user_id) FROM corroboration WHERE record_id = %s",
        (target_id,),
    )
    distinct_corroborators = cur.fetchone()[0]
    # A person adding the same tune = human-verified. A machine's add (a second phone's
    # meter logging what it heard) is not a person's check: a provisional row
    # (confidence under 100) stays provisional until someone confirms it.
    if source == "human":
        save_to_history(
            cur, "session_instance_tune", "UPDATE", target_id, user_id=user_id
        )
        cur.execute(
            "UPDATE session_instance_tune SET confidence = 100, confidence_model = NULL, last_modified_user_id = %s "
            "WHERE session_instance_tune_id = %s",
            (user_id, target_id),
        )
    return {
        "_op_type": "corroborate",
        "record": _reselect(cur, target_id),
        "corroborated_by_user_id": user_id,
        "corroborators": distinct_corroborators,
    }


def _enroll_session_tune(cur, session_id, tune_id, user_id):
    """Enroll a linked tune into the session's repertoire (idempotent), mirroring the old
    logger's save path (api_routes.py:7405). No-op for unlinked/break rows and merged tunes.
    The row always carries a setting_id — the tune's default when nothing was chosen
    (spec 032) — so the setting in use is visible/linkable everywhere."""
    if not tune_id:
        return
    # Skip merged/redirect tunes (old logger refuses to add these): only canonical tunes.
    cur.execute("SELECT redirect_to_tune_id FROM tune WHERE tune_id = %s", (tune_id,))
    row = cur.fetchone()
    if not row or row[0] is not None:
        return
    cur.execute(
        """INSERT INTO session_tune (session_id, tune_id, setting_id, created_by_user_id)
           VALUES (%s, %s, %s, %s)
           ON CONFLICT (session_id, tune_id) DO NOTHING""",
        (session_id, tune_id, default_setting_id(cur, tune_id), user_id),
    )
    if cur.rowcount > 0:
        save_to_history(
            cur, "session_tune", "INSERT", (session_id, tune_id), user_id=user_id
        )


def _unenroll_session_tune(cur, session_id, tune_id, user_id):
    """Inverse of _enroll_session_tune: drop a repertoire row that only existed
    because of a play that has now been deleted (spec 045).

    Logging a tune enrolls it; without this, searching a tune, adding it and
    deleting it again left a permanent orphan in the session's tune list. The
    row goes ONLY when all of these hold:

      * no live (non-tombstoned) play of this tune remains at this session --
        including other instances, so deleting one night's play doesn't drop a
        tune the session plays regularly;
      * `manually_added` is FALSE -- someone adding the tune to the repertoire on
        purpose (the add-tune pane, an admin copy, a session-scoped key/setting)
        is protected forever, even if a play of it is logged and deleted later;
      * the row carries no session-scoped curation (alias, key, or
        session_tune_alias rows) -- belt and braces for anything that set those
        without flipping the flag.

    A restore/undo re-enrolls via _enroll_session_tune, so the round trip is
    lossless for the bare rows this touches.
    """
    if not tune_id:
        return False
    cur.execute(
        """
        SELECT st.manually_added
        FROM session_tune st
        WHERE st.session_id = %s AND st.tune_id = %s
          AND st.alias IS NULL AND st.key IS NULL
          AND NOT st.manually_added
          AND NOT EXISTS (
                SELECT 1 FROM session_tune_alias sta
                WHERE sta.session_id = st.session_id AND sta.tune_id = st.tune_id)
          AND NOT EXISTS (
                SELECT 1 FROM session_instance_tune sit
                JOIN session_instance si
                  ON si.session_instance_id = sit.session_instance_id
                WHERE si.session_id = st.session_id
                  AND sit.tune_id = st.tune_id
                  AND sit.deleted = FALSE)
        """,
        (session_id, tune_id),
    )
    if cur.fetchone() is None:
        return False
    save_to_history(
        cur, "session_tune", "DELETE", (session_id, tune_id), user_id=user_id
    )
    cur.execute(
        "DELETE FROM session_tune WHERE session_id = %s AND tune_id = %s",
        (session_id, tune_id),
    )
    return cur.rowcount > 0


def _parse_thesession_id(raw):
    """Coerce a thesession_id (int, numeric string, or a tunes URL) to an int, or None."""
    if raw is None:
        return None
    if isinstance(raw, int):
        return raw
    s = str(raw).strip()
    m = re.search(r"thesession\.org/tunes/(\d+)", s)
    if m:
        return int(m.group(1))
    return int(s) if s.isdigit() else None


def _import_tune_for_live(cur, tune_id, user_id):
    """Import a thesession.org tune into the local catalog USING THE OP CURSOR, so the new
    `tune` row commits atomically with the add and satisfies the session_instance_tune FK
    (spec 026). Inserts the `tune` row plus its default `tune_setting` (ABC only — notation
    PNGs render lazily via _ensure_incipit on first view). Returns (name, tune_type); raises
    TuneImportError on fetch failure.

    Distinct from api_routes._import_tune_from_thesession, which renders images synchronously
    on a SEPARATE connection and so only works once the tune row is committed (the legacy
    path). That approach can't be used inside live_op's open transaction."""
    data = _fetch_thesession_tune(tune_id)  # raises TuneImportError
    name = data["name"]
    tune_type = data["type"].title()
    tunebook_count = data.get("tunebooks", 0)

    cur.execute(
        """
        INSERT INTO tune (tune_id, name, tune_type, tunebook_count_cached, tunebook_count_cached_date, created_by_user_id)
        VALUES (%s, %s, %s, %s, CURRENT_DATE, %s)
        ON CONFLICT (tune_id) DO NOTHING
        """,
        (tune_id, name, tune_type, tunebook_count, user_id),
    )
    if cur.rowcount > 0:
        save_to_history(cur, "tune", "INSERT", tune_id, user_id=user_id)

    # Default setting = the first in thesession's list; store its ABC so notation is available
    # (image rendered + cached lazily by _ensure_incipit). thesession uses "!" as a line break.
    settings = data.get("settings") or []
    if settings:
        s = settings[0]
        setting_id = s.get("id")
        abc = (s.get("abc") or "").replace("!", "\n")
        if setting_id and abc:
            incipit_abc = extract_abc_incipit(abc, tune_type)
            cur.execute(
                """
                INSERT INTO tune_setting (setting_id, tune_id, key, abc, incipit_abc, cache_updated_date,
                                          created_by_user_id, last_modified_user_id)
                VALUES (%s, %s, %s, %s, %s, (NOW() AT TIME ZONE 'UTC'), %s, %s)
                ON CONFLICT (setting_id) DO NOTHING
                """,
                (setting_id, tune_id, s.get("key"), abc, incipit_abc, user_id, user_id),
            )
            if cur.rowcount > 0:
                save_to_history(
                    cur, "tune_setting", "INSERT", setting_id, user_id=user_id
                )

    return name, tune_type


def _ensure_setting_local(cur, tune_id, setting_id, user_id):
    """Make sure tune_setting holds this SPECIFIC setting of a local tune, importing
    its ABC from thesession.org if needed (spec 032: the preview's pager shows
    settings the import never brought over; logging with one chosen imports it).
    Raises TuneImportError if it can't be fetched or doesn't exist remotely."""
    cur.execute(
        "SELECT 1 FROM tune_setting WHERE setting_id = %s AND tune_id = %s",
        (setting_id, tune_id),
    )
    if cur.fetchone():
        return
    data = _fetch_thesession_tune(tune_id)
    for s in data.get("settings") or []:
        abc = (s.get("abc") or "").replace(
            "!", "\n"
        )  # thesession uses "!" as a line break
        if s.get("id") != setting_id or not abc:
            continue
        cur.execute("SELECT tune_type FROM tune WHERE tune_id = %s", (tune_id,))
        trow = cur.fetchone()
        incipit_abc = extract_abc_incipit(abc, trow[0] if trow else None)
        cur.execute(
            """
            INSERT INTO tune_setting (setting_id, tune_id, key, abc, incipit_abc, cache_updated_date,
                                      created_by_user_id, last_modified_user_id)
            VALUES (%s, %s, %s, %s, %s, (NOW() AT TIME ZONE 'UTC'), %s, %s)
            ON CONFLICT (setting_id) DO NOTHING
            """,
            (setting_id, tune_id, s.get("key"), abc, incipit_abc, user_id, user_id),
        )
        if cur.rowcount > 0:
            save_to_history(cur, "tune_setting", "INSERT", setting_id, user_id=user_id)
        return
    raise TuneImportError(
        _(
            "Setting #%(setting)s not found on thesession.org for tune #%(tune)s",
            setting=setting_id,
            tune=tune_id,
        ),
        404,
    )


def _maybe_apply_chosen_setting(cur, session_id, tune_id, record_id, data, user_id):
    """Spec 032 glue for add_tune: parse an optional data['setting_id'], import the
    setting if it isn't local, and apply it (session preference vs. this-row-only).
    Returns (applied, failed_message), either may be None. Never raises — a setting
    that can't be imported must not fail the add."""
    chosen = data.get("setting_id")
    try:
        chosen = int(chosen) if chosen is not None else None
    except (TypeError, ValueError):
        chosen = None
    if not chosen or not tune_id:
        return None, None
    try:
        _ensure_setting_local(cur, tune_id, chosen, user_id)
        return (
            _apply_chosen_setting(cur, session_id, tune_id, record_id, chosen, user_id),
            None,
        )
    except TuneImportError as e:
        return None, e.message


def _apply_chosen_setting(cur, session_id, tune_id, record_id, setting_id, user_id):
    """Where an explicitly chosen setting lands (spec 032): if the session has no REAL
    setting preference yet — setting_id NULL or still the tune's default, which every
    enrollment now auto-fills — it becomes the session's preferred setting
    (session_tune.setting_id); if the session already prefers a different, non-default
    setting, it marks this logged row only (session_instance_tune.setting_override).
    Returns 'session' | 'instance' | 'already' for the op response."""
    existing = None
    row = None
    if session_id is not None:
        cur.execute(
            "SELECT setting_id, key FROM session_tune WHERE session_id = %s AND tune_id = %s",
            (session_id, tune_id),
        )
        row = cur.fetchone()
        existing = row[0] if row else None
    if existing == setting_id:
        return "already"
    if row is not None and (
        existing is None or existing == default_setting_id(cur, tune_id)
    ):
        save_to_history(
            cur, "session_tune", "UPDATE", (session_id, tune_id), user_id=user_id
        )
        # A key that only echoed the old setting's follows the new one.
        key_sql = (
            ", key = NULL" if key_echoes_setting(cur, tune_id, existing, row[1]) else ""
        )
        cur.execute(
            f"UPDATE session_tune SET setting_id = %s{key_sql}, last_modified_user_id = %s WHERE session_id = %s AND tune_id = %s",
            (setting_id, user_id, session_id, tune_id),
        )
        return "session"
    # The session prefers another (non-default) setting, or the tune never enrolled:
    # this row only.
    save_to_history(cur, "session_instance_tune", "UPDATE", record_id, user_id=user_id)
    cur.execute(
        "UPDATE session_instance_tune SET setting_override = %s, last_modified_user_id = %s WHERE session_instance_tune_id = %s",
        (setting_id, user_id, record_id),
    )
    return "instance"


def _tune_from_thesession(cur, ts_id, user_id):
    """A thesession.org tune, in our catalogue: (tune_id, name). Follows a merge on
    thesession.org to the canonical tune; imports one we don't have yet. Raises
    TuneImportError for a fake or dead id (or thesession.org being down)."""
    cur.execute(
        "SELECT name, redirect_to_tune_id FROM tune WHERE tune_id = %s", (ts_id,)
    )
    row = cur.fetchone()
    if row and row[1] is not None:
        # Merged on thesession.org -> the canonical tune it points to.
        ts_id = row[1]
        cur.execute("SELECT name FROM tune WHERE tune_id = %s", (ts_id,))
        row = cur.fetchone()
    if row:
        return ts_id, row[0]
    imported_name, _tt = _import_tune_for_live(cur, ts_id, user_id)
    return ts_id, imported_name


def _handle_add_tune(cur, session_instance_id, data, user_id):
    tune_id = data.get("tune_id")
    name = data.get("name")
    if name is not None:
        name = normalize_quotes(str(name).strip()) or None
    # thesession.org import id (spec 026) counts as "something to add" alongside tune_id/name.
    ts_id = _parse_thesession_id(data.get("thesession_id"))
    if tune_id is None and not name and ts_id is None:
        raise OpRejected(
            "invalid", _("add_tune requires tune_id, name, or thesession_id.")
        )

    # An add that names its tune by id (a typeahead tap, the listener's pick, a pasted
    # thesession link) records the id only, and the row shows the name hierarchy,
    # COALESCE(sit.name, session_tune.alias, tune.name). A name shipped alongside the id
    # is the client's label for its optimistic row -- a search result's, or the
    # listener's thesession.org setting name ("Holly Bush, The") -- and is never
    # stored; it only labels an unlinked row when an import fails.
    client_label = name
    if tune_id is not None or ts_id is not None:
        name = None

    # session_id is needed both for name->tune matching and for repertoire enrollment,
    # so resolve it once up front whenever a tune_id might end up linked.
    cur.execute(
        "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    srow = cur.fetchone()
    session_id = srow[0] if srow else None

    # A tune_id not in our catalogue is a thesession.org id we haven't imported (our tune
    # ids are thesession.org's): import it as a thesession_id would, rather than fail the
    # insert on the tune foreign key. The live listener names tunes from the whole of
    # thesession.org, and app builds before 2026-10-10 log its popular-tier picks by
    # tune_id (a phone's offline queue replayed one on 2026-10-10 and was refused).
    if ts_id is None and tune_id is not None:
        try:
            as_int = int(tune_id)
        except (TypeError, ValueError):
            as_int = None
        if as_int is not None:
            cur.execute("SELECT 1 FROM tune WHERE tune_id = %s", (as_int,))
            if cur.fetchone() is None:
                ts_id, tune_id = as_int, None

    # thesession.org import (spec 026): an optional thesession_id means "ensure this tune is in
    # our catalog, importing it if needed, then log it linked". It takes priority over tune_id/
    # name and runs inside this op's transaction, so the new tune row commits atomically with
    # the add (FK-safe) and, offline, the whole op simply replays on reconnect. A failed import
    # (fake/deleted id, thesession down) does NOT reject the op — we fall through and log the
    # entry unlinked so the client shows an unmatched row rather than losing it.
    import_failed = None
    if ts_id is not None:
        try:
            tune_id, _found_name = _tune_from_thesession(cur, ts_id, user_id)
        except TuneImportError as e:
            import_failed = e.message
            if tune_id is None:
                name = (
                    client_label or f"#{ts_id}"
                )  # legible unmatched row for a fake/dead id

    # Name -> tune matching takes priority for typed text. Tapping a typeahead result sends a
    # tune_id directly; hitting Enter sends just the text, which we resolve here via the same
    # matching the rest of the app uses. An ambiguous/unknown name stays unlinked (raw name,
    # tune_id NULL). Skipped when a thesession_id was supplied (already resolved above), or
    # when the caller says the name is a placeholder (no_match): the segmenter logs a
    # tune it hasn't identified yet as "Gan Ainm", and thesession.org has real tunes by
    # that name, so matching would link the placeholder to one of them.
    if (
        ts_id is None
        and tune_id is None
        and name
        and session_id is not None
        and not data.get("no_match")
    ):
        matched_id, final_name, err = find_matching_tune(cur, session_id, name)
        if matched_id and not err:
            tune_id, name = matched_id, final_name

    # A merged-away tune_id remaps to the canonical tune (spec 030): stale typeahead
    # caches and replayed offline ops mean the merged tune, so proceed rather than
    # reject. The record keeps the name the logger saw: a typed name resolved above,
    # or else the merged-away tune's own catalog name.
    remapped_from = None
    if tune_id is not None:
        cur.execute(
            "SELECT redirect_to_tune_id, name FROM tune WHERE tune_id = %s", (tune_id,)
        )
        rrow = cur.fetchone()
        if rrow and rrow[0] is not None:
            remapped_from = tune_id
            tune_id = rrow[0]
            name = name or rrow[1]

    # name is an override slot: a linked row stores it only when it genuinely differs
    # from the display fallbacks (COALESCE(sit.name, st.alias, t.name)). Dropping the
    # redundant copy here keeps rows following later alias/name changes. A remapped
    # add's old name survives this (it differs from the canonical tune's name — that's
    # the spec 030 preservation).
    name = normalize_override_name(cur, session_id, tune_id, name)

    source = data.get("source") or "human"
    confidence = data.get("confidence")
    # which model made a machine's confidence (schema 060); a person's add has none
    confidence_model = data.get("confidence_model") if confidence is not None else None

    # Duplicate-in-open-set collapses into a corroboration of the earliest row:
    # by tune_id when linked, else by identical raw name when matching fully failed.
    # Only for a pure append (a positioned insert is an explicit placement), and not
    # when the actor explicitly chose "keep both" (no_merge, §D16).
    if (
        data.get("after_record_id") is None
        and data.get("before_record_id") is None
        and not data.get("no_merge")
    ):
        # A late add (it waited on a device) is matched by when it was made first.
        late_ms = _late_age_ms(data)
        target = None
        if late_ms is not None:
            target = _find_late_target(cur, session_instance_id, tune_id, name, late_ms)
        if target is None:
            target = _find_corroboration_target(cur, session_instance_id, tune_id, name)
        if target is not None:
            # A corroborated add still carries any explicitly chosen setting (spec 032) —
            # applied FIRST so _corroborate's reselect returns the row with its override.
            applied, failed = _maybe_apply_chosen_setting(
                cur, session_id, tune_id, target[0], data, user_id
            )
            result = _corroborate(cur, session_instance_id, target[0], data, user_id)
            if applied:
                result["setting_applied"] = applied
            if failed:
                result["setting_failed"] = failed
            return result

    new_position = _position_for(
        cur,
        session_instance_id,
        data.get("after_record_id"),
        data.get("before_record_id"),
    )

    # A late add keeps the time it was made, for the next late add to be matched with.
    logged_timestamp = data.get("logged_timestamp")
    late_ms = _late_age_ms(data)
    if logged_timestamp is None and late_ms is not None:
        cur.execute(
            "SELECT (NOW() AT TIME ZONE 'UTC') - make_interval(secs => %s)",
            (late_ms / 1000.0,),
        )
        logged_timestamp = cur.fetchone()[0]

    cur.execute(
        """
        INSERT INTO session_instance_tune (
            session_instance_id, tune_id, name, order_position, record_type,
            source, confidence, confidence_model, logged_timestamp, client_device_id,
            inserted_timestamp, created_by_user_id, last_modified_user_id
        ) VALUES (%s, %s, %s, %s, 'tune', %s, %s, %s, %s, %s, (NOW() AT TIME ZONE 'UTC'), %s, %s)
        RETURNING session_instance_tune_id
        """,
        (
            session_instance_id,
            tune_id,
            name,
            new_position,
            source,
            confidence,
            confidence_model,
            logged_timestamp,
            data.get("client_device_id"),
            user_id,
            user_id,
        ),
    )
    record_id = cur.fetchone()[0]
    save_to_history(cur, "session_instance_tune", "INSERT", record_id, user_id=user_id)
    # A linked tune joins the session's repertoire (mirrors the old logger's save path).
    if tune_id and session_id is not None:
        _enroll_session_tune(cur, session_id, tune_id, user_id)
    # An explicitly chosen setting (spec 032: the preview's pager) — import it if it
    # isn't local yet, then session preference vs. this-row-only (_apply_chosen_setting).
    # A failed setting import never fails the op: the tune is logged fine without it.
    setting_applied, setting_failed = _maybe_apply_chosen_setting(
        cur, session_id, tune_id, record_id, data, user_id
    )
    result = {"record": _reselect(cur, record_id)}
    if setting_applied:
        result["setting_applied"] = setting_applied
    if setting_failed:
        result["setting_failed"] = setting_failed
    if remapped_from is not None:
        result["remapped_from"] = remapped_from
    if import_failed:
        # thesession import failed -> logged unlinked; tell the client so it settles the
        # optimistic row as unmatched (rather than showing it as linked).
        result["import_failed"] = True
        result["import_message"] = import_failed
    return result


def _handle_remove_tune(cur, session_instance_id, data, user_id):
    """Soft tombstone (§C): undo/restore stays possible; removal beats edits (§E2)."""
    record_id = data.get("record_id")
    rec = _load_record(cur, session_instance_id, record_id)
    if rec is None:
        raise OpRejected("not_found", _("That record no longer exists."))
    if rec[7]:
        return {"record": _record_to_dict(rec), "already_removed": True}  # idempotent
    save_to_history(cur, "session_instance_tune", "UPDATE", record_id, user_id=user_id)
    cur.execute(
        "UPDATE session_instance_tune SET deleted = TRUE, last_modified_user_id = %s WHERE session_instance_tune_id = %s",
        (user_id, record_id),
    )
    # Deleting the last play un-enrolls the tune again (spec 045), so an add
    # the user immediately undid doesn't litter the session's tune list.
    _unenroll_session_tune(
        cur, _session_id_of(cur, session_instance_id), rec[1], user_id
    )
    return {"record": _reselect(cur, record_id)}


def _handle_change_tune(cur, session_instance_id, data, user_id):
    """Identity-preserving relink / rename / unlink / key / setting (§C)."""
    record_id = data.get("record_id")
    rec = _require_live_record(cur, session_instance_id, record_id)

    sets, params = [], []
    remapped_from = None
    if data.get("thesession_id") is not None and not data.get("unlink"):
        # Relinking to a tune found on thesession.org (deep search while editing): into
        # our catalogue first, as an add does. Unlike an add, a failed import refuses the
        # edit: the row keeps what it had rather than being unlinked.
        ts_id = _parse_thesession_id(data.get("thesession_id"))
        if ts_id is None:
            raise OpRejected("invalid", _("That isn't a thesession.org tune."))
        try:
            data["tune_id"], _found_name = _tune_from_thesession(cur, ts_id, user_id)
        except TuneImportError as e:
            raise OpRejected("import_failed", e.message)
    if data.get("unlink"):
        sets += ["tune_id = NULL"]
        # A linked row usually stores no name of its own (it shows the tune's); keep
        # the one it was showing, or the row would have neither and break the table's
        # name-or-tune check. A rename (unlink with a name) sets its own below.
        if "name" not in data:
            sets += ["name = COALESCE(name, %s)"]
            params += [_reselect(cur, record_id).get("name")]
    elif "tune_id" in data:
        # Relink to a merged-away tune remaps to the canonical one (spec 030) —
        # stale client caches mean the merged tune. Mutating data keeps the
        # enrollment below on the canonical id too.
        if data["tune_id"] is not None:
            cur.execute(
                "SELECT redirect_to_tune_id, name FROM tune WHERE tune_id = %s",
                (data["tune_id"],),
            )
            rrow = cur.fetchone()
            merged_name = None
            if rrow and rrow[0] is not None:
                remapped_from = data["tune_id"]
                data["tune_id"] = rrow[0]
                merged_name = rrow[1]
            # A relink records the id only, as an add does: the row shows the name
            # hierarchy, and any name shipped alongside (the client's label) is dropped,
            # clearing whatever override the row carried. A relink to a merged-away tune
            # keeps that tune's own name (spec 030).
            data["name"] = merged_name
        sets += ["tune_id = %s"]
        params += [data["tune_id"]]
    if "name" in data:
        nm = data["name"]
        nm = str(nm).strip() if nm else None
        # Override-only: on a row that stays linked (a rename keeping the link, or a
        # relink's merged-away name), a name matching the display fallbacks stores as
        # NULL. A rename that unlinks has effective_tune_id None, so nm is kept.
        if data.get("unlink"):
            effective_tune_id = None
        elif "tune_id" in data:
            effective_tune_id = data["tune_id"]
        else:
            effective_tune_id = rec[1]
        if effective_tune_id is not None and nm is not None:
            cur.execute(
                "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
                (session_instance_id,),
            )
            srow = cur.fetchone()
            nm = normalize_override_name(
                cur, srow[0] if srow else None, effective_tune_id, nm
            )
        sets += ["name = %s"]
        params += [nm]
    if "key_override" in data:
        sets += ["key_override = %s"]
        params += [data["key_override"]]
    if "setting_override" in data:
        # A setting belongs to one tune (setting ids are numbered across all of
        # thesession.org), so it must be a setting of the tune this row ends up on.
        setting = data["setting_override"]
        if data.get("unlink"):
            setting_tune_id = None
        elif "tune_id" in data:
            setting_tune_id = data["tune_id"]
        else:
            setting_tune_id = rec[1]
        if setting is not None and setting_tune_id is None:
            setting = None
        elif setting is not None:
            try:
                setting = int(setting)
            except (TypeError, ValueError):
                raise OpRejected("invalid", _("Invalid setting_override value"))
            try:
                _ensure_setting_local(cur, setting_tune_id, setting, user_id)
            except TuneImportError as e:
                raise OpRejected("invalid", e.message)
        sets += ["setting_override = %s"]
        params += [setting]
    elif data.get("unlink") or ("tune_id" in data and data["tune_id"] != rec[1]):
        # The old tune's setting isn't one of the new tune's.
        sets += ["setting_override = NULL"]
    if not sets:
        raise OpRejected("invalid", _("change_tune had no fields to change."))
    # A person saying which tune this is settles a machine's guess: the row is
    # theirs now, verified (as Confirm does), and no longer needs a check.
    if "tune_id" in data or "name" in data or data.get("unlink"):
        sets += [
            "confidence = CASE WHEN confidence IS NULL THEN NULL ELSE 100 END",
            "confidence_model = NULL",
        ]

    save_to_history(cur, "session_instance_tune", "UPDATE", record_id, user_id=user_id)
    sets += ["last_modified_user_id = %s"]
    params += [user_id, record_id]
    cur.execute(
        f"UPDATE session_instance_tune SET {', '.join(sets)} WHERE session_instance_tune_id = %s",
        tuple(params),
    )
    # A relink to a linked tune (not an unlink) enrolls it in the repertoire, like add.
    # Unlinking, or relinking onto a DIFFERENT tune, can equally strand the tune this
    # row used to point at — the same orphan the delete path cleans up (spec 045).
    old_tune_id = rec[1]
    unlinked = bool(data.get("unlink"))
    enrolls = None if unlinked else data.get("tune_id")
    strands = (
        old_tune_id
        if (unlinked or ("tune_id" in data and data["tune_id"] != old_tune_id))
        else None
    )
    if enrolls or strands:
        session_id = _session_id_of(cur, session_instance_id)
        if session_id:
            if enrolls:
                _enroll_session_tune(cur, session_id, enrolls, user_id)
            if strands:
                _unenroll_session_tune(cur, session_id, strands, user_id)
    result = {"record": _reselect(cur, record_id)}
    if remapped_from is not None:
        result["remapped_from"] = remapped_from
    return result


def _handle_set_confidence(cur, session_instance_id, data, user_id):
    """Set confidence (Confirm = ->100/human-verified) and record a corroboration."""
    record_id = data.get("record_id")
    _require_live_record(cur, session_instance_id, record_id)
    confidence = data.get("confidence", 100)

    save_to_history(cur, "session_instance_tune", "UPDATE", record_id, user_id=user_id)
    cur.execute(
        "UPDATE session_instance_tune SET confidence = %s, confidence_model = NULL, last_modified_user_id = %s "
        "WHERE session_instance_tune_id = %s",
        (confidence, user_id, record_id),
    )
    # The actor corroborates this record (§H30); keyed by user, person derived.
    cur.execute(
        """
        INSERT INTO corroboration (record_id, user_id, source, confidence, client_asserted_ts)
        VALUES (%s, %s, 'human', %s, (NOW() AT TIME ZONE 'UTC'))
        ON CONFLICT (record_id, user_id)
        DO UPDATE SET confidence = EXCLUDED.confidence, client_asserted_ts = EXCLUDED.client_asserted_ts
        """,
        (record_id, user_id, confidence),
    )
    return {"record": _reselect(cur, record_id)}


def _handle_attribute_set_starter(cur, session_instance_id, data, user_id):
    """Set/clear who started this SET (§19; started_by is per-tune in 023 but means
    the whole set). Applies to every tune in the set containing record_id — the run
    of tunes between the surrounding breaks — in one txn/event, so all clients agree.
    """
    record_id = data.get("record_id")
    rec = _require_live_record(cur, session_instance_id, record_id)
    person_id = data.get("person_id")  # None clears it
    pos = rec[3]  # order_position (index 3 in _RECORD_COLS)

    # Bounds of this set: between the nearest break below and the nearest break above.
    cur.execute(
        "SELECT MAX(order_position) FROM session_instance_tune WHERE session_instance_id = %s AND record_type = 'break' AND order_position < %s",
        (session_instance_id, pos),
    )
    lower = cur.fetchone()[0] or ""
    cur.execute(
        "SELECT MIN(order_position) FROM session_instance_tune WHERE session_instance_id = %s AND record_type = 'break' AND order_position > %s",
        (session_instance_id, pos),
    )
    upper = cur.fetchone()[0]  # None if no break after (open/last set)

    cur.execute(
        """
        SELECT session_instance_tune_id FROM session_instance_tune
        WHERE session_instance_id = %s AND record_type = 'tune' AND deleted = FALSE
          AND order_position > %s AND (%s IS NULL OR order_position < %s)
        ORDER BY order_position
        """,
        (session_instance_id, lower, upper, upper),
    )
    ids = [r[0] for r in cur.fetchall()]
    for rid in ids:
        save_to_history(cur, "session_instance_tune", "UPDATE", rid, user_id=user_id)
    cur.execute(
        "UPDATE session_instance_tune SET started_by_person_id = %s, last_modified_user_id = %s WHERE session_instance_tune_id = ANY(%s)",
        (person_id, user_id, ids),
    )
    return {
        "records": [_reselect(cur, rid) for rid in ids],
        "person": _person_brief(cur, person_id) if person_id else None,
    }


def _handle_set_break(cur, session_instance_id, data, user_id):
    """Insert or remove a positioned break record (§C). End-set/Split/Join all
    reduce to placing or removing a break. Breaks lack stable client identity, so
    removal is a hard delete (a tune removal would instead be a tombstone)."""
    action = data.get("action", "insert")
    if action == "remove":
        record_id = data.get("record_id")
        rec = _load_record(cur, session_instance_id, record_id)
        if rec is None:
            return {"record_id": record_id, "removed": True, "already_removed": True}
        if rec[4] != "break":
            raise OpRejected("wrong_record_type", _("That record is not a set break."))
        save_to_history(
            cur, "session_instance_tune", "DELETE", record_id, user_id=user_id
        )
        cur.execute(
            "DELETE FROM session_instance_tune WHERE session_instance_tune_id = %s",
            (record_id,),
        )
        return {"record_id": record_id, "removed": True}

    if action != "insert":
        raise OpRejected(
            "invalid", _("unknown set_break action '%(action)s'.", action=action)
        )
    # A late "end the set" (it waited on a device) whose set someone else has since
    # ended, or logged past: nothing to do. Said as an event of its own type so every
    # client settles the change and draws nothing.
    if (
        data.get("after_record_id") is None
        and data.get("before_record_id") is None
        and _late_age_ms(data) is not None
        and _late_break_is_stale(cur, session_instance_id, user_id)
    ):
        return {"_op_type": "late_break_skipped"}
    # before_record_id supports the between-sets "new set" gap insert (§C): a break
    # placed just before the next set's first tune, after the new tune we just added.
    new_position = _position_for(
        cur,
        session_instance_id,
        data.get("after_record_id"),
        data.get("before_record_id"),
    )
    cur.execute(
        """
        INSERT INTO session_instance_tune (
            session_instance_id, order_position, record_type, inserted_timestamp,
            created_by_user_id, last_modified_user_id
        ) VALUES (%s, %s, 'break', (NOW() AT TIME ZONE 'UTC'), %s, %s)
        RETURNING session_instance_tune_id
        """,
        (session_instance_id, new_position, user_id, user_id),
    )
    record_id = cur.fetchone()[0]
    save_to_history(cur, "session_instance_tune", "INSERT", record_id, user_id=user_id)
    return {"record": _reselect(cur, record_id)}


def _handle_edit_notes(cur, session_instance_id, data, user_id):
    notes = data.get("notes")
    save_to_history(
        cur, "session_instance", "UPDATE", session_instance_id, user_id=user_id
    )
    cur.execute(
        "UPDATE session_instance SET comments = %s, last_modified_user_id = %s WHERE session_instance_id = %s",
        (notes, user_id, session_instance_id),
    )
    return {"notes": notes}


def format_session_date(d):
    """The header's display form of an instance date ("Mon · Jul 27, 2026")."""
    return d.strftime("%a · %b %-d, %Y") if d else ""


def _parse_op_time(data, key):
    """Read an optional HH:MM[:SS] from an op payload.

    Returns (present, value). `present` distinguishes "the client didn't mention
    this field" from "the client cleared it" — absent leaves the column alone,
    blank sets NULL. NULL is a real state, not missing data: an end_time of NULL
    is the after-hours session that runs until it stops ("11:30pm - ?").
    """
    if key not in data:
        return False, None
    raw = data.get(key)
    if raw is None or not str(raw).strip():
        return True, None
    try:
        return True, datetime.time.fromisoformat(str(raw).strip())
    except ValueError:
        raise OpRejected("invalid", _("That isn't a valid time (expected HH:MM)."))


def _handle_set_date(cur, session_instance_id, data, user_id):
    """Set when this log happened — date and/or start/end time (specs 046, 048).

    The date is fixed when the instance is created, which is wrong for the common
    case of starting the log after midnight: the session really happened the
    previous evening. Anyone who can log can move it.

    Times ride along in the same op rather than getting their own, because they
    answer the same question and the header edits them on one screen with one
    Save — so one op means one history row, one SSE echo, and no way to land a
    half-applied "when". Both are optional: omitting a key leaves that column
    untouched, so an old client sending only `date` behaves exactly as before.

    Start/end are NOT validated against each other. A session that starts at 23:00
    and ends at 02:00 is normal (and seeded), so "end before start" is signal, not
    an error.

    Two instances of one session CAN share a date (the schema allows it and a few
    sessions really do run twice in a day), but it's nearly always a mistake — and
    a date-based URL resolves to whichever instance is first. So a collision is a
    soft stop: rejected once, then honoured if the client re-sends with confirm.
    Only an actual date MOVE is checked — re-saving the current date while editing
    the times must not collide with a sibling, or with itself.
    """
    raw = (data.get("date") or "").strip()
    try:
        new_date = datetime.date.fromisoformat(raw)
    except ValueError:
        raise OpRejected("invalid", _("That isn't a valid date (expected YYYY-MM-DD)."))

    start_given, new_start = _parse_op_time(data, "start_time")
    end_given, new_end = _parse_op_time(data, "end_time")

    cur.execute(
        "SELECT session_id, date, start_time, end_time FROM session_instance "
        "WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    row = cur.fetchone()
    if not row:
        raise OpRejected("not_found", _("This session log no longer exists."))
    session_id, old_date, old_start, old_end = row

    if not start_given:
        new_start = old_start
    if not end_given:
        new_end = old_end

    def _iso(t):
        return t.isoformat() if t else None

    result = {
        "date": new_date.isoformat(),
        "session_date": format_session_date(new_date),
        "previous_date": old_date.isoformat(),
        "start_time": _iso(new_start),
        "end_time": _iso(new_end),
        "previous_start_time": _iso(old_start),
        "previous_end_time": _iso(old_end),
    }

    date_moved = new_date != old_date
    times_moved = new_start != old_start or new_end != old_end
    if not date_moved and not times_moved:
        return result

    if date_moved and not data.get("confirm"):
        cur.execute(
            """
            SELECT COUNT(*) FROM session_instance
            WHERE session_id = %s AND date = %s AND session_instance_id <> %s
            """,
            (session_id, new_date, session_instance_id),
        )
        if cur.fetchone()[0]:
            raise OpRejected(
                "date_conflict",
                _(
                    "This session already has a log dated %(date)s.",
                    date=format_session_date(new_date),
                ),
            )

    save_to_history(
        cur, "session_instance", "UPDATE", session_instance_id, user_id=user_id
    )
    cur.execute(
        "UPDATE session_instance SET date = %s, start_time = %s, end_time = %s, "
        "last_modified_user_id = %s WHERE session_instance_id = %s",
        (new_date, new_start, new_end, user_id, session_instance_id),
    )
    return result


def _handle_set_name(cur, session_instance_id, data, user_id):
    """Name this log — `session_instance.location_override` (spec 047).

    At a festival the date does not identify an instance: several sessions run in one
    day, so the name IS how you tell "Advanced Session @ Jim Bowie" from the after-hours
    one three hours later. The column has existed since spec 004 and the Logs tab has
    always rendered it, but the only writers were the add-instance form and the legacy
    pill editor's modal — so a log created live could never be named.

    Blank clears it, which is a real edit (back to "the usual"), not an error. Anyone
    who can log can rename, like the date. Online-only: never queued for offline replay.
    """
    raw = data.get("name")
    new_name = (raw or "").strip() or None
    if new_name and len(new_name) > 255:
        raise OpRejected("invalid", _("That name is too long (255 characters max)."))

    cur.execute(
        "SELECT location_override FROM session_instance WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    row = cur.fetchone()
    if not row:
        raise OpRejected("not_found", _("This session log no longer exists."))
    previous = row[0]
    if new_name == previous:
        return {"instance_name": new_name, "previous_name": previous}

    save_to_history(
        cur, "session_instance", "UPDATE", session_instance_id, user_id=user_id
    )
    cur.execute(
        "UPDATE session_instance SET location_override = %s, last_modified_user_id = %s "
        "WHERE session_instance_id = %s",
        (new_name, user_id, session_instance_id),
    )
    return {"instance_name": new_name, "previous_name": previous}


def _set_log_complete(cur, session_instance_id, user_id, complete):
    save_to_history(
        cur, "session_instance", "UPDATE", session_instance_id, user_id=user_id
    )
    if complete:
        cur.execute(
            "UPDATE session_instance SET log_complete_date = (NOW() AT TIME ZONE 'UTC'), last_modified_user_id = %s WHERE session_instance_id = %s",
            (user_id, session_instance_id),
        )
    else:
        cur.execute(
            "UPDATE session_instance SET log_complete_date = NULL, last_modified_user_id = %s WHERE session_instance_id = %s",
            (user_id, session_instance_id),
        )
    cur.execute(
        "SELECT log_complete_date FROM session_instance WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    return {
        "log_complete": complete,
        "log_complete_date": str(cur.fetchone()[0]) if complete else None,
    }


def _handle_mark_complete(cur, session_instance_id, data, user_id):
    return _set_log_complete(cur, session_instance_id, user_id, True)


def _handle_mark_incomplete(cur, session_instance_id, data, user_id):
    return _set_log_complete(cur, session_instance_id, user_id, False)


def _handle_set_cancelled(cur, session_instance_id, data, user_id):
    """Cancel this night, or reinstate it — `session_instance.is_cancelled`.

    The column has been there since the first schema and every reader honours it:
    Home leaves a cancelled night out, the active-sessions cron never marks one live,
    the admin Logs tab chips it. But its only writer was the legacy night page's edit
    form, which spec 035 made unreachable, so nothing could be cancelled any more.

    `cancelled` is the whole payload; the same op reinstates. It is reversible, so it
    asks for no confirmation. Metadata like the name: online-only, one history row,
    and the SSE echo strikes the night through on every other open screen.
    """
    cancelled = bool(data.get("cancelled"))
    cur.execute(
        "SELECT is_cancelled FROM session_instance WHERE session_instance_id = %s",
        (session_instance_id,),
    )
    row = cur.fetchone()
    if not row:
        raise OpRejected("not_found", _("This session log no longer exists."))
    previous = bool(row[0])
    if cancelled == previous:
        return {"is_cancelled": cancelled, "previous_cancelled": previous}

    save_to_history(
        cur, "session_instance", "UPDATE", session_instance_id, user_id=user_id
    )
    cur.execute(
        "UPDATE session_instance SET is_cancelled = %s, last_modified_user_id = %s "
        "WHERE session_instance_id = %s",
        (cancelled, user_id, session_instance_id),
    )
    return {"is_cancelled": cancelled, "previous_cancelled": previous}


# --- Bulk ops (spec 029): move_tunes / remove_tunes / restore_tunes --------


def _live_records_in_order(cur, session_instance_id):
    """(id, record_type, order_position) for live records, in order."""
    cur.execute(
        "SELECT session_instance_tune_id, record_type, order_position FROM session_instance_tune "
        "WHERE session_instance_id = %s AND deleted = FALSE ORDER BY order_position",
        (session_instance_id,),
    )
    return cur.fetchall()


def _insert_break(cur, session_instance_id, position, user_id):
    cur.execute(
        """
        INSERT INTO session_instance_tune (
            session_instance_id, order_position, record_type, inserted_timestamp,
            created_by_user_id, last_modified_user_id
        ) VALUES (%s, %s, 'break', (NOW() AT TIME ZONE 'UTC'), %s, %s)
        RETURNING session_instance_tune_id
        """,
        (session_instance_id, position, user_id, user_id),
    )
    bid = cur.fetchone()[0]
    save_to_history(cur, "session_instance_tune", "INSERT", bid, user_id=user_id)
    return bid


def _handle_move_tunes(cur, session_instance_id, data, user_id):
    """Atomically move a block of tunes (+ any breaks interior to the block's span)
    to a new position (spec 029 §F). Identity-preserving: rows keep their ids,
    history, logged-by, and started_by (per-tune starter claims are durable — only
    explicit attribution stamps them). The server re-sorts the block by CURRENT
    order_position (never trusts client order), computes the destination gap
    EXCLUDING the moving rows (else new keys interleave with about-to-vacate
    positions — there is no uniqueness constraint, so a collision would be a silent
    ordering bug), and generates the N new keys sequentially. `new_set` adds the
    boundary break(s) needed for the block to land as its own set(s). Source-side,
    the weld law applies: whatever becomes adjacent merges; orphaned breaks (leading,
    or back-to-back) are deleted in the same txn. Vanished anchor degrades to append
    (matches add_tune §C so offline replays still apply).
    """
    ids = data.get("record_ids")
    if not isinstance(ids, list) or not ids:
        raise OpRejected(
            "invalid", _("move_tunes requires a non-empty record_ids list.")
        )
    after_id = data.get("after_record_id")
    before_id = data.get("before_record_id")
    if after_id in ids or before_id in ids:
        raise OpRejected(
            "invalid_anchor", _("The drop target is inside the moved block.")
        )
    new_set = bool(data.get("new_set"))

    # The moving tunes, in current (authoritative) order. Silently drop ids that
    # vanished or were tombstoned meanwhile — a concurrent single delete shouldn't
    # reject a whole offline-replayed move.
    cur.execute(
        "SELECT session_instance_tune_id, order_position FROM session_instance_tune "
        "WHERE session_instance_id = %s AND session_instance_tune_id = ANY(%s) "
        "AND record_type = 'tune' AND deleted = FALSE ORDER BY order_position",
        (session_instance_id, ids),
    )
    tunes = cur.fetchall()
    if not tunes:
        raise OpRejected("not_found", _("None of those tunes exist any more."))
    first_pos, last_pos = tunes[0][1], tunes[-1][1]

    # Interior breaks travel with the block (14 tunes in 4 sets stays 4 sets).
    cur.execute(
        "SELECT session_instance_tune_id, order_position FROM session_instance_tune "
        "WHERE session_instance_id = %s AND record_type = 'break' AND deleted = FALSE "
        "AND order_position > %s AND order_position < %s ORDER BY order_position",
        (session_instance_id, first_pos, last_pos),
    )
    interior_breaks = cur.fetchall()
    moving = sorted(tunes + interior_breaks, key=lambda r: r[1])
    moving_ids = [r[0] for r in moving]

    # Destination gap (pred_pos, succ_pos), excluding the moving rows and, as in
    # _position_for, tombstones. A vanished anchor degrades to append.
    def _pos_of(rid):
        cur.execute(
            "SELECT order_position FROM session_instance_tune "
            "WHERE session_instance_tune_id = %s AND session_instance_id = %s",
            (rid, session_instance_id),
        )
        row = cur.fetchone()
        return row[0] if row else None

    pred_pos = succ_pos = None
    anchored = False
    if before_id is not None:
        succ_pos = _pos_of(before_id)
        if succ_pos is not None:
            anchored = True
            cur.execute(
                "SELECT MAX(order_position) FROM session_instance_tune "
                "WHERE session_instance_id = %s AND deleted = FALSE AND order_position < %s "
                "AND NOT (session_instance_tune_id = ANY(%s))",
                (session_instance_id, succ_pos, moving_ids),
            )
            pred_pos = cur.fetchone()[0]
    if not anchored and after_id is not None:
        pred_pos = _pos_of(after_id)
        if pred_pos is not None:
            anchored = True
            cur.execute(
                "SELECT MIN(order_position) FROM session_instance_tune "
                "WHERE session_instance_id = %s AND deleted = FALSE AND order_position > %s "
                "AND NOT (session_instance_tune_id = ANY(%s))",
                (session_instance_id, pred_pos, moving_ids),
            )
            succ_pos = cur.fetchone()[0]
    if not anchored:  # append (explicit, or degraded from a vanished anchor)
        cur.execute(
            "SELECT MAX(order_position) FROM session_instance_tune "
            "WHERE session_instance_id = %s AND deleted = FALSE AND NOT (session_instance_tune_id = ANY(%s))",
            (session_instance_id, moving_ids),
        )
        pred_pos = cur.fetchone()[0]
        succ_pos = None

    # new_set: a boundary break is needed on any side where the block would
    # otherwise weld onto a live TUNE (a break or nothing already separates it).
    def _live_type_at(pos):
        if pos is None:
            return None
        cur.execute(
            "SELECT record_type FROM session_instance_tune "
            "WHERE session_instance_id = %s AND order_position = %s AND deleted = FALSE "
            "AND NOT (session_instance_tune_id = ANY(%s))",
            (session_instance_id, pos, moving_ids),
        )
        row = cur.fetchone()
        return row[0] if row else None

    break_before = new_set and _live_type_at(pred_pos) == "tune"
    break_after = new_set and _live_type_at(succ_pos) == "tune"

    # New keys, generated sequentially so each is between its predecessor and succ.
    created_break_ids = []
    prev = pred_pos
    if break_before:
        key = generate_position_between(prev, succ_pos)
        created_break_ids.append(_insert_break(cur, session_instance_id, key, user_id))
        prev = key
    for rid, _old in moving:
        key = generate_position_between(prev, succ_pos)
        save_to_history(cur, "session_instance_tune", "UPDATE", rid, user_id=user_id)
        cur.execute(
            "UPDATE session_instance_tune SET order_position = %s, last_modified_user_id = %s "
            "WHERE session_instance_tune_id = %s",
            (key, user_id, rid),
        )
        prev = key
    if break_after:
        key = generate_position_between(prev, succ_pos)
        created_break_ids.append(_insert_break(cur, session_instance_id, key, user_id))

    # Cleanup invariant: no leading break, no back-to-back breaks (a single trailing
    # break is a legitimate closed end and stays).
    removed_break_ids = []
    prev_type = None
    for rid, rtype, _pos in _live_records_in_order(cur, session_instance_id):
        if rtype == "break" and (prev_type is None or prev_type == "break"):
            save_to_history(
                cur, "session_instance_tune", "DELETE", rid, user_id=user_id
            )
            cur.execute(
                "DELETE FROM session_instance_tune WHERE session_instance_tune_id = %s",
                (rid,),
            )
            removed_break_ids.append(rid)
            continue  # prev_type unchanged: the deleted break separates nothing
        prev_type = rtype

    changed = moving_ids + created_break_ids
    return {
        "records": [_reselect(cur, rid) for rid in changed],
        "moved_ids": [t[0] for t in tunes],
        "removed_break_ids": removed_break_ids,
    }


def _handle_remove_tunes(cur, session_instance_id, data, user_id):
    """Bulk soft tombstone in one atomic op/event (spec 029 §E). Already-deleted or
    vanished ids are skipped (idempotent wrt concurrent single deletes); a break id
    is a client bug and rejects the op."""
    ids = data.get("record_ids")
    if not isinstance(ids, list) or not ids:
        raise OpRejected(
            "invalid", _("remove_tunes requires a non-empty record_ids list.")
        )
    cur.execute(
        "SELECT session_instance_tune_id, record_type, deleted, tune_id FROM session_instance_tune "
        "WHERE session_instance_id = %s AND session_instance_tune_id = ANY(%s) ORDER BY order_position",
        (session_instance_id, ids),
    )
    rows = cur.fetchall()
    if any(r[1] == "break" for r in rows):
        raise OpRejected("wrong_record_type", _("Breaks can't be removed this way."))
    target_ids = [r[0] for r in rows if not r[2]]
    for rid in target_ids:
        save_to_history(cur, "session_instance_tune", "UPDATE", rid, user_id=user_id)
    if target_ids:
        cur.execute(
            "UPDATE session_instance_tune SET deleted = TRUE, last_modified_user_id = %s "
            "WHERE session_instance_tune_id = ANY(%s)",
            (user_id, target_ids),
        )
        # Same un-enroll as the single delete (spec 045), once per distinct tune.
        session_id = _session_id_of(cur, session_instance_id)
        targets = set(target_ids)
        for tune_id in {r[3] for r in rows if r[0] in targets and r[3]}:
            _unenroll_session_tune(cur, session_id, tune_id, user_id)
    return {
        "records": [_reselect(cur, rid) for rid in target_ids],
        "already_removed": not target_ids,
    }


def _handle_restore_tunes(cur, session_instance_id, data, user_id):
    """Inverse of remove_tunes (spec 029 §E — first brick of the op/inverse-op undo
    pattern). Flips deleted back off for ids still tombstoned; positions were never
    changed, so rows reappear exactly where they were. Live ids are skipped.

    One exception: a tune logged while this one was tombstoned may have taken its
    key (tombstones don't bound the gap, see _position_for). Such a row is re-keyed
    to sit just before the live row that holds its key -- it was logged first."""
    ids = data.get("record_ids")
    if not isinstance(ids, list) or not ids:
        raise OpRejected(
            "invalid", _("restore_tunes requires a non-empty record_ids list.")
        )
    cur.execute(
        "SELECT session_instance_tune_id, tune_id FROM session_instance_tune "
        "WHERE session_instance_id = %s AND session_instance_tune_id = ANY(%s) "
        "AND record_type = 'tune' AND deleted = TRUE ORDER BY order_position",
        (session_instance_id, ids),
    )
    rows = cur.fetchall()
    target_ids = [r[0] for r in rows]
    for rid in target_ids:
        save_to_history(cur, "session_instance_tune", "UPDATE", rid, user_id=user_id)
    if target_ids:
        cur.execute(
            "UPDATE session_instance_tune SET deleted = FALSE, last_modified_user_id = %s "
            "WHERE session_instance_tune_id = ANY(%s)",
            (user_id, target_ids),
        )
        for rid in target_ids:
            _rekey_if_collided(cur, session_instance_id, rid)
        # The delete may have un-enrolled these tunes (spec 045); putting the play
        # back puts the repertoire row back, so undo is a true round trip.
        session_id = _session_id_of(cur, session_instance_id)
        for tune_id in {r[1] for r in rows if r[1]}:
            _enroll_session_tune(cur, session_id, tune_id, user_id)
    return {"records": [_reselect(cur, rid) for rid in target_ids]}


def _rekey_if_collided(cur, session_instance_id, record_id):
    """If another live row holds this (just restored) row's key, move this row to
    just before it: between the nearest live key below and the shared key."""
    cur.execute(
        "SELECT order_position FROM session_instance_tune WHERE session_instance_tune_id = %s",
        (record_id,),
    )
    pos = cur.fetchone()[0]
    cur.execute(
        "SELECT 1 FROM session_instance_tune WHERE session_instance_id = %s AND deleted = FALSE "
        "AND order_position = %s AND session_instance_tune_id <> %s LIMIT 1",
        (session_instance_id, pos, record_id),
    )
    if cur.fetchone() is None:
        return
    cur.execute(
        "SELECT MAX(order_position) FROM session_instance_tune WHERE session_instance_id = %s "
        "AND deleted = FALSE AND order_position < %s",
        (session_instance_id, pos),
    )
    below = cur.fetchone()[0]
    try:
        new_pos = generate_position_between(below, pos)
    except ValueError:
        # Nothing fits below a key of only 0s; go just after it instead.
        cur.execute(
            "SELECT MIN(order_position) FROM session_instance_tune WHERE session_instance_id = %s "
            "AND deleted = FALSE AND order_position > %s",
            (session_instance_id, pos),
        )
        new_pos = generate_position_between(pos, cur.fetchone()[0])
    cur.execute(
        "UPDATE session_instance_tune SET order_position = %s WHERE session_instance_tune_id = %s",
        (new_pos, record_id),
    )


def _person_brief(cur, person_id):
    cur.execute(
        "SELECT person_id, first_name, last_name FROM person WHERE person_id = %s",
        (person_id,),
    )
    row = cur.fetchone()
    if not row:
        return {"person_id": person_id}
    return {
        "person_id": row[0],
        "first_name": row[1],
        "last_name": row[2],
        "display_name": f"{row[1]} {row[2]}".strip(),
    }


# Attendance ops (§C). These reuse the existing DB helpers, which manage their own
# transaction AND the active_session_manager side effects, so the attendance write
# commits before this op's feed event (acceptable for metadata; a missed event is
# self-healing on the next bootstrap). op_id still guards against double-apply.
def _handle_attendance_add(cur, session_instance_id, data, user_id):
    person_id = data.get("person_id")
    if person_id is None:
        raise OpRejected("invalid", _("attendance_add requires person_id."))
    attendance = data.get("attendance", "yes")
    comment = data.get("comment", "")
    ok, message, action = db_check_in_person(
        session_instance_id, person_id, attendance, comment, user_id=user_id
    )
    if not ok:
        raise OpRejected("attendance_failed", message)
    return {
        "attendance": attendance,
        "comment": comment,
        "action": action,
        "person": _person_brief(cur, person_id),
    }


def _handle_attendance_remove(cur, session_instance_id, data, user_id):
    person_id = data.get("person_id")
    if person_id is None:
        raise OpRejected("invalid", _("attendance_remove requires person_id."))
    person = _person_brief(cur, person_id)  # capture name before the row goes
    ok, message, _prev = db_remove_person_attendance(
        session_instance_id, person_id, user_id=user_id
    )
    if not ok:
        raise OpRejected("attendance_failed", message)
    return {"removed": True, "person": person}


def _handle_attendance_create_person(cur, session_instance_id, data, user_id):
    first = (data.get("first_name") or "").strip()
    last = (data.get("last_name") or "").strip()
    if not first:
        raise OpRejected("invalid", _("attendance_create_person requires first_name."))
    ok, message, person_id, display_name = db_create_person_with_instruments(
        first,
        last,
        email=data.get("email"),
        instruments=data.get("instruments"),
        user_id=user_id,
    )
    if not ok:
        raise OpRejected("create_failed", message)
    attendance = data.get("attendance", "yes")
    db_check_in_person(
        session_instance_id,
        person_id,
        attendance,
        data.get("comment", ""),
        user_id=user_id,
    )
    return {
        "created": True,
        "attendance": attendance,
        "person": {
            "person_id": person_id,
            "first_name": first,
            "last_name": last,
            "display_name": display_name,
        },
    }


HANDLERS = {
    "add_tune": _handle_add_tune,
    "attendance_add": _handle_attendance_add,
    "attendance_remove": _handle_attendance_remove,
    "attendance_create_person": _handle_attendance_create_person,
    "remove_tune": _handle_remove_tune,
    "move_tunes": _handle_move_tunes,
    "remove_tunes": _handle_remove_tunes,
    "restore_tunes": _handle_restore_tunes,
    "change_tune": _handle_change_tune,
    "set_confidence": _handle_set_confidence,
    "attribute_set_starter": _handle_attribute_set_starter,
    "set_break": _handle_set_break,
    "edit_notes": _handle_edit_notes,
    "set_date": _handle_set_date,
    "set_name": _handle_set_name,
    "mark_complete": _handle_mark_complete,
    "mark_incomplete": _handle_mark_incomplete,
    "set_cancelled": _handle_set_cancelled,
}


# --- Endpoints ------------------------------------------------------------


def _people_ops_blocked(cur, session_instance_id):
    """Which people ops this session refuses (spec 039), as {op_type: message}.

    attendance_* need track_attendance; attribute_set_starter needs track_set_starters
    (which itself requires attendance, per the CHECK). Reads the session's flags via the
    instance — one small indexed lookup per op, in the same txn.
    """
    cur.execute(
        """
        SELECT s.track_attendance, s.track_set_starters
        FROM session_instance si
        JOIN session s ON s.session_id = si.session_id
        WHERE si.session_instance_id = %s
        """,
        (session_instance_id,),
    )
    row = cur.fetchone()
    if not row:
        return {}
    track_attendance, track_set_starters = row
    blocked = {}
    if not track_attendance:
        msg = _("This session isn't tracking attendance.")
        blocked["attendance_add"] = msg
        blocked["attendance_remove"] = msg
        blocked["attendance_create_person"] = msg
    if not track_set_starters:
        blocked["attribute_set_starter"] = _(
            "This session isn't tracking set starters."
        )
    return blocked


def apply_live_op(cur, session_instance_id, op_type, data, user_id, op_id=None):
    """Run one op against an OPEN transaction: mutate, append its session_event row,
    NOTIFY. Returns (event_id, event_op_type, payload); raises OpRejected.

    This is the body of `live_op` without the HTTP: the recording segmenter calls it
    (spec 050 "Logging while segmenting") to log a tune and place its segment in ONE
    transaction, so the live screens see the new row and the log and the audio can't
    disagree. The caller owns BEGIN/COMMIT/ROLLBACK and any idempotency check;
    `op_id` may be None, which the event row allows.
    """
    handler = HANDLERS.get(op_type)
    if handler is None:
        raise OpRejected("invalid", _("unknown op_type '%(op_type)s'", op_type=op_type))
    payload = handler(cur, session_instance_id, data, user_id)

    # Stamp the actor (person, per §D) so observers can render "Sarah added …"
    # notices and, later, attribution colors. user_id is the audit fact; the
    # person is what the UI shows.
    payload["actor"] = {
        "person_id": getattr(current_user, "person_id", None),
        "name": _display_name(
            getattr(current_user, "first_name", None),
            getattr(current_user, "last_name", None),
        )
        or "",
    }

    # A handler may emit a different event type than the client requested
    # (e.g. add_tune that collapsed into a server-generated `corroborate`, §H30).
    event_op_type = payload.pop("_op_type", op_type)

    # Carry op_id in the event payload (not just the column) so the SSE echo lets the
    # ORIGINATING client reconcile this op against its optimistic row and replace it
    # immediately — instead of leaving a duplicate until the (possibly slow) POST ack
    # lands. Other clients simply don't have this op_id pending, so they just apply it.
    payload["op_id"] = op_id

    # Feed write (same txn) + NOTIFY. Truth and feed cannot diverge (§B). A
    # UniqueViolation on op_id propagates to the caller (live_op turns it into
    # "the concurrent retry won").
    cur.execute(
        """
        INSERT INTO session_event (session_instance_id, op_type, payload, op_id, created_by_user_id)
        VALUES (%s, %s, %s, %s, %s) RETURNING event_id
        """,
        (session_instance_id, event_op_type, json.dumps(payload), op_id, user_id),
    )
    event_id = cur.fetchone()[0]
    # Claim this instance for the live editor (one-way lock): once a live op lands,
    # the legacy editor is read-only for it (spec 024 beta rollout). No-op after the
    # first claim; an admin can reset logging_mode back to 'legacy'.
    cur.execute(
        "UPDATE session_instance SET logging_mode = 'live' WHERE session_instance_id = %s AND logging_mode <> 'live'",
        (session_instance_id,),
    )
    cur.execute(
        "SELECT pg_notify(%s, %s)",
        (LIVE_EVENT_CHANNEL, f"{session_instance_id}:{event_id}"),
    )
    return event_id, event_op_type, payload


@api_login_required
def live_op(session_instance_id):
    """Generic op endpoint: dispatch by op_type, one atomic txn, idempotent by op_id."""
    data = request.get_json(silent=True) or {}
    op_type = data.get("op_type")
    op_id = data.get("op_id")
    if op_type not in HANDLERS:
        return (
            jsonify(
                {
                    "success": False,
                    "error": _("unknown op_type '%(op_type)s'", op_type=op_type),
                }
            ),
            400,
        )
    if op_id is not None:
        try:
            op_id = str(uuid.UUID(str(op_id)))  # normalize/validate
        except ValueError:
            return jsonify({"success": False, "error": _("op_id must be a UUID")}), 400

    user_id = get_current_user_id()
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute("BEGIN")
        if not _instance_exists(cur, session_instance_id):
            cur.execute("ROLLBACK")
            return (
                jsonify({"success": False, "error": _("Session instance not found")}),
                404,
            )

        # People-tracking may be off for this session (spec 039). Refuse the ops rather
        # than only hiding their UI — a stale client, a queued offline op, or a direct
        # POST must not slip a check-in or a set-starter into a session that has turned
        # those off. Set-starters require attendance, so the attendance flag gates both.
        blocked = _people_ops_blocked(cur, session_instance_id)
        if op_type in blocked:
            cur.execute("ROLLBACK")
            return jsonify(
                {
                    "success": False,
                    "rejected": True,
                    "reason": "people_tracking_off",
                    "message": blocked[op_type],
                    "op_id": op_id,
                    "op_type": op_type,
                }
            )

        # Idempotency fast path: a known op_id returns its cached ack (§C).
        if op_id is not None:
            cur.execute(
                "SELECT event_id, op_type, payload FROM session_event WHERE op_id = %s",
                (op_id,),
            )
            existing = cur.fetchone()
            if existing:
                cur.execute("ROLLBACK")
                return jsonify(
                    {
                        "success": True,
                        "duplicate": True,
                        "event_id": existing[0],
                        "op_id": op_id,
                        "op_type": existing[1],
                        **existing[2],
                    }
                )

        try:
            event_id, event_op_type, payload = apply_live_op(
                cur, session_instance_id, op_type, data, user_id, op_id
            )
        except OpRejected as r:
            cur.execute("ROLLBACK")
            return jsonify(
                {
                    "success": False,
                    "rejected": True,
                    "reason": r.reason,
                    "message": r.message,
                    "op_id": op_id,
                    "op_type": op_type,
                }
            )
        except psycopg2.errors.UniqueViolation:
            # Concurrent retry of the same op_id won the race; discard ours, return theirs.
            cur.execute("ROLLBACK")
            cur.execute(
                "SELECT event_id, op_type, payload FROM session_event WHERE op_id = %s",
                (op_id,),
            )
            row = cur.fetchone()
            if row:
                return jsonify(
                    {
                        "success": True,
                        "duplicate": True,
                        "event_id": row[0],
                        "op_id": op_id,
                        "op_type": row[1],
                        **row[2],
                    }
                )
            raise
        cur.execute("COMMIT")

        return jsonify(
            {
                "success": True,
                "event_id": event_id,
                "op_id": op_id,
                "op_type": event_op_type,
                **payload,
            }
        )
    except Exception as e:
        try:
            cur.execute("ROLLBACK")
        except Exception:
            pass
        return jsonify({"success": False, "error": str(e)}), 500
    finally:
        conn.close()


@api_login_required
def live_tune_detail(session_instance_id, tune_id):
    """Detail for the tune-info drawer (spec 021 §18): catalog info + real stats."""
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
            (session_instance_id,),
        )
        srow = cur.fetchone()
        if not srow:
            return (
                jsonify({"success": False, "error": _("Session instance not found")}),
                404,
            )
        session_id = srow[0]

        cur.execute(
            "SELECT name, tune_type, tunebook_count_cached FROM tune WHERE tune_id = %s",
            (tune_id,),
        )
        t = cur.fetchone()
        if not t:
            return jsonify({"success": False, "error": _("Tune not found")}), 404

        cur.execute(
            """
            SELECT COUNT(*) FROM session_instance_tune sit
            JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
            WHERE si.session_id = %s AND sit.tune_id = %s AND sit.record_type = 'tune' AND sit.deleted = FALSE
            """,
            (session_id, tune_id),
        )
        played_here = cur.fetchone()[0]

        cur.execute(
            "SELECT COUNT(*) FROM session_instance_tune WHERE tune_id = %s AND record_type = 'tune' AND deleted = FALSE",
            (tune_id,),
        )
        played_global = cur.fetchone()[0]

        cur.execute(
            """
            SELECT DISTINCT si.date FROM session_instance_tune sit
            JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
            WHERE si.session_id = %s AND sit.tune_id = %s AND sit.record_type = 'tune' AND sit.deleted = FALSE
            ORDER BY si.date DESC LIMIT 6
            """,
            (session_id, tune_id),
        )
        dates = [str(r[0]) for r in cur.fetchall()]

        return jsonify(
            {
                "success": True,
                "tune_id": tune_id,
                "name": t[0],
                "tune_type": t[1],
                "tunebook_count": t[2],
                "played_here": played_here,
                "played_global": played_global,
                "dates": dates,
            }
        )
    finally:
        conn.close()


def _disambiguate(people):
    """Append (#id) to any display names shared by >1 person."""
    seen = {}
    for pp in people:
        seen.setdefault(pp["display_name"], []).append(pp)
    for dn, group in seen.items():
        if len(group) > 1:
            for pp in group:
                pp["display_name"] = f"{dn} (#{pp['person_id']})"
    return people


@api_login_required
def live_people(session_instance_id):
    """This session's whole roster, with tonight's check-in flags (spec 034).

    ONE fetch drives the entire PersonPicker. There is deliberately no companion search
    endpoint: since 034 there is no global person search anywhere, so the picker's entire
    universe IS this session's roster -- a list small enough to hold client-side and filter
    with zero latency (and offline). `live_people_search`, which used to ILIKE across every
    active person in the database, is gone: it let anyone type three letters and enumerate
    people from sessions they have nothing to do with.

    Each row carries what the picker's tiers need:
      attending  -- checked in tonight            -> tier 1
      archived   -- hidden from the default list, but STILL RETURNED so typing finds them.
                    Never omit these: a member back for one night who can't be found is a
                    member someone re-creates as a duplicate person.
      recent_attendance_count -- computed regular-ness; orders tier 2.

    Anyone checked in tonight is included even if they somehow have no roster row.
    """
    from serializers import load_session_people

    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
            (session_instance_id,),
        )
        row = cur.fetchone()
        if not row:
            return (
                jsonify({"success": False, "message": _("Session instance not found")}),
                404,
            )
        session_id = row[0]

        people = load_session_people(conn, session_id, instance_id=session_instance_id)

        # Safety net: an attendee with no session_person row (legacy data) must still show.
        known = {p["person_id"] for p in people}
        cur.execute(
            """
            SELECT p.person_id, p.first_name, p.last_name
            FROM person p
            JOIN session_instance_person sip ON p.person_id = sip.person_id
            WHERE sip.session_instance_id = %s AND sip.attendance = 'yes'
            """,
            (session_instance_id,),
        )
        for pid, first, last in cur.fetchall():
            if pid not in known:
                people.append(
                    {
                        "person_id": pid,
                        "first_name": first,
                        "last_name": last,
                        "display_name": f"{first or ''} {last or ''}".strip()
                        or f"#{pid}",
                        "instruments": [],
                        "relationship": "visitor",
                        "confirmed": False,
                        "archived": False,
                        "attending": True,
                        "attendance_count": 0,
                        "recent_attendance_count": 0,
                    }
                )

        # Full names here on purpose: since 034/039 the People features are gated by
        # confirmation + per-session flags, so the picker no longer soft-privatizes to
        # "First L". Attribution surfaces (started_by_name / logged_by) still abbreviate.
        for pp in people:
            pp["display_name"] = pp["display_name"] or f"#{pp['person_id']}"

        return jsonify({"success": True, "people": _disambiguate(people)})
    finally:
        conn.close()


# Default meter per tune type, so the incipit ABC bars correctly for abcjs (§D deep search).
_TYPE_METER = {
    "Jig": "6/8",
    "Slip Jig": "9/8",
    "Hop Jig": "9/8",
    "Reel": "4/4",
    "Hornpipe": "4/4",
    "Barndance": "4/4",
    "Strathspey": "4/4",
    "Polka": "2/4",
    "Slide": "12/8",
    "Waltz": "3/4",
    "Mazurka": "3/4",
    "March": "4/4",
    "Three-Two": "3/2",
    "Set Dance": "4/4",
    "Air": "4/4",
}


def _wrap_abc(notes, key, tune_type):
    """Wrap bare ABC notes with the headers the renderer needs."""
    notes = (notes or "").strip()
    if not notes:
        return None
    if notes.startswith("X:"):
        return notes
    meter = _TYPE_METER.get(tune_type, "4/4")
    return f"X:1\nM:{meter}\nL:1/8\nK:{key or 'D'}\n{notes}"


def _ensure_incipit(cur, tune_id, want_full=False):
    """Return the cached incipit image (base64), rendering it from ABC via the
    abc-renderer service and caching it if missing (notation is always the service's
    job — the app never renders client-side). Optionally also render+cache the full
    image (for the drawer's incipit/full toggle). None if there's no ABC to render."""
    cur.execute(
        """
        SELECT ts.setting_id, ts.key, ts.incipit_abc, ts.abc, ts.incipit_image, ts.image, t.tune_type
        FROM tune_setting ts JOIN tune t ON t.tune_id = ts.tune_id
        WHERE ts.tune_id = %s ORDER BY (ts.incipit_image IS NULL), ts.setting_id LIMIT 1
        """,
        (tune_id,),
    )
    row = cur.fetchone()
    if not row:
        return None
    setting_id, key, incipit_abc, abc, incipit_image, image, tune_type = row
    need_inc = incipit_image is None
    need_full = want_full and image is None
    if not need_inc and not need_full:
        return bytea_to_base64(incipit_image)

    inc_text = (incipit_abc or "").strip() or (
        extract_abc_incipit(abc, tune_type) if abc else ""
    )
    inc_png = None
    if need_inc and inc_text:
        inc_png = render_abc_to_png(
            _wrap_abc(inc_text, key, tune_type), is_incipit=True
        )
    full_png = None
    if need_full and abc:
        full_png = render_abc_to_png(_wrap_abc(abc, key, tune_type), is_incipit=False)

    sets, params = [], []
    if inc_png:
        sets.append("incipit_image = %s")
        params.append(psycopg2.Binary(inc_png))
    if full_png:
        sets.append("image = %s")
        params.append(psycopg2.Binary(full_png))
    if sets:
        sets.append("cache_updated_date = (NOW() AT TIME ZONE 'UTC')")
        params.append(setting_id)
        cur.execute(
            f"UPDATE tune_setting SET {', '.join(sets)} WHERE setting_id = %s", params
        )

    if inc_png:
        import base64

        return base64.b64encode(inc_png).decode()
    return bytea_to_base64(incipit_image)


def _parse_deep_search_args():
    """Shared query-string parsing for the deep catalog search (live + My Tunes)."""
    q = normalize_quotes((request.args.get("q") or "").strip())
    tune_type = (request.args.get("type") or "").strip() or None
    prefer_type = (request.args.get("prefer_type") or "").strip() or None
    mode = (request.args.get("mode") or "").strip().lower()
    if mode not in ("name", "abc", "mixed"):
        mode = "mixed"
    try:
        limit = min(40, max(1, int(request.args.get("limit", 25))))
    except (ValueError, TypeError):
        limit = 25
    return q, tune_type, prefer_type, mode, limit


def _your_session_defaults(cur, person_id, tune_ids):
    """What a session of yours already says about each tune: its own name, setting and
    key (session_tune), for your tunebook's add to start from. Of several sessions,
    the one you've been to most often, then most recently, then first by name. Only
    tunes with an override of some kind; {tune_id: {...}}."""
    if not person_id or not tune_ids:
        return {}
    cur.execute(
        """
        SELECT DISTINCT ON (st.tune_id)
               st.tune_id, s.name, s.path, st.alias, st.setting_id, st.key, ts.incipit_image
        FROM session_tune st
        JOIN session s ON s.session_id = st.session_id
        JOIN session_person sp ON sp.session_id = st.session_id
             AND sp.person_id = %s AND sp.archived = FALSE
        LEFT JOIN tune_setting ts ON ts.setting_id = st.setting_id
        LEFT JOIN (
            SELECT si.session_id, COUNT(*) AS n, MAX(si.date) AS last
            FROM session_instance_person sip
            JOIN session_instance si ON si.session_instance_id = sip.session_instance_id
            WHERE sip.person_id = %s AND sip.attendance = 'yes'
            GROUP BY si.session_id
        ) a ON a.session_id = st.session_id
        WHERE st.tune_id = ANY(%s)
          AND (st.alias IS NOT NULL OR st.setting_id IS NOT NULL OR st.key IS NOT NULL)
        ORDER BY st.tune_id, COALESCE(a.n, 0) DESC, a.last DESC NULLS LAST, s.name ASC
        """,
        (person_id, person_id, list(tune_ids)),
    )
    return {
        r[0]: {
            "session_name": r[1],
            "session_path": r[2],
            "alias": r[3],
            "setting_id": r[4],
            "key": r[5],
            # The setting's opening bars, when drawn before; else the card asks for them.
            "incipit_image": bytea_to_base64(r[6]) if r[6] else None,
        }
        for r in cur.fetchall()
    }


def _personal_names(cur, person_id, tune_ids):
    """What you call each tune in your own tunebook (person_tune.name_alias);
    {tune_id: name}, only the tunes you have named."""
    if not person_id or not tune_ids:
        return {}
    cur.execute(
        """
        SELECT tune_id, name_alias FROM person_tune
        WHERE person_id = %s AND tune_id = ANY(%s)
          AND name_alias IS NOT NULL AND name_alias <> ''
        """,
        (person_id, list(tune_ids)),
    )
    return dict(cur.fetchall())


def _name_rows(
    cur, person_id, rows, catalogue, this_session=None, matched=None, defaults=None
):
    """Give each row dict its display_name and other_names (tune_names.display_names):
    your own name for the tune leads, then the session's, then the catalogue's, the
    rest beside it. `catalogue`, `this_session` and `matched` read a row; `defaults`
    is _your_session_defaults for these tunes when the caller has it already."""
    ids = [r["tune_id"] for r in rows if r.get("tune_id")]
    personal = _personal_names(cur, person_id, ids)
    if defaults is None:
        defaults = _your_session_defaults(cur, person_id, ids)
    for r in rows:
        tid = r.get("tune_id")
        d = (defaults.get(tid) or {}) if tid else {}
        r["display_name"], r["other_names"] = display_names(
            catalogue(r),
            personal=personal.get(tid) if tid else None,
            this_session=this_session(r) if this_session else None,
            your_session=d.get("alias"),
            matched=matched(r) if matched else None,
        )


def _deep_search_core(
    cur,
    q,
    tune_type,
    prefer_type,
    mode,
    limit,
    person_id,
    session_id=None,
    on_list_last=False,
    in_session_last=False,
):
    """The deep catalog search shared by the live screen and the Add-to-My-Tunes pane.

    Modes (`mode=`): `mixed` (default) blends name + ABC-notation matches into one
    ranked list (name matches first, then ABC-only); `name` and `abc` narrow to a
    single kind (the modal's filter tabs). In `mixed`, the ABC clause only joins in
    when the query is ABC-friendly (note letters / digits only) — ordinary name
    queries are unaffected.
    `type` is a hard tune-type filter (the popout); `prefer_type` is a soft sort
    preference so matching-type tunes sort first. q may be empty to browse by
    type/popularity.

    session_id scopes the "in this session" / "played here" card fields; without a
    session (My Tunes) they are constant FALSE/0. With a session, the ranking is the
    composer's: after the set's type and an exact hit, the tunes THIS session plays
    most come first, then how the name matched (prefix before substring), then global
    popularity -- "maggie" is Drowsy Maggie at a session that plays it every week,
    not whichever Maggie the world likes best. Session aliases match too, so a tune
    the session calls by its own name is found by that name. on_list_last pushes tunes already
    on the person's list to the bottom of the ranking (the My Tunes add pane dims
    them — they're addable-again noise there, not targets); in_session_last does the
    same for tunes already in the session's repertoire (the session-tunes add pane).
    Either must be part of the SQL ORDER BY so fresh tunes fill the LIMIT window first.
    """
    # Which sub-searches apply. `abc_search_terms` owns the whole "is this notation, and
    # what does it match?" decision (database.py) -- the same rules the plain tune search,
    # the abc-filter endpoint and the browser all use, so a query behaves identically
    # wherever it is typed. The explicit `abc` filter tab forces notation search on
    # whatever was typed; `mixed` blends it in only for note-shaped queries.
    use_name = bool(q) and mode in ("name", "mixed")
    use_abc, abc_pattern = abc_search_terms(q, mode)

    _nm = f"LOWER(unaccent({normalize_quotes_sql('t.name')}))"
    # Notation matches through the indexed abc_search_key (grace notes, chord symbols and
    # whitespace dropped on both sides), so "fdd cAA | B" finds a tune whose body contains
    # "fdd cAA|BAG..." ("My Darling Asleep").
    _abc_exists = ABC_MATCH_SQL

    # SELECT-clause params first (subqueries + type_pref), then abc_only, then rank,
    # then WHERE, then LIMIT — matching the textual order of %s placeholders below.
    # The session's own name for the tune (session_tune.alias) is a second name to
    # match and rank on. Joined once; the alias is NULL without a session.
    _al = f"LOWER(unaccent({normalize_quotes_sql('st.alias')}))"
    # Every name your sessions use for a tune (session_tune.alias and the extra
    # session_tune_alias rows), for matching and for "also known as": the CTE below.
    _ya = f"LOWER(unaccent({normalize_quotes_sql('ya.alias')}))"
    your_aliases_sql = """
        WITH ya AS (
            SELECT yst.tune_id, yst.alias FROM session_tune yst
            JOIN session_person sp ON sp.session_id = yst.session_id AND sp.person_id = %s AND sp.archived = FALSE
            WHERE yst.alias IS NOT NULL AND yst.alias <> ''
            UNION
            SELECT sta.tune_id, sta.alias FROM session_tune_alias sta
            JOIN session_person sp ON sp.session_id = sta.session_id AND sp.person_id = %s AND sp.archived = FALSE
        )
    """
    join_sql = ""
    join_params = []
    # The CTE's two viewers, then on_list and in_your_sessions (the viewer again).
    params = [person_id, person_id, person_id, person_id]
    if session_id is not None:
        join_sql = (
            "LEFT JOIN session_tune st ON st.session_id = %s AND st.tune_id = t.tune_id"
        )
        join_params = [session_id]
        in_session_sql = "(st.session_id IS NOT NULL)"
        this_alias_sql = "st.alias"
        played_here_sql = """(SELECT COUNT(*) FROM session_instance_tune sit
                      JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
                      WHERE si.session_id = %s AND sit.tune_id = t.tune_id
                        AND sit.record_type = 'tune' AND sit.deleted = FALSE)"""
        params += [session_id]
    else:
        in_session_sql = "FALSE"
        this_alias_sql = "NULL"
        played_here_sql = "0"
    params.append(prefer_type)

    # A name test that also accepts any name your sessions use for the tune, and the
    # scoped session's alias (when there is one).
    def name_like(pattern_placeholder="%s"):
        your = f"EXISTS (SELECT 1 FROM ya WHERE ya.tune_id = t.tune_id AND {_ya} LIKE LOWER(unaccent({pattern_placeholder})))"
        if session_id is None:
            return f"({_nm} LIKE LOWER(unaccent({pattern_placeholder})) OR {your})"
        return f"({_nm} LIKE LOWER(unaccent({pattern_placeholder})) OR {_al} LIKE LOWER(unaccent({pattern_placeholder})) OR {your})"

    def name_eq():
        your = f"EXISTS (SELECT 1 FROM ya WHERE ya.tune_id = t.tune_id AND {_ya} = LOWER(unaccent(%s)))"
        if session_id is None:
            return f"({_nm} = LOWER(unaccent(%s)) OR {your})"
        return f"({_nm} = LOWER(unaccent(%s)) OR {_al} = LOWER(unaccent(%s)) OR {your})"

    # How many %s each of the two helpers consumes.
    n_like = 2 if session_id is None else 3

    # The name of your sessions' that matched, when the search found the tune by it
    # rather than by its catalogue name (the card says "also known as").
    if use_name:
        matched_alias_sql = f"""CASE WHEN {_nm} LIKE LOWER(unaccent(%s)) THEN NULL ELSE
            (SELECT ya.alias FROM ya WHERE ya.tune_id = t.tune_id AND {_ya} LIKE LOWER(unaccent(%s)) LIMIT 1) END"""
        params += [f"%{q}%", f"%{q}%"]
    else:
        matched_alias_sql = "NULL"

    # abc_only flag: row matched notation but NOT name (so the card can badge it).
    if use_abc and use_name:
        abc_only_sql = f"({_abc_exists} AND NOT {name_like()})"
        params += [abc_pattern] + [f"%{q}%"] * n_like
    elif use_abc:  # abc-only mode: every match is a notation match
        abc_only_sql = "TRUE"
    else:
        abc_only_sql = "FALSE"

    # rank: how the NAME matched -- exact, prefix, substring; ELSE 4 = notation-only
    # rows, which always sort after every name hit.
    #
    # The order is the composer's quick type-ahead, not a dictionary's: the set's
    # type first, an exact hit next, then the tunes this session actually plays
    # (most-played first), then prefix before substring, then the world's
    # popularity, then the name. Without a session played_here is 0 everywhere and
    # this collapses to type, rank, popularity -- the My Tunes ordering as before.
    order_prefix = ("on_list, " if on_list_last else "") + (
        "in_session, " if in_session_last else ""
    )
    # Ordered OUTSIDE the select (see the subquery below) so the computed columns
    # can be used in expressions; Postgres only allows bare aliases in ORDER BY.
    ranked_order = (
        f"{order_prefix}type_pref, (rank = 4), (rank <> 1), played_here DESC, rank, "
        "tunebook_count_cached DESC NULLS LAST, name"
    )
    if use_name and use_abc:
        rank = f"""CASE WHEN {name_eq()} THEN 1
                       WHEN {name_like()} THEN 2
                       WHEN {name_like()} THEN 3 ELSE 4 END"""
        params += [q] * n_like + [f"{q}%"] * n_like + [f"%{q}%"] * n_like
        order = ranked_order
    elif use_name:
        rank = f"""CASE WHEN {name_eq()} THEN 1
                       WHEN {name_like()} THEN 2 ELSE 3 END"""
        params += [q] * n_like + [f"{q}%"] * n_like
        order = ranked_order
    else:
        rank = "0"
        order = f"{order_prefix}type_pref, played_here DESC, tunebook_count_cached DESC NULLS LAST, name"

    # Textual order of placeholders: SELECT clause (above), then the JOIN, then WHERE.
    params += join_params

    where = ["t.redirect_to_tune_id IS NULL"]
    clauses = []
    if use_name:
        clauses.append(name_like())
        params += [f"%{q}%"] * n_like
    if use_abc:
        clauses.append(_abc_exists)
        params.append(abc_pattern)
    if clauses:
        where.append("(" + " OR ".join(clauses) + ")")
    if tune_type:
        where.append("t.tune_type = %s")
        params.append(tune_type)
    params.append(limit)

    sql = f"""
        {your_aliases_sql}
        SELECT * FROM (
            SELECT t.tune_id, t.name, t.tune_type, t.tunebook_count_cached,
                   EXISTS(SELECT 1 FROM person_tune pt WHERE pt.tune_id = t.tune_id AND pt.person_id = %s) AS on_list,
                   EXISTS(SELECT 1 FROM session_tune yst
                          JOIN session_person sp ON sp.session_id = yst.session_id
                          WHERE sp.person_id = %s AND sp.archived = FALSE AND yst.tune_id = t.tune_id) AS in_your_sessions,
                   {in_session_sql} AS in_session,
                   {played_here_sql} AS played_here,
                   CASE WHEN t.tune_type = %s THEN 0 ELSE 1 END AS type_pref,
                   {matched_alias_sql} AS matched_alias,
                   {abc_only_sql} AS abc_only,
                   {rank} AS rank,
                   {this_alias_sql} AS this_alias
            FROM tune t
            {join_sql}
            WHERE {' AND '.join(where)}
        ) ranked
        ORDER BY {order}
        LIMIT %s
    """
    cur.execute(sql, params)
    rows = cur.fetchall()

    results = [
        {
            "tune_id": r[0],
            "name": r[1],
            "tune_type": r[2],
            "tunebook_count": r[3],
            "on_list": r[4],
            # In the repertoire of a session you belong to (your tunebook's add
            # shows it: there, on_list is the dimming).
            "in_your_sessions": r[5],
            "in_session": r[6],
            "played_here": r[7],
            # The name of yours it was found by, when not its catalogue name.
            "matched_alias": r[9],
            "abc_only": bool(r[10]),
            # The scoped session's own name for it, for the title; not sent.
            "_this_alias": r[12],
        }
        for r in rows
    ]
    # What a session of yours already says about each tune: its name for it, and the
    # setting and key it plays. Every card shows these first.
    defaults = _your_session_defaults(cur, person_id, [r["tune_id"] for r in results])
    for r in results:
        r["session_defaults"] = defaults.get(r["tune_id"])
    # The card's title and the names beside it: yours, the session's, the catalogue's.
    _name_rows(
        cur,
        person_id,
        results,
        catalogue=lambda r: r["name"],
        this_session=lambda r: r.pop("_this_alias"),
        matched=lambda r: r["matched_alias"],
        defaults=defaults,
    )

    # one pass for the cached incipit IMAGE + whether the tune is renderable (has
    # ABC). Notation is rendered server-side by the abc-renderer service; the card
    # shows the cached image inline, or lazily asks the incipit endpoint to render
    # + cache it (no client-side rendering). With a session scope, the SESSION'S
    # preferred setting wins among the cached images (spec 032) — the notation on
    # the card is the one this session actually plays.
    if results:
        ids = [r["tune_id"] for r in results]
        if session_id is not None:
            cur.execute(
                """
                SELECT DISTINCT ON (ts.tune_id) ts.tune_id, ts.incipit_image,
                       ((ts.incipit_abc IS NOT NULL AND ts.incipit_abc <> '') OR ts.abc IS NOT NULL) AS can_render
                FROM tune_setting ts
                LEFT JOIN session_tune st ON st.session_id = %s AND st.tune_id = ts.tune_id
                WHERE ts.tune_id = ANY(%s)
                ORDER BY ts.tune_id, (ts.incipit_image IS NULL),
                         (ts.setting_id = st.setting_id) DESC NULLS LAST, ts.setting_id
                """,
                (session_id, ids),
            )
        else:
            cur.execute(
                """
                SELECT DISTINCT ON (tune_id) tune_id, incipit_image,
                       ((incipit_abc IS NOT NULL AND incipit_abc <> '') OR abc IS NOT NULL) AS can_render
                FROM tune_setting WHERE tune_id = ANY(%s)
                ORDER BY tune_id, (incipit_image IS NULL), setting_id
                """,
                (ids,),
            )
        settings = {row[0]: row for row in cur.fetchall()}
        for r in results:
            s = settings.get(r["tune_id"])
            r["incipit_image"] = bytea_to_base64(s[1]) if (s and s[1]) else None
            r["can_render"] = bool(s[2]) if s else False

    return results


def _session_id_by_path(cur, session_path):
    cur.execute("SELECT session_id FROM session WHERE path = %s", (session_path,))
    row = cur.fetchone()
    return row[0] if row else None


@api_login_required
def live_match(session_instance_id):
    """Type-ahead + Enter-gate matching for the live screen, IDENTICAL to the legacy
    pill editor (shares `match_tune_core` -> find_matching_tune + wildcard), so a typed
    string resolves the same way in both UIs.

    GET ?q=&prefer_type=&limit= -> {success, matched, exact_match, results:[...]}.
    `prefer_type` is the type of the set being logged into (soft sort preference).
    """
    q = (request.args.get("q") or "").strip()
    prefer_type = (request.args.get("prefer_type") or "").strip() or None
    try:
        limit = min(20, max(1, int(request.args.get("limit", 8))))
    except (ValueError, TypeError):
        limit = 8
    if len(q) < 2:
        return jsonify(
            {"success": True, "matched": False, "exact_match": False, "results": []}
        )

    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
            (session_instance_id,),
        )
        srow = cur.fetchone()
        if not srow:
            return (
                jsonify({"success": False, "error": _("Session instance not found")}),
                404,
            )
        result = match_tune_core(cur, srow[0], q, prefer_type, limit)
        _personalize_match_rows(cur, result["results"])
        return jsonify({"success": True, **result})
    finally:
        conn.close()


def _personalize_match_rows(cur, rows):
    """The quick matches as you know the tunes: each row gains the catalogue name
    (tune_name is the session's own name when it has one), your_alias (what the
    session of yours that wins the precedence calls it), and the display_name and
    other_names every named row carries."""
    ids = [r["tune_id"] for r in rows if r.get("tune_id")]
    if not ids:
        return
    cur.execute("SELECT tune_id, name FROM tune WHERE tune_id = ANY(%s)", (ids,))
    names = dict(cur.fetchall())
    person_id = (
        getattr(current_user, "person_id", None)
        if current_user.is_authenticated
        else None
    )
    defaults = _your_session_defaults(cur, person_id, ids) if person_id else {}
    for r in rows:
        r["catalogue_name"] = names.get(r["tune_id"], r.get("tune_name"))
        r["your_alias"] = (defaults.get(r["tune_id"]) or {}).get("alias")
    # tune_name is the session's own name when it has one, else the catalogue's.
    _name_rows(
        cur,
        person_id,
        [r for r in rows if r.get("tune_id")],
        catalogue=lambda r: r["catalogue_name"],
        this_session=lambda r: r["tune_name"]
        if r.get("tune_name") != r["catalogue_name"]
        else None,
        defaults=defaults,
    )


def _thesession_search_core(session_id=None, person_id=None):
    """Proxy a tune search to thesession.org (spec 026 "Search on thesession.org"),
    shared by the live screen and the Add-to-My-Tunes pane.

    Online-only, read-only: mirrors the legacy search_sessions_ajax pattern but for
    `tunes/search?q=&format=json`. Runs only on explicit user action (never per keystroke).
    thesession's single `q=` handles both name and ABC/incipit queries; `type=` filters by
    tune type. Each hit carries only id/name/alias/type (no notation or tunebook count), so we
    flag which are already local / already in this session / already on the caller's list,
    letting the client dedup and annotate. Returns {success, results:[{tune_id, name, alias,
    tune_type, url, is_local, in_session, on_list}]}; a network/parse failure returns
    {success: false} (client treats as empty)."""
    q = (request.args.get("q") or "").strip()
    tune_type = (request.args.get("type") or "").strip().lower() or None
    if len(q) < 2:
        return jsonify({"success": True, "results": []})
    try:
        limit = min(30, max(1, int(request.args.get("limit", 20))))
    except (ValueError, TypeError):
        limit = 20

    api_url = (
        f"https://thesession.org/tunes/search?q={quote(q)}&format=json&perpage={limit}"
    )
    if tune_type:
        api_url += f"&type={quote(tune_type)}"
    try:
        resp = requests.get(api_url, timeout=10)
        if resp.status_code != 200:
            return jsonify(
                {
                    "success": False,
                    "error": _(
                        "thesession.org returned %(status)s", status=resp.status_code
                    ),
                }
            )
        data = resp.json()
    except (requests.exceptions.RequestException, ValueError):
        return jsonify({"success": False, "error": _("Could not reach thesession.org")})

    hits = data.get("tunes", []) or []
    ids = [h["id"] for h in hits if isinstance(h.get("id"), int)]

    # One pass to flag which hits we already have locally / in this session / on the list.
    local_ids, session_ids, list_ids = set(), set(), set()
    if ids:
        conn = get_db_connection()
        try:
            cur = conn.cursor()
            cur.execute("SELECT tune_id FROM tune WHERE tune_id = ANY(%s)", (ids,))
            local_ids = {r[0] for r in cur.fetchall()}
            if session_id is not None:
                cur.execute(
                    "SELECT tune_id FROM session_tune WHERE session_id = %s AND tune_id = ANY(%s)",
                    (session_id, ids),
                )
                session_ids = {r[0] for r in cur.fetchall()}
            if person_id is not None:
                cur.execute(
                    "SELECT tune_id FROM person_tune WHERE person_id = %s AND tune_id = ANY(%s)",
                    (person_id, ids),
                )
                list_ids = {r[0] for r in cur.fetchall()}
        finally:
            conn.close()

    # thesession matches per-setting, so one tune can appear several times in a single
    # response (common for ABC queries); keep the first (highest-ranked) occurrence —
    # duplicates would crash the client's keyed result list.
    results = []
    seen = set()
    for h in hits:
        tid = h.get("id")
        if not isinstance(tid, int) or tid in seen:
            continue
        seen.add(tid)
        results.append(
            {
                "tune_id": tid,
                "name": h.get("name"),
                "alias": h.get("alias"),
                "tune_type": (h.get("type") or "").title() or None,
                "url": h.get("url"),
                "is_local": tid in local_ids,
                "in_session": tid in session_ids,
                "on_list": tid in list_ids,
            }
        )
    return jsonify({"success": True, "results": results})


def _incipit_response(tune_id):
    """Render/cache-and-return an incipit image. `?kind=both` also renders the full
    image (drawer toggle). Depends only on the tune, so it takes no scope."""
    kind = (request.args.get("kind") or "").strip().lower()
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        try:
            img = _ensure_incipit(cur, tune_id, want_full=(kind == "both"))
            conn.commit()
        except Exception:
            try:
                conn.rollback()
            except Exception:
                pass
            img = None
        return jsonify({"success": True, "image": img})
    finally:
        conn.close()


# ---------------------------------------------------------------------------
# Tune preview — the deep-search "look before you log" screen (spec: search
# results open a preview with notation/ABC/aliases/stats; the primary action
# there is what used to happen on the card tap). Dual/triple-homed like the
# rest of the search family: live instance, /api/my-tunes, /api/sessions/<path>/tunes.
# ---------------------------------------------------------------------------


def _tune_preview_core(tune_id, session_id=None):
    """Preview data for a LOCAL catalog tune: every setting (ABC + incipit ABC +
    any cached incipit image inline — full images are fetched per setting via the
    setting-image endpoint), session-local aliases when a session scope exists,
    and play stats. Follows a merge redirect to the canonical tune."""
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT name, tune_type, tunebook_count_cached, redirect_to_tune_id FROM tune WHERE tune_id = %s",
            (tune_id,),
        )
        t = cur.fetchone()
        if t and t[3]:
            tune_id = t[3]
            cur.execute(
                "SELECT name, tune_type, tunebook_count_cached, redirect_to_tune_id FROM tune WHERE tune_id = %s",
                (tune_id,),
            )
            t = cur.fetchone()
        if not t:
            return jsonify({"success": False, "error": _("Tune not found")}), 404
        name, tune_type, tunebook_count = t[0], t[1], t[2]

        cur.execute(
            """
            SELECT setting_id, key, abc, incipit_abc, incipit_image
            FROM tune_setting
            WHERE tune_id = %s AND abc IS NOT NULL AND abc <> ''
            ORDER BY setting_id
            """,
            (tune_id,),
        )
        settings = [
            {
                "setting_id": r[0],
                "key": r[1],
                "abc": r[2],
                "incipit_abc": (r[3] or "").strip()
                or extract_abc_incipit(r[2], tune_type),
                "incipit_image": bytea_to_base64(r[4]) if r[4] else None,
            }
            for r in cur.fetchall()
        ]

        # What the VIEWER already has for this tune. Every add surface needs it: the
        # deep search flags on-list results, but a pasted thesession.org link resolves to
        # a synthetic result with no such flag — without this the pane offers to "add" a
        # tune that has been on your list for years (and the add is a no-op 409).
        person_tune = None
        if current_user.is_authenticated and getattr(current_user, "person_id", None):
            cur.execute(
                """
                SELECT person_tune_id, learn_status, setting_id, heard_count
                FROM person_tune WHERE person_id = %s AND tune_id = %s
                """,
                (current_user.person_id, tune_id),
            )
            ptrow = cur.fetchone()
            if ptrow:
                person_tune = {
                    "person_tune_id": ptrow[0],
                    "on_list": True,
                    "learn_status": ptrow[1],
                    "setting_id": ptrow[2],
                    "heard_count": ptrow[3] or 0,
                }

        aliases, played_here, dates = [], 0, []
        session_setting_id, this_alias = None, None
        if session_id is not None:
            cur.execute(
                "SELECT alias, setting_id FROM session_tune WHERE session_id = %s AND tune_id = %s",
                (session_id, tune_id),
            )
            strow = cur.fetchone()
            if strow:
                this_alias = strow[0] or None
                session_setting_id = strow[1]
            cur.execute(
                "SELECT alias FROM session_tune_alias WHERE session_id = %s AND tune_id = %s ORDER BY alias",
                (session_id, tune_id),
            )
            aliases += [r[0] for r in cur.fetchall() if r[0] not in aliases]
            cur.execute(
                """
                SELECT COUNT(*) FROM session_instance_tune sit
                JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
                WHERE si.session_id = %s AND sit.tune_id = %s AND sit.record_type = 'tune' AND sit.deleted = FALSE
                """,
                (session_id, tune_id),
            )
            played_here = cur.fetchone()[0]
            cur.execute(
                """
                SELECT DISTINCT si.date FROM session_instance_tune sit
                JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
                WHERE si.session_id = %s AND sit.tune_id = %s AND sit.record_type = 'tune' AND sit.deleted = FALSE
                ORDER BY si.date DESC LIMIT 3
                """,
                (session_id, tune_id),
            )
            dates = [str(r[0]) for r in cur.fetchall()]

        # Without a session scope (your tunebook's add): what a session of yours already
        # says about the tune, for the pager to land on and the add to start from.
        session_defaults = None
        person_id = (
            current_user.person_id
            if current_user.is_authenticated
            and getattr(current_user, "person_id", None)
            else None
        )
        if person_id:
            session_defaults = _your_session_defaults(cur, person_id, [tune_id]).get(
                tune_id
            )

        # The title as you know the tune, and the other names first in the alias line
        # (the rest of the line is thesession.org's aliases, less any spelling of a
        # name already shown).
        named = {"tune_id": tune_id}
        _name_rows(
            cur,
            person_id,
            [named],
            catalogue=lambda r: name,
            this_session=lambda r: this_alias,
            defaults={tune_id: session_defaults} if session_defaults else {},
        )
        shown = {name_key(named["display_name"])} | {
            name_key(n) for n in named["other_names"]
        }
        aliases = named["other_names"] + [
            a for a in aliases if name_key(a) not in shown
        ]

        return jsonify(
            {
                "success": True,
                "tune_id": tune_id,
                "name": name,
                "display_name": named["display_name"],
                "other_names": named["other_names"],
                "tune_type": tune_type,
                "tunebook_count": tunebook_count,
                "aliases": aliases,
                "played_here": played_here,
                "dates": dates,
                "session_setting_id": session_setting_id,
                "session_defaults": session_defaults,
                "person_tune": person_tune,
                "settings": settings,
            }
        )
    finally:
        conn.close()


def _ensure_setting_image(cur, setting_id, kind):
    """Render/cache/return the incipit or full notation PNG (base64) for ONE
    specific setting — _ensure_incipit's per-setting sibling, for the preview's
    settings pager and incipit⇄full toggle. None if there's nothing to render."""
    cur.execute(
        """
        SELECT ts.key, ts.incipit_abc, ts.abc, ts.incipit_image, ts.image, t.tune_type
        FROM tune_setting ts JOIN tune t ON t.tune_id = ts.tune_id
        WHERE ts.setting_id = %s
        """,
        (setting_id,),
    )
    row = cur.fetchone()
    if not row:
        return None
    key, incipit_abc, abc, incipit_image, image, tune_type = row

    if kind == "full":
        if image is not None:
            return bytea_to_base64(image)
        if not abc:
            return None
        png = render_abc_to_png(_wrap_abc(abc, key, tune_type), is_incipit=False)
        column = "image"
    else:
        if incipit_image is not None:
            return bytea_to_base64(incipit_image)
        inc_text = (incipit_abc or "").strip() or (
            extract_abc_incipit(abc, tune_type) if abc else ""
        )
        if not inc_text:
            return None
        png = render_abc_to_png(_wrap_abc(inc_text, key, tune_type), is_incipit=True)
        column = "incipit_image"
    if not png:
        return None
    cur.execute(
        f"UPDATE tune_setting SET {column} = %s, cache_updated_date = (NOW() AT TIME ZONE 'UTC') WHERE setting_id = %s",
        (psycopg2.Binary(png), setting_id),
    )
    return base64.b64encode(png).decode()


def _setting_image_response(setting_id):
    """Render/cache-and-return one setting's notation image (?kind=incipit|full).
    Depends only on the setting, so all three route homes share it."""
    kind = (
        "full"
        if (request.args.get("kind") or "").strip().lower() == "full"
        else "incipit"
    )
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        try:
            img = _ensure_setting_image(cur, setting_id, kind)
            conn.commit()
        except Exception:
            try:
                conn.rollback()
            except Exception:
                pass
            img = None
        return jsonify({"success": True, "image": img})
    finally:
        conn.close()


def _thesession_preview_core(thesession_id):
    """Preview a tune that lives on thesession.org and is NOT imported yet: fetch
    its JSON and return name/type/aliases/settings (ABC + incipit ABC) so the
    preview can show ABC and render notation ephemerally — nothing is imported
    until the user confirms the add. If the id is already local, return is_local
    (following a merge redirect) so the client uses the local preview instead.

    `?full=1` skips that local short-circuit and always fetches: the preview of an
    already-imported tune uses it to BACKFILL the settings beyond the one(s) the
    import brought over (loaded in the background after the local setting shows)."""
    full = (request.args.get("full") or "") == "1"
    is_local = False
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT tune_id, redirect_to_tune_id FROM tune WHERE tune_id = %s",
            (thesession_id,),
        )
        row = cur.fetchone()
        if row:
            is_local = True
            if not full:
                return jsonify(
                    {"success": True, "is_local": True, "tune_id": row[1] or row[0]}
                )
    finally:
        conn.close()

    try:
        data = _fetch_thesession_tune(thesession_id)
    except TuneImportError as e:
        return jsonify({"success": False, "error": e.message}), e.status

    tune_type = (data.get("type") or "").title() or None
    settings = []
    for s in data.get("settings") or []:
        abc = (s.get("abc") or "").replace(
            "!", "\n"
        )  # thesession uses "!" as a line break
        if not abc:
            continue
        settings.append(
            {
                "setting_id": s.get("id"),
                "key": s.get("key"),
                "abc": abc,
                "incipit_abc": extract_abc_incipit(abc, tune_type),
            }
        )
    return jsonify(
        {
            "success": True,
            "is_local": is_local,
            "tune_id": thesession_id,
            "name": data["name"],
            "tune_type": tune_type,
            "tunebook_count": data.get("tunebooks", 0),
            "aliases": data.get("aliases") or [],
            "settings": settings,
        }
    )


def _render_abc_core():
    """Ephemeral ABC → PNG render (base64) for previewing a not-yet-imported
    thesession.org setting in notes mode. Nothing is cached — the tune isn't ours
    yet. POST {abc, key, tune_type, kind: incipit|full}."""
    body = request.get_json(silent=True) or {}
    abc = (body.get("abc") or "").strip()
    if not abc:
        return jsonify({"success": False, "error": _("abc is required")}), 400
    if len(abc) > 20000:
        return jsonify({"success": False, "error": _("abc too long")}), 400
    key = (body.get("key") or "").strip() or None
    tune_type = (body.get("tune_type") or "").strip() or None
    kind = "full" if (body.get("kind") or "").strip().lower() == "full" else "incipit"
    if kind == "incipit":
        abc = extract_abc_incipit(abc, tune_type) or abc
    png = render_abc_to_png(
        _wrap_abc(abc, key, tune_type), is_incipit=(kind == "incipit")
    )
    return jsonify(
        {"success": True, "image": base64.b64encode(png).decode() if png else None}
    )


@api_login_required
def live_issue_token():
    """
    Mint a bearer token for a non-cookie client (spec 024 §H).

    A cookie-authenticated user exchanges their session for a bearer token (a
    `user_session` id) that a future native/WKWebView client can present to the
    streaming service and op endpoints instead of the web cookie. Same lifetime
    and revocation as a web session.
    """
    ip = request.environ.get("HTTP_X_FORWARDED_FOR", request.environ.get("REMOTE_ADDR"))
    if ip and "," in ip:
        ip = ip.split(",")[0].strip()
    user_agent = request.headers.get("User-Agent")
    token = create_session(current_user.user_id, ip_address=ip, user_agent=user_agent)
    return jsonify({"success": True, "token": token, "token_type": "Bearer"})


@public_api  # the session-instance page is public: a signed-out visitor reads the tune
# log (people scrubbed via strip_people, no editing — every write endpoint stays gated).
def live_bootstrap(session_instance_id):
    """
    Bootstrap snapshot for the live screen (spec 024 §H).

    Current (non-deleted) records, both flat and segmented into sets, plus the
    feed high-water mark (max event_id). The client renders this, then opens the
    SSE stream with that mark so it receives only the delta.

    Signed out, the payload is read-only: `can_edit` false, `current_person` null,
    and every record stripped of who logged/started it.
    """
    can_edit = bool(current_user.is_authenticated)
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        if not _instance_exists(cur, session_instance_id):
            return (
                jsonify({"success": False, "error": _("Session instance not found")}),
                404,
            )

        cur.execute(
            f"""
            SELECT {_RECORD_COLS} {_RECORD_FROM}
            WHERE sit.session_instance_id = %s AND sit.deleted = FALSE
            ORDER BY sit.order_position
            """,
            (session_instance_id,),
        )
        rows = cur.fetchall()
        shape = (
            _record_to_dict
            if can_edit
            else (lambda r: strip_people(_record_to_dict(r)))
        )
        records = [shape(r) for r in rows]
        # record_type is index 4 in _RECORD_COLS; segment into sets, dropping breaks.
        sets = [
            [shape(r) for r in s] for s in segment_records_into_sets(rows, type_index=4)
        ]

        cur.execute(
            """
            SELECT si.session_id, si.comments, si.log_complete_date, si.date, s.name, s.path,
                   s.timezone, si.is_active, si.location_override,
                   si.start_time, si.end_time, s.session_type,
                   s.show_people_list, s.track_attendance, s.track_set_starters,
                   si.is_cancelled,
                   (SELECT COUNT(*) FROM session_instance x
                     WHERE x.session_id = si.session_id AND x.date = si.date) > 1
            FROM session_instance si JOIN session s ON s.session_id = si.session_id
            WHERE si.session_instance_id = %s
            """,
            (session_instance_id,),
        )
        meta = cur.fetchone()
        session_date = format_session_date(meta[3]) if meta else ""
        # Whether this person may manage the night's recordings (a system admin, or a
        # session admin granted the bit), as the web page is told at render: the app's
        # night menu offers Recordings on it.
        from recording_routes import can_manage_recordings

        manages_recordings = can_manage_recordings(cur, meta[0]) if meta else False

        # Whether the viewer belongs to the session (any session_person row, member or
        # visitor). A festival night shows "Are you at {festival}?" to whoever doesn't,
        # since the QR code at the door lands here, not on the session's page.
        viewer_is_member = False
        viewer_person_id = (
            getattr(current_user, "person_id", None) if can_edit else None
        )
        if meta and viewer_person_id:
            cur.execute(
                "SELECT 1 FROM session_person WHERE session_id = %s AND person_id = %s",
                (meta[0], viewer_person_id),
            )
            viewer_is_member = cur.fetchone() is not None

        cur.execute(
            "SELECT COALESCE(MAX(event_id), 0) FROM session_event WHERE session_instance_id = %s",
            (session_instance_id,),
        )
        high_water = cur.fetchone()[0]

        # NOTE: the session vocabulary (known_tunes/known_aliases) is intentionally NOT
        # returned here — it's served by the separate `live_vocabulary` endpoint and
        # fetched by the client in the background AFTER first render, so it never blocks
        # bootstrap (§024 fast path / §G offline index).

        return jsonify(
            {
                "success": True,
                "session_instance_id": int(session_instance_id),
                "can_edit": can_edit,
                "can_manage_recordings": manages_recordings,
                "viewer_is_member": viewer_is_member,
                "current_person": {
                    "person_id": getattr(current_user, "person_id", None),
                    "first_name": getattr(current_user, "first_name", ""),
                    "last_name": getattr(current_user, "last_name", ""),
                }
                if can_edit
                else None,
                # Display tz for "logged at" times: viewer's own tz wins, session tz is
                # the fallback (mirrors the app's format_datetime_tz precedence).
                "user_timezone": getattr(current_user, "timezone", None),
                "session_timezone": meta[6] if meta else None,
                "session_id": meta[0] if meta else None,
                "notes": meta[1] if meta else None,
                "log_complete": bool(meta[2]) if meta else False,
                "session_name": meta[4] if meta else "",
                "session_path": meta[5] if meta else None,
                "session_date": session_date,
                # Raw ISO alongside the display string: the header's attendance tense reads
                # it, and it can change under the screen now that set_date exists (spec 046).
                "instance_date": meta[3].isoformat() if meta and meta[3] else None,
                # This log's own name (session_instance.location_override). Null for the
                # ordinary weekly night; at a festival it's what tells one instance from
                # another, and it's editable from the header now (spec 047).
                "instance_name": meta[8] if meta else None,
                # When it ran (spec 048). Raw "HH:MM:SS"; the header formats them. A NULL
                # end_time is a real state — the session that runs until it stops.
                "start_time": meta[9].isoformat() if meta and meta[9] else None,
                "end_time": meta[10].isoformat() if meta and meta[10] else None,
                # 'regular' | 'festival' (spec 004). The header's naming help reads it: at a
                # festival a name is the norm and the reason is specific, everywhere else it's
                # the exception. Nothing is GATED on it — the fields are the same either way.
                "session_type": (meta[11] if meta else None) or "regular",
                # Is the session under way right now? Signed-out viewers stream only while it
                # is (the sidecar enforces the same rule), and re-read it on every reconnect
                # so a viewer whose session ends settles into a static snapshot by itself.
                "instance_active": bool(meta[7]) if meta else False,
                # Cancelled nights stay readable (the log may hold tunes from before the
                # call was made) and editable, struck through; set_cancelled flips it.
                "is_cancelled": bool(meta[15]) if meta else False,
                # Other nights of this session share the date (a festival's rooms). A link
                # to this night must then carry its id: the date URL cannot tell them apart,
                # and the app's Share builds that link.
                "multiple_on_date": bool(meta[16]) if meta else False,
                # The session's people settings (spec 039), which the page shell passes to the
                # web logger as config: set starters show only when both tracking flags are on.
                "show_people_list": bool(meta[12]) if meta else True,
                "track_attendance": bool(meta[13]) if meta else True,
                "track_set_starters": bool(meta[14]) if meta else True,
                "records": records,
                "sets": sets,
                "last_event_id": high_water,
            }
        )
    finally:
        conn.close()


def get_session_cache_limits(cur, session_id):
    """Return (N, M) — this session's local-cache size limits — falling back to the
    LOCAL_VOCAB_* module defaults when the columns are NULL/absent (older rows)."""
    n = m = None
    try:
        cur.execute(
            "SELECT live_cache_session_limit, live_cache_global_limit FROM session WHERE session_id = %s",
            (session_id,),
        )
        row = cur.fetchone()
        if row:
            n, m = row[0], row[1]
    except psycopg2.Error:
        pass  # column not yet migrated -> defaults
    n = LOCAL_VOCAB_SESSION_LIMIT if n is None else n
    m = LOCAL_VOCAB_GLOBAL_LIMIT if m is None else m
    return n, m


def compute_session_vocabulary(cur, session_id, n, m, include_meta=False):
    """The two-tier local-match vocabulary for a session (§024). Returns
    (known_tunes, known_aliases).

    Tier A = the session's repertoire, most-played-here first, capped at N; tier B =
    globally-popular tunes (by tunebook count) NOT already in tier A, capped at M.
    Aliases are scoped to the tier-A tunes actually included (tier B isn't in the
    session, so has no session aliases). With include_meta, each tune dict also carries
    a `tier` ('session'/'global') and its ranking number (`plays` / `tunebook_count`) —
    used by the session-admin preview; the client index ignores those extra fields.
    """
    # Tier A — most-played-here first (then global popularity, then name as
    # deterministic tiebreakers).
    cur.execute(
        """
        SELECT st.tune_id, t.name, st.alias, t.tune_type, COALESCE(pc.plays, 0) AS plays
        FROM session_tune st
        JOIN tune t ON t.tune_id = st.tune_id
        LEFT JOIN (
            SELECT sit.tune_id, COUNT(*) AS plays
            FROM session_instance_tune sit
            JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
            WHERE si.session_id = %s AND sit.record_type = 'tune' AND sit.deleted = FALSE
            GROUP BY sit.tune_id
        ) pc ON pc.tune_id = st.tune_id
        WHERE st.session_id = %s AND t.redirect_to_tune_id IS NULL
        ORDER BY COALESCE(pc.plays, 0) DESC,
                 t.tunebook_count_cached DESC NULLS LAST, t.name
        LIMIT %s
        """,
        (session_id, session_id, n),
    )
    known_tunes = []
    for r in cur.fetchall():
        d = {"tune_id": r[0], "name": r[1], "alias": r[2], "tune_type": r[3]}
        if include_meta:
            d["tier"] = "session"
            d["plays"] = r[4]
        known_tunes.append(d)
    session_tune_ids = [t["tune_id"] for t in known_tunes]

    # "Likely next tune": for each anchor tune, the single successor that follows it
    # WITHIN A SET (no break between, not end-of-instance) more than 50% of the time and
    # at least 3 times, across all instances of this session. The >50% rule guarantees at
    # most one qualifying successor per anchor. Linked tunes only (transitions key on
    # tune_id; name-only rows can't be matched). Breaks are kept in the window so a
    # tune->break boundary correctly yields no successor (sets are delimited by
    # record_type='break'; continues_set was dropped in migration 023). The successor's
    # display name is denormalized in so the client can render it even when the successor
    # falls outside the vocabulary cap.
    cur.execute(
        """
        WITH seq AS (
            SELECT sit.tune_id,
                   sit.record_type,
                   LEAD(sit.tune_id)     OVER w AS next_tune_id,
                   LEAD(sit.record_type) OVER w AS next_record_type
            FROM session_instance_tune sit
            JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
            WHERE si.session_id = %s AND sit.deleted = FALSE
            WINDOW w AS (PARTITION BY sit.session_instance_id ORDER BY sit.order_position)
        ),
        trans AS (
            SELECT tune_id AS from_id, next_tune_id AS to_id
            FROM seq
            WHERE record_type = 'tune' AND next_record_type = 'tune'
              AND tune_id IS NOT NULL AND next_tune_id IS NOT NULL
        ),
        counts AS (
            SELECT from_id, to_id, COUNT(*) AS c,
                   SUM(COUNT(*)) OVER (PARTITION BY from_id) AS total
            FROM trans GROUP BY from_id, to_id
        )
        SELECT c.from_id, c.to_id, COALESCE(st.alias, t.name) AS to_name, t.tune_type
        FROM counts c
        JOIN tune t ON t.tune_id = c.to_id
        LEFT JOIN session_tune st ON st.tune_id = c.to_id AND st.session_id = %s
        WHERE c.c >= 3 AND c.c::float / c.total > 0.5
        """,
        (session_id, session_id),
    )
    next_map = {
        r[0]: {"tune_id": r[1], "name": r[2], "tune_type": r[3]} for r in cur.fetchall()
    }
    for d in known_tunes:
        nxt = next_map.get(d["tune_id"])
        if nxt:
            d["next"] = nxt

    # Tier B — globally-popular tunes (by tunebook count) not already in tier A.
    cur.execute(
        """
        SELECT t.tune_id, t.name, t.tune_type, t.tunebook_count_cached
        FROM tune t
        WHERE t.redirect_to_tune_id IS NULL
          AND NOT (t.tune_id = ANY(%s::int[]))
        ORDER BY t.tunebook_count_cached DESC NULLS LAST, t.name
        LIMIT %s
        """,
        (session_tune_ids, m),
    )
    for r in cur.fetchall():
        d = {"tune_id": r[0], "name": r[1], "alias": None, "tune_type": r[2]}
        if include_meta:
            d["tier"] = "global"
            d["tunebook_count"] = r[3]
        known_tunes.append(d)

    # Aliases for the included session tunes (tier A) only.
    known_aliases = []
    if session_tune_ids:
        cur.execute(
            """
            SELECT sta.tune_id, sta.alias, t.name, t.tune_type
            FROM session_tune_alias sta JOIN tune t ON t.tune_id = sta.tune_id
            WHERE sta.session_id = %s AND t.redirect_to_tune_id IS NULL
              AND sta.tune_id = ANY(%s::int[])
            """,
            (session_id, session_tune_ids),
        )
        known_aliases = [
            {"tune_id": r[0], "alias": r[1], "name": r[2], "tune_type": r[3]}
            for r in cur.fetchall()
        ]

    # Searchable notation for the fast local index: the client substring-matches typed ABC
    # against this. Whitespace-stripped (meaningless in ABC) and all settings joined, so it
    # mirrors the server's cross-setting EXISTS(... REGEXP_REPLACE(ts.abc,'\\s','') ILIKE)
    # match. Kept text-only (no images) — the vocabulary is fetched once and cached offline.
    all_tune_ids = [t["tune_id"] for t in known_tunes]
    if all_tune_ids:
        cur.execute(
            """
            SELECT tune_id,
                   STRING_AGG(REGEXP_REPLACE(COALESCE(abc, ''), '\\s', '', 'g'), E'\n') AS abc_search
            FROM tune_setting WHERE tune_id = ANY(%s::int[]) GROUP BY tune_id
            """,
            (all_tune_ids,),
        )
        abc_by_id = {r[0]: r[1] for r in cur.fetchall()}
        for d in known_tunes:
            d["abc"] = abc_by_id.get(d["tune_id"]) or None

    return known_tunes, known_aliases


@api_login_required
def live_vocabulary(session_instance_id):
    """Session vocabulary for the client's local exact-match index (§024 fast path /
    offline). Split OUT of the bootstrap so it never blocks initial render: the client
    fetches this in the background once the screen is up, then builds its local index
    and persists it into the offline snapshot. Sizes (N/M) are per-session, tunable from
    the session-admin "Local Cache" tab (defaults = LOCAL_VOCAB_*).
    """
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
            (session_instance_id,),
        )
        srow = cur.fetchone()
        if not srow:
            return (
                jsonify({"success": False, "error": _("Session instance not found")}),
                404,
            )
        session_id = srow[0]
        n, m = get_session_cache_limits(cur, session_id)
        known_tunes, known_aliases = compute_session_vocabulary(cur, session_id, n, m)
        # What the session of yours that wins the precedence calls each tune, for the
        # quick matches to lead with (the session's own alias is there already).
        person_id = (
            getattr(current_user, "person_id", None)
            if current_user.is_authenticated
            else None
        )
        defaults = {}
        if person_id and known_tunes:
            defaults = _your_session_defaults(
                cur, person_id, [t["tune_id"] for t in known_tunes]
            )
            for t in known_tunes:
                alias = (defaults.get(t["tune_id"]) or {}).get("alias")
                if alias:
                    t["your_alias"] = alias
        # The name each tune is shown under (your own, the session's, the catalogue's)
        # and the others beside it: the quick matches found offline and the listening
        # meter name tunes from here.
        _name_rows(
            cur,
            person_id,
            known_tunes,
            catalogue=lambda t: t["name"],
            this_session=lambda t: t.get("alias"),
            defaults=defaults,
        )
        return jsonify(
            {
                "success": True,
                "known_tunes": known_tunes,
                "known_aliases": known_aliases,
            }
        )
    finally:
        conn.close()


# ---------------------------------------------------------------------------
# The ONE search family: /api/tunes/* with an optional scope (spec 052 A6).
#
# These seven endpoints used to exist three times — under the live instance, the
# session path, and /api/my-tunes — because each page grew its own tree. There is
# now one tree, for the web and the native client alike. Scope rides in the query
# string, the way /api/tunes/<id>/detail already does it:
#     (none)               personal — on-list tunes sort last (add pane)
#     ?session=<path>      session repertoire — in-session tunes sort last
#     ?instance=<id>       live screen — flags only, no re-sort
# ---------------------------------------------------------------------------


def _resolve_search_scope(cur):
    """-> (session_id | None, kind) for the current request's ?session= / ?instance=.
    Raises LookupError with a message when the named scope doesn't exist."""
    instance = (request.args.get("instance") or "").strip()
    path = (request.args.get("session") or "").strip().strip("/")
    if instance:
        if not instance.isdigit():
            raise LookupError(_("instance must be an id"))
        cur.execute(
            "SELECT session_id FROM session_instance WHERE session_instance_id = %s",
            (int(instance),),
        )
        row = cur.fetchone()
        if not row:
            raise LookupError(_("Session instance not found"))
        return row[0], "instance"
    if path:
        session_id = _session_id_by_path(cur, path)
        if session_id is None:
            raise LookupError(_("Session not found"))
        return session_id, "session"
    return None, "personal"


def _scope_or_404():
    """Resolve the scope on its own connection; (session_id, kind, error_response)."""
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        try:
            session_id, kind = _resolve_search_scope(cur)
        except LookupError as e:
            return (
                None,
                None,
                (
                    jsonify({"success": False, "error": str(e), "code": "not_found"}),
                    404,
                ),
            )
        return session_id, kind, None
    finally:
        conn.close()


@api_login_required
def tunes_match():
    """GET /api/tunes/match?q=&prefer_type=&limit=[&session=|&instance=]

    The session log's matcher (`match_tune_core`, as /api/live/instances/<id>/match)
    for a screen that may have no night: the meter's "I know the name" (spec 059).
    Scoped, a session's own names count; unscoped, the catalogue alone.
    -> {success, matched, exact_match, results:[...]}, the rows as live_match's.
    """
    q = (request.args.get("q") or "").strip()
    prefer_type = (request.args.get("prefer_type") or "").strip() or None
    try:
        limit = min(20, max(1, int(request.args.get("limit", 8))))
    except (ValueError, TypeError):
        limit = 8
    if len(q) < 2:
        return jsonify(
            {"success": True, "matched": False, "exact_match": False, "results": []}
        )
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        try:
            session_id, _kind = _resolve_search_scope(cur)
        except LookupError as e:
            return (
                jsonify({"success": False, "error": str(e), "code": "not_found"}),
                404,
            )
        result = match_tune_core(cur, session_id, q, prefer_type, limit)
        _personalize_match_rows(cur, result["results"])
        return jsonify({"success": True, **result})
    finally:
        conn.close()


@api_login_required
def tunes_deep_search():
    """GET /api/tunes/deep-search?q=&type=&prefer_type=&mode=&limit=[&session=|&instance=]"""
    q, tune_type, prefer_type, mode, limit = _parse_deep_search_args()
    conn = get_db_connection()
    try:
        cur = conn.cursor()
        try:
            session_id, kind = _resolve_search_scope(cur)
        except LookupError as e:
            return (
                jsonify({"success": False, "error": str(e), "code": "not_found"}),
                404,
            )
        person_id = getattr(current_user, "person_id", None)
        results = _deep_search_core(
            cur,
            q,
            tune_type,
            prefer_type,
            mode,
            limit,
            person_id,
            session_id=session_id,
            on_list_last=(kind == "personal"),
            in_session_last=(kind == "session"),
        )
        return jsonify({"success": True, "results": results, "scope": kind})
    finally:
        conn.close()


@public_api  # the tune catalogue is thesession.org's and it is public there; this
# only proxies a search of it. Offered signed-out so the public /tunes tab can reach
# past Ceol's own catalogue (spec 052 §B20). current_user is used for personalisation
# ONLY — without it the hits simply carry no on_list flag.
# 30/min, because this is the one genuinely open door to thesession.org: it takes a
# query and no token. A person types a name and presses the button; 30 is well past
# that and well short of useful to a scraper.
@rate_limited(limit=30, per=60, scope="thesession-search")
def tunes_thesession_search():
    """GET /api/tunes/thesession-search?q=&type=[&session=|&instance=]

    Unscoped and signed-out is a supported call: _resolve_search_scope returns
    (None, "personal") when no ?session=/?instance= is given, and the core takes
    session_id=None, person_id=None."""
    session_id, kind, err = _scope_or_404()
    if err:
        return err
    return _thesession_search_core(
        session_id=session_id, person_id=getattr(current_user, "person_id", None)
    )


def _too_many_images():
    return _("Too many requests for notation. Try again shortly.")


# Spec 060: public, so the app's guests see notation. These render ABC already in our
# database through our own renderer and fetch nothing from outside; the signed-out
# limit only keeps an anonymous loop from tying up the renderer. 60 a minute, because
# a pub's worth of guests can share one address.
@public_api
@rate_limited(
    limit=60,
    per=60,
    scope="notation-images",
    signed_out_only=True,
    message=_too_many_images,
)
def tunes_incipit_image(tune_id):
    """GET /api/tunes/<id>/incipit-image?kind=incipit|both — scope-free."""
    return _incipit_response(tune_id)


@public_api  # spec 060: a local tune's preview, for the app's guests
@rate_limited(
    limit=60,
    per=60,
    scope="notation-images",
    signed_out_only=True,
    message=_too_many_images,
)
def tunes_preview(tune_id):
    """GET /api/tunes/<id>/preview[?session=|?instance=]"""
    session_id, kind, err = _scope_or_404()
    if err:
        return err
    return _tune_preview_core(tune_id, session_id=session_id)


@public_api  # spec 060, as tunes_incipit_image
@rate_limited(
    limit=60,
    per=60,
    scope="notation-images",
    signed_out_only=True,
    message=_too_many_images,
)
def tunes_setting_image(setting_id):
    """GET /api/tunes/settings/<id>/image?kind=incipit|full — scope-free."""
    return _setting_image_response(setting_id)


@api_login_required
def tunes_thesession_preview(thesession_id):
    """GET /api/tunes/thesession/<id>/preview[?full=1] — scope-free."""
    return _thesession_preview_core(thesession_id)


@api_login_required
def tunes_render_abc():
    """POST /api/tunes/render-abc {abc, key, tune_type, kind} — scope-free."""
    return _render_abc_core()
