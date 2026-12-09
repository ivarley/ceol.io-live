#!/usr/bin/env python3
"""
One-off (spec 062 "Cleanup"): fold two stray sessions into the O'Flaherty's 2026
festival year, where they always belonged.

1. `miidlothian/oflahertys-irish-music-retreat` was created by accident at 9:48pm
   Central on Sat 2026-10-24, during the Saturday play-alongs. The night it meant is
   already in the festival (instance 695, the play-along with John Wynne), with its
   tunes. The stray has one empty instance and no tunes: its creator becomes a
   member of the festival year, the stray is deleted, its path redirects to the
   festival year, and the misspelled place `miidlothian` goes.
2. `middletown/hotel` is the hotel session where the instructors stay, held every
   night of the retreat. Its creator logged the real nights into the festival
   (Friday #730, Sunday #742); the stray session itself has no instances. It is
   deleted, its path redirects to the festival year, and `middletown` goes. The
   festival's hotel nights get one naming scheme: Friday Hotel Session, Saturday
   Hotel Session (a new, empty instance on 2026-10-24), Sunday Hotel Session.

Every write goes through save_to_history first. Dry run by default (does it all,
prints, rolls back); --apply commits. Idempotent: a second run finds nothing to do.

    DATABASE_URL="$PROD_URL" python3 scripts/oneoff_062_oflahertys_cleanup.py
    DATABASE_URL="$PROD_URL" python3 scripts/oneoff_062_oflahertys_cleanup.py --apply
"""

import argparse
import os
import sys

import psycopg2

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import places  # noqa: E402
from database import get_db_connection, save_to_history  # noqa: E402

FESTIVAL_YEAR = "oflahertys/2026"
STRAYS = ["miidlothian/oflahertys-irish-music-retreat", "middletown/hotel"]
STRAY_PLACES = ["miidlothian", "middletown"]
HOTEL_RENAMES = {
    730: ("Hotel session Friday night", "Friday Hotel Session"),
    742: ("Hotel", "Sunday Hotel Session"),
}
SATURDAY = ("2026-10-24", "Saturday Hotel Session")


def _connect():
    url = os.environ.get("DATABASE_URL")
    return psycopg2.connect(url) if url else get_db_connection()


def _session(cur, path):
    cur.execute("SELECT session_id FROM session WHERE path = %s", (path,))
    row = cur.fetchone()
    return row[0] if row else None


def fold_stray(cur, path, festival_id, log):
    session_id = _session(cur, path)
    if session_id is None:
        log(f"{path}: already gone")
        return
    cur.execute(
        """SELECT COUNT(*) FROM session_instance_tune sit
           JOIN session_instance si ON si.session_instance_id = sit.session_instance_id
           WHERE si.session_id = %s AND sit.deleted = FALSE""",
        (session_id,),
    )
    if cur.fetchone()[0]:
        raise SystemExit(f"{path} has logged tunes now; stopping so nothing is lost")
    cur.execute(
        """SELECT COUNT(*) FROM session_instance_person sip
           JOIN session_instance si ON si.session_instance_id = sip.session_instance_id
           WHERE si.session_id = %s""",
        (session_id,),
    )
    if cur.fetchone()[0]:
        raise SystemExit(f"{path} has attendance now; stopping so nothing is lost")
    for table in ("session_tune", "session_tune_alias"):
        cur.execute(
            f"SELECT COUNT(*) FROM {table} WHERE session_id = %s", (session_id,)
        )
        if cur.fetchone()[0]:
            raise SystemExit(f"{path} has {table} rows now; stopping")

    # Its people become members of the festival year (never admins: the stray's
    # admin flag came from creating it, not from running the festival).
    cur.execute(
        "SELECT session_person_id, person_id FROM session_person WHERE session_id = %s",
        (session_id,),
    )
    for sp_id, person_id in cur.fetchall():
        cur.execute(
            "SELECT 1 FROM session_person WHERE session_id = %s AND person_id = %s",
            (festival_id, person_id),
        )
        if cur.fetchone():
            log(f"{path}: person {person_id} is already in {FESTIVAL_YEAR}")
        else:
            cur.execute(
                """INSERT INTO session_person (session_id, person_id, relationship, confirmed)
                   VALUES (%s, %s, 'member', TRUE)""",
                (festival_id, person_id),
            )
            save_to_history(cur, "session_person", "INSERT", (festival_id, person_id))
            log(f"{path}: person {person_id} added to {FESTIVAL_YEAR} as a member")
        save_to_history(cur, "session_person", "DELETE", (session_id, person_id))
        cur.execute("DELETE FROM session_person WHERE session_person_id = %s", (sp_id,))

    cur.execute(
        "SELECT session_instance_id FROM session_instance WHERE session_id = %s",
        (session_id,),
    )
    for (instance_id,) in cur.fetchall():
        save_to_history(cur, "session_instance", "DELETE", instance_id)
        cur.execute(
            "DELETE FROM session_instance WHERE session_instance_id = %s",
            (instance_id,),
        )
        log(f"{path}: empty instance {instance_id} deleted")

    save_to_history(cur, "session", "DELETE", session_id)
    cur.execute("DELETE FROM session_logger_color WHERE session_id = %s", (session_id,))
    cur.execute("DELETE FROM session WHERE session_id = %s", (session_id,))
    places.record_redirect(cur, path, FESTIVAL_YEAR)
    log(f"{path}: deleted; now redirects to {FESTIVAL_YEAR}")


def drop_place(cur, slug, log):
    place = places.get_place_by_slug(cur, slug)
    if place is None:
        log(f"place {slug}: already gone")
        return
    error = places.delete_place(cur, place)
    if error:
        raise SystemExit(f"place {slug}: {error}")
    log(f"place {slug}: deleted")


def hotel_nights(cur, festival_id, log):
    for instance_id, (old, new) in HOTEL_RENAMES.items():
        cur.execute(
            "SELECT session_id, location_override FROM session_instance WHERE session_instance_id = %s",
            (instance_id,),
        )
        row = cur.fetchone()
        if row is None or row[0] != festival_id:
            raise SystemExit(f"instance {instance_id} is not in {FESTIVAL_YEAR}")
        if row[1] == new:
            log(f"instance {instance_id}: already '{new}'")
            continue
        if row[1] != old:
            raise SystemExit(f"instance {instance_id} is '{row[1]}', expected '{old}'")
        save_to_history(cur, "session_instance", "UPDATE", instance_id)
        cur.execute(
            """UPDATE session_instance SET location_override = %s,
                   last_modified_date = (NOW() AT TIME ZONE 'UTC')
               WHERE session_instance_id = %s""",
            (new, instance_id),
        )
        log(f"instance {instance_id}: '{old}' -> '{new}'")

    date, name = SATURDAY
    cur.execute(
        """SELECT session_instance_id FROM session_instance
           WHERE session_id = %s AND date = %s AND location_override = %s""",
        (festival_id, date, name),
    )
    if cur.fetchone():
        log(f"{name}: already there")
        return
    cur.execute(
        """INSERT INTO session_instance (session_id, date, location_override)
           VALUES (%s, %s, %s) RETURNING session_instance_id""",
        (festival_id, date, name),
    )
    new_id = cur.fetchone()[0]
    save_to_history(cur, "session_instance", "INSERT", new_id)
    log(f"{name}: created on {date} (instance {new_id})")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument(
        "--apply", action="store_true", help="commit (default: dry run)"
    )
    args = parser.parse_args()

    conn = _connect()
    cur = conn.cursor()
    festival_id = _session(cur, FESTIVAL_YEAR)
    if festival_id is None:
        raise SystemExit(f"{FESTIVAL_YEAR} not found")
    for path in STRAYS:
        fold_stray(cur, path, festival_id, print)
    for slug in STRAY_PLACES:
        drop_place(cur, slug, print)
    hotel_nights(cur, festival_id, print)

    if args.apply:
        conn.commit()
        print("Committed.")
    else:
        conn.rollback()
        print("Dry run: rolled back. Run with --apply to commit.")
    conn.close()


if __name__ == "__main__":
    main()
