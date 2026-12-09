-- 069: regions (spec 062). A US state, or any other area, becomes a place of kind
-- 'region': the parent of its top-level towns and metros, so /sessions/texas is a
-- place page and a place's tune rollup covers the state. A region is never a path
-- prefix (places.path_prefixes keeps kind 'place' only), so no path changes.
--
-- Schema only. scripts/migrate_062_regions.py creates the regions and sets the
-- parents (dry run by default):
--
--     psql "$PROD_URL" -f schema/069_place_regions.sql
--     DATABASE_URL="$PROD_URL" python3 scripts/migrate_062_regions.py
--     DATABASE_URL="$PROD_URL" python3 scripts/migrate_062_regions.py --apply
--
-- Idempotent.

BEGIN;

ALTER TABLE place DROP CONSTRAINT IF EXISTS place_kind_check;
ALTER TABLE place ADD CONSTRAINT place_kind_check
    CHECK (kind IN ('place', 'festival', 'region'));

COMMIT;
