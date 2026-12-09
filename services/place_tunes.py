"""What a place plays (spec 062 "Score").

A session's logged nights are its instances with at least one countable row. A tune's
share at a session is the fraction of those nights it was played on (nights, not
plays: twice in one night counts once). A tune's score in a place is the sum of its
shares over the place's sessions that have at least MIN_LOGGED_NIGHTS logged nights,
so every session weighs the same however much it logs. A score of 2.4 reads "as
common as being played every night at 2.4 sessions".

Only linked rows (tune_id set) count toward a tune; name-only rows have no identity
to group by. They still make a night "logged".

`rank()` is the arithmetic, pure, for the unit tests; `place_tunes()` and
`session_tunes()` are the queries behind the open API (serializers.py builds the
payloads from them).
"""

from typing import Any, Dict, Iterable, List, Optional

import psycopg2.extras

from services.person_scope import SIT_COUNTABLE

MIN_LOGGED_NIGHTS = 5

# The tune types a ?type= filter accepts, matched case-insensitively against
# tune.tune_type (which thesession.org spells "Reel", "Slip Jig", ...).
TUNE_TYPES = (
    "jig",
    "reel",
    "slip jig",
    "hornpipe",
    "polka",
    "slide",
    "waltz",
    "barndance",
    "strathspey",
    "three-two",
    "mazurka",
    "march",
)


def normalize_type(value: Optional[str]) -> Optional[str]:
    """A ?type= value as the lower-case type name, or None for no filter. Accepts
    the plural the UI uses ("reels") and hyphen or space ("slip-jig"). Raises
    ValueError for anything else."""
    if value is None or not str(value).strip():
        return None
    v = str(value).strip().lower().replace("_", " ")
    candidates = [v, v.replace("-", " ")]
    for c in list(candidates):
        if c.endswith("s"):
            candidates.append(c[:-1])
    for c in candidates:
        if c in TUNE_TYPES:
            return c
    raise ValueError(value)


def _share(nights: int, logged: int) -> float:
    return round(nights / logged, 4) if logged else 0.0


def rank(
    sessions: Dict[int, Dict[str, Any]],
    rows: Iterable[Dict[str, Any]],
    tunes: Dict[int, Dict[str, Any]],
    min_logged_nights: int = MIN_LOGGED_NIGHTS,
) -> List[Dict[str, Any]]:
    """Rank tunes across sessions.

    sessions: {session_id: {"path", "logged_nights", ...}}
    rows:     [{"session_id", "tune_id", "nights", "plays"}] — one per (session, tune)
    tunes:    {tune_id: {"name", "type"}}

    Returns one dict per tune, best first (score, then sessions, then name), each with
    score, sessions, nights, plays and by_session [{path, nights, share}] (the
    caller drops by_session unless it was asked for).
    """
    acc: Dict[int, Dict[str, Any]] = {}
    for r in rows:
        s = sessions.get(r["session_id"])
        if s is None:
            continue
        a = acc.setdefault(
            r["tune_id"],
            {"score": 0.0, "sessions": 0, "nights": 0, "plays": 0, "by_session": []},
        )
        share = _share(r["nights"], s["logged_nights"])
        if s["logged_nights"] >= min_logged_nights:
            a["score"] += share
        a["sessions"] += 1
        a["nights"] += r["nights"]
        a["plays"] += r["plays"]
        a["by_session"].append(
            {"path": s["path"], "nights": r["nights"], "share": share}
        )

    out = []
    for tune_id, a in acc.items():
        t = tunes.get(tune_id) or {}
        a["by_session"].sort(key=lambda b: (-b["share"], b["path"]))
        out.append(
            {
                "tune_id": tune_id,
                "name": t.get("name"),
                "type": t.get("type"),
                "score": round(a["score"], 4),
                "sessions": a["sessions"],
                "nights": a["nights"],
                "plays": a["plays"],
                "by_session": a["by_session"],
            }
        )
    out.sort(key=lambda x: (-x["score"], -x["sessions"], (x["name"] or "").lower()))
    return out


# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------

_TREE = """
    WITH RECURSIVE tree AS (
        SELECT place_id FROM place WHERE place_id = %(place_id)s
        UNION
        SELECT p.place_id FROM place p JOIN tree ON p.parent_place_id = tree.place_id
    )
"""


def place_sessions(cur, place_id: int) -> Dict[int, Dict[str, Any]]:
    """Every session whose town is the place or lies under it, with its logged
    nights. Festival years count: their town is a place like any session's."""
    cur.execute(
        _TREE
        + f"""
        SELECT s.session_id, s.path, s.name, s.session_type, p.slug AS town,
               (SELECT COUNT(DISTINCT si.session_instance_id)
                  FROM session_instance si
                  JOIN session_instance_tune sit
                    ON sit.session_instance_id = si.session_instance_id
                 WHERE si.session_id = s.session_id AND {SIT_COUNTABLE}
               ) AS logged_nights
        FROM session s
        JOIN place p ON p.place_id = s.place_id
        WHERE s.place_id IN (SELECT place_id FROM tree)
        ORDER BY logged_nights DESC, s.path
        """,
        {"place_id": place_id},
    )
    return {r["session_id"]: dict(r) for r in cur.fetchall()}


def place_tunes(
    conn,
    place_id: int,
    tune_type: Optional[str] = None,
    min_logged_nights: int = MIN_LOGGED_NIGHTS,
) -> Dict[str, Any]:
    """{"sessions": [...], "tunes": [...ranked...]} for a place and everything
    under it. `tune_type` is a normalize_type() value."""
    cur = conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor)
    sessions = place_sessions(cur, place_id)
    rows: List[Dict[str, Any]] = []
    tunes: Dict[int, Dict[str, Any]] = {}
    if sessions:
        type_clause = "AND LOWER(t.tune_type) = %(tune_type)s" if tune_type else ""
        cur.execute(
            f"""
            SELECT si.session_id, sit.tune_id, t.name, t.tune_type,
                   COUNT(DISTINCT si.session_instance_id) AS nights,
                   COUNT(*) AS plays
            FROM session_instance_tune sit
            JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
            JOIN tune t ON t.tune_id = sit.tune_id
            WHERE si.session_id = ANY(%(session_ids)s)
              AND sit.tune_id IS NOT NULL AND {SIT_COUNTABLE}
              {type_clause}
            GROUP BY si.session_id, sit.tune_id, t.name, t.tune_type
            """,
            {"session_ids": list(sessions), "tune_type": tune_type},
        )
        for r in cur.fetchall():
            rows.append(r)
            tunes[r["tune_id"]] = {"name": r["name"], "type": r["tune_type"]}
    ranked = rank(sessions, rows, tunes, min_logged_nights)
    session_list = [
        {
            "path": s["path"],
            "name": s["name"],
            "town": s["town"],
            "kind": "festival" if s["session_type"] == "festival" else "session",
            "logged_nights": s["logged_nights"],
            "scored": s["logged_nights"] >= min_logged_nights,
        }
        for s in sessions.values()
    ]
    return {"sessions": session_list, "tunes": ranked}


def session_tunes(
    conn, session_id: int, tune_type: Optional[str] = None
) -> Dict[str, Any]:
    """A session's whole repertoire, in the Tunes tab's order (plays, tunebook
    count, name), with nights, share and last_played. `plays` is the Tunes tab's
    play_count: the same predicate over the same rows."""
    cur = conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor)
    cur.execute(
        f"""
        SELECT COUNT(DISTINCT si.session_instance_id) AS n
        FROM session_instance si
        JOIN session_instance_tune sit ON sit.session_instance_id = si.session_instance_id
        WHERE si.session_id = %(sid)s AND {SIT_COUNTABLE}
        """,
        {"sid": session_id},
    )
    logged = cur.fetchone()["n"]
    type_clause = "AND LOWER(t.tune_type) = %(tune_type)s" if tune_type else ""
    cur.execute(
        f"""
        SELECT st.tune_id,
               COALESCE(st.alias, t.name) AS name,
               t.tune_type AS type,
               COALESCE(pc.plays, 0) AS plays,
               COALESCE(pc.nights, 0) AS nights,
               COALESCE(t.tunebook_count_cached, 0) AS tunebook_count,
               pc.last_played
        FROM session_tune st
        JOIN tune t ON t.tune_id = st.tune_id
        LEFT JOIN (
            SELECT sit.tune_id, COUNT(*) AS plays,
                   COUNT(DISTINCT si.session_instance_id) AS nights,
                   MAX(si.date) AS last_played
            FROM session_instance_tune sit
            JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
            WHERE si.session_id = %(sid)s AND {SIT_COUNTABLE}
            GROUP BY sit.tune_id
        ) pc ON pc.tune_id = st.tune_id
        WHERE st.session_id = %(sid)s {type_clause}
        ORDER BY plays DESC, tunebook_count DESC, name ASC
        """,
        {"sid": session_id, "tune_type": tune_type},
    )
    tunes = []
    for r in cur.fetchall():
        tunes.append(
            {
                "tune_id": r["tune_id"],
                "name": r["name"],
                "type": r["type"],
                "plays": r["plays"],
                "nights": r["nights"],
                "share": _share(r["nights"], logged),
                "tunebook_count": r["tunebook_count"],
                "last_played": r["last_played"].isoformat()
                if r["last_played"]
                else None,
            }
        )
    return {"logged_nights": logged, "tunes": tunes}
