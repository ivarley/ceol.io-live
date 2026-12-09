#!/usr/bin/env python3
"""
Migration 062 (data step): regions. Spec: specs/changes/inprogress/062-place-tunes-and-open-api.md
("Regions").

Run AFTER schema/069_place_regions.sql (which lets place.kind be 'region').

In order, in one transaction:
  1. Normalize every town and metro's area and country (places.normalize_area /
     normalize_country, the rule on write since spec 055): "CO" becomes "Colorado".
  2. For each town or metro with no parent (or a region parent), find or create the
     region for its (area, country) and make it the parent (places.attach_region).
     Towns under a metro are left alone: they reach the region through the metro.
     A town with no area stays at the top level and is listed.

The default is a dry run: it does all of the above, prints what it did, and rolls
back. --apply commits. Idempotent: a second run finds nothing to do.

    psql "$PROD_URL" -f schema/069_place_regions.sql
    DATABASE_URL="$PROD_URL" python3 scripts/migrate_062_regions.py           # dry run
    DATABASE_URL="$PROD_URL" python3 scripts/migrate_062_regions.py --apply
"""

import argparse
import os
import sys

import psycopg2

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import places  # noqa: E402
from database import get_db_connection  # noqa: E402


def _connect():
    url = os.environ.get("DATABASE_URL")
    return psycopg2.connect(url) if url else get_db_connection()


# Rows whose geography normalizing can't fix, because the country itself is wrong
# (production, 2026-12-09: Denver was stored as area "CO", country "Denver").
# slug -> (area, country); applied only while the row still has the bad values.
FIXES = {"denver": (("CO", "Denver"), ("Colorado", "United States"))}


def fix_known_rows(cur, log):
    for slug, (bad, good) in FIXES.items():
        cur.execute(
            """UPDATE place SET area = %s, country = %s
               WHERE slug = %s AND kind = 'place' AND area = %s AND country = %s""",
            (good[0], good[1], slug, bad[0], bad[1]),
        )
        if cur.rowcount:
            # The legacy columns are still written from the place (spec 055).
            cur.execute(
                """UPDATE session SET state = %s, country = %s
                   WHERE place_id = (SELECT place_id FROM place WHERE slug = %s)""",
                (good[0], good[1], slug),
            )
            log(f"  {slug}: {bad} -> {good}")


def normalize_geography(cur, log):
    cur.execute(
        "SELECT place_id, slug, area, country FROM place WHERE kind = 'place' ORDER BY slug"
    )
    changed = 0
    for place_id, slug, area, country in cur.fetchall():
        country_n = places.normalize_country(country)
        area_n = places.normalize_area(area, country_n)
        if (area_n, country_n) != (area, country):
            cur.execute(
                "UPDATE place SET area = %s, country = %s WHERE place_id = %s",
                (area_n, country_n, place_id),
            )
            log(f"  {slug}: {area!r}, {country!r} -> {area_n!r}, {country_n!r}")
            changed += 1
    return changed


def attach_regions(cur, log):
    cur.execute(
        """SELECT p.place_id FROM place p
           LEFT JOIN place parent ON parent.place_id = p.parent_place_id
           WHERE p.kind = 'place' AND (p.parent_place_id IS NULL OR parent.kind = 'region')
           ORDER BY p.slug"""
    )
    moved, no_area = 0, []
    for (place_id,) in cur.fetchall():
        before = places.get_place(cur, place_id)
        after = places.attach_region(cur, before)
        if after["parent_place_id"] != before["parent_place_id"]:
            region = places.get_place(cur, after["parent_place_id"])
            log(f"  {before['slug']} -> {region['slug']}")
            moved += 1
        elif after["parent_place_id"] is None:
            no_area.append(before["slug"])
    return moved, no_area


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument(
        "--apply", action="store_true", help="commit (default: dry run)"
    )
    args = parser.parse_args()

    conn = _connect()
    cur = conn.cursor()
    cur.execute("SELECT COUNT(*) FROM place WHERE kind = 'region'")
    regions_before = cur.fetchone()[0]

    print("Known bad rows fixed:")
    fix_known_rows(cur, print)
    print("Areas normalized:")
    n = normalize_geography(cur, print)
    print(f"  ({n})")
    print("Towns and metros under their region:")
    moved, no_area = attach_regions(cur, print)
    print(f"  ({moved})")
    cur.execute(
        "SELECT slug, name, country FROM place WHERE kind = 'region' ORDER BY slug"
    )
    regions = cur.fetchall()
    print(f"Regions: {len(regions)} ({len(regions) - regions_before} new)")
    for slug, name, country in regions:
        print(f"  {slug}: {name}, {country}")
    if no_area:
        print("Top-level with no area (left at the top level):")
        for slug in no_area:
            print(f"  {slug}")

    if args.apply:
        conn.commit()
        print("Committed.")
    else:
        conn.rollback()
        print("Dry run: rolled back. Run with --apply to commit.")
    conn.close()


if __name__ == "__main__":
    main()
