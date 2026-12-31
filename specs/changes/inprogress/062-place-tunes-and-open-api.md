# 062: What a place plays, and an open read API

**Date:** 2026-12-04
**Status:** DEPLOYED (2026-12-09). Schema 069, the deploy, the region migration (15 regions, 25 towns) and the metros are done in production; the requester has their answer. See "As built" at the end. The decisions below were made by the product owner on 2026-12-04.

## Why

A Ceol user wanted to put every Texas session together and answer questions Ceol's data
can answer and no other source can:

- the top 50 tunes in Texas;
- the most common reels, and the most common jigs;
- what is popular in each city;
- how much the repertoires of Austin, Houston, Waco and Fort Worth overlap.

Their tool could see the session directory but not the tunes. Most of what they needed
was already public JSON, but nothing said so, and getting it took three calls and some
knowledge of how the pages work:

- the directory is `GET /api/sessions/with-today-status`;
- a session's repertoire comes from `/detail` (the first 20 tunes) and then
  `/tunes/remaining` (the rest);
- the CSV export needs a list of tune ids in a POST body.

Nothing lists the tunes by place, and Texas isn't a place at all. It is the text `area`
on each town (spec 055).

This is the social layer Ceol exists for: what is actually played, and where. It
belongs on Ceol's own pages, not only in other people's spreadsheets. This spec does both:

1. **An open read API**, documented and stable, that a script can use without reading
   our frontend.
2. **A Tunes tab on place pages** (`/sessions/austin`, `/sessions/texas`), which ranks
   what the sessions there play.

## Decisions

Made by the product owner, 2026-12-04.

- **States and other regions become places.** A new place kind, `region`, is the parent
  of top-level towns and metros. `/sessions/texas` is a place page like
  `/sessions/austin`, and every rollup covers it. A region slug that clashes with a town
  takes a suffix.
- **Each session counts equally in a ranking.** A tune's score at one session is the
  share of that session's logged nights it was played on. Its score in a place is the
  sum of those shares over the place's sessions. Sessions with fewer than 5 logged
  nights are left out of the score. Raw plays, nights and session counts are still in
  the payload.
- **The new endpoints are additive-only and held by contract tests**, under the same
  rule as the native surface (spec 052). There is no `/v1` prefix.

## What production looks like (2026-12-04)

- 31 places and 52 sessions. Every session has a place, so the spec 055 migration has run.
- 20 sessions are in Texas. Austin Mueller is 17,231 of the roughly 24,000 Texas plays
  (209 logged nights). After it come Lockhart Arts & Craft (1,873), Lockhart O'Donnell's
  (1,450) and Houston Hugh O'Connor's (573). Seven Texas sessions have no logs. With raw
  totals, a "Texas top 50" is Mueller's top 50, which is why scores are per session.
- No Texas town has a parent, so there are no metros yet.
- Data to fix (see "Cleanup"):
  - `Miidlothian`, a misspelled second Midlothian (`miidlothian/oflahertys-irish-music-retreat`);
  - an area stored as `CO` where every other one is spelled out;
  - `middletown/hotel`, filed under Texas, possibly wrongly.

## Regions

### Schema

`place.kind` gains `'region'`:

```sql
ALTER TABLE place DROP CONSTRAINT place_kind_check;
ALTER TABLE place ADD CONSTRAINT place_kind_check
    CHECK (kind IN ('place', 'festival', 'region'));
```

A region row has `name` = the area ("Texas"), `area` = the same, `country` set, and no
parent for now. A country level could be added the same way later.

### Rules

- **A region is never a path prefix.** `path_prefixes()` already keeps only
  `kind = 'place'`, so `texas/mueller` is not a path, and no path changes when a town
  gains a region.
- **The parent of a top-level town or metro is the region for its (area, country).**
  This holds when a town is created (`resolve_town`, the admin's create) and when an
  admin edits a town's area. A town under a metro gets no direct region; it reaches the
  region through the metro. A town with no area stays at the top level.
- **The region is created on demand**, at `slugify(area)`. If that slug is taken, it
  gets the country's suffix (`georgia-united-states`), then a number.
- **`check_parent`** accepts a region as a parent of a town or metro. A region's parent
  may only be another region (none exist yet), and a festival is never under a region.
- **Resolution:** `/sessions/texas` resolves to `{"kind": "place", "place": <region>}`
  by the existing one-segment branch. Each check that a place is a town (`kind ==
  "place"`) is read again: it means either "may hold sessions" (a region may not) or
  "may be scoped to" (a region may). The directory's `?place=` takes a region.
- **The admin Places page** lists regions under their own heading. An admin can rename
  a region. A region with no children can be deleted.

### Migration

`scripts/migrate_062_regions.py`, idempotent, dry run by default:

1. For each distinct `(area, country)` on a top-level `kind = 'place'` row, find or create
   the region.
2. Set each top-level town or metro's `parent_place_id` to its region.
3. Print what it did.

## Score

For a session *s* with *N(s)* logged nights, where a logged night is an instance with
at least one countable row (`person_scope.SIT_COUNTABLE`, `record_type = 'tune'`), and a
tune *t* played on *n(s,t)* of those nights:

- `share(s,t) = n(s,t) / N(s)`, a number from 0 to 1;
- `score(P,t)` = the sum of `share(s,t)` over the sessions in place *P* (including
  places under it) with *N(s) ≥ 5`.

A score of 2.4 means "as common as being played on every night at 2.4 sessions". Shares
count nights, not plays, so a tune played twice in one night counts once.

Only linked rows (`tune_id IS NOT NULL`) count, as on the Logs tab's filter. Name-only
rows have no identity to group by.

Every row also carries `sessions` (how many sessions in the place have ever played it,
including those under the threshold), `nights` (the sum of n(s,t)) and `plays` (the
countable rows). An API caller who wants a different weighting has what they need.

The threshold (5) is a module constant, returned in the payload as `min_logged_nights`
so a reader knows which sessions were scored.

## The open read API

Everything here is `@public_api` and returns no personal data. Names come from the
session's alias where a session has one. In a place's rollup, the name is the tune's
canonical name.

### `GET /api/sessions/<path>/tunes`

A session's whole repertoire in one call.

```json
{
  "success": true,
  "session": { "path": "austin/mueller", "name": "…", "place": { …place object… } },
  "logged_nights": 209,
  "tunes": [
    { "tune_id": 1, "name": "The Silver Spear", "type": "Reel",
      "plays": 140, "nights": 132, "share": 0.632, "tunebook_count": 4200,
      "last_played": "2026-11-27" }
  ]
}
```

- Ordered like the Tunes tab: plays, then tunebook count, then name.
- `?type=reel` filters by tune type, case-insensitive, by the type's English name.
- `?format=csv` returns the same rows as CSV
  (`tune_id,name,type,plays,nights,share,tunebook_count,last_played`), with a filename.
- The route is GET. The existing `POST /api/sessions/<path>/tunes` (add a tune) stays.

### `GET /api/places/<slug>/tunes`

What a place plays: the place and every place under it.

```json
{
  "success": true,
  "place": { …place object, with children… },
  "min_logged_nights": 5,
  "sessions": [
    { "path": "austin/mueller", "name": "…", "town": "austin",
      "logged_nights": 209, "scored": true }
  ],
  "tunes": [
    { "tune_id": 1, "name": "The Silver Spear", "type": "Reel",
      "score": 2.41, "sessions": 6, "nights": 180, "plays": 199 }
  ]
}
```

- Ordered by score, then sessions, then name.
- `?type=`: as above. `?limit=`: 1–1000, default 200.
- `?detail=sessions` adds `by_session: [{path, nights, share}]` to each tune. That is
  what an overlap comparison needs, without a call per session.
- `?format=csv` returns the tune rows. With `detail=sessions`, it returns one row per
  (tune, session), so the file is the long form.
- A festival slug returns 404. A festival's years are sessions, but a festival is
  not a geography.

### `GET /api/places`

Every place, for a script that starts from the top: slug, name, kind, area, country,
parent, child count, session count. This is the admin payload's public subset, without
`paths` or anything an admin needs only for editing.

### `GET /api/sessions/with-today-status?place=<slug>`

Unchanged, except that a region is now a valid `place`. (It is the directory, and stays
as it is.)

### Contract

- `specs/api/open-data.yaml` (OpenAPI 3.1) describes the four endpoints above.
- `tests/contract/test_open_data.py` checks each response against it, as
  `test_native_surface.py` does. Additive-only: a new field is fine; a removed or
  renamed field fails the test.
- `/help/data`, in English and Irish, describes the endpoints in plain words, with a
  curl example and the meaning of `score`, and links the YAML.
- Caching: `Cache-Control: public, max-age=300` on all four. These are aggregates, and
  five minutes of staleness costs nothing.

## The place page's Tunes tab

`/sessions/<place>` (the scoped directory in `frontend/src/sessionsdir/`) gains two tabs,
**Sessions** (today's page) and **Tunes**, in the kit's tab style. The page's
`__PAGE_DATA__` carries the directory as it does now. The Tunes tab fetches
`/api/places/<slug>/tunes?detail=sessions` the first time it is opened. The tab is
`/sessions/<place>/tunes`, so it can be linked.

The Tunes tab:

- a type filter (All, Reels, Jigs, Polkas, Hornpipes, Slides, Slip jigs, …: the types
  present) and a name search;
- one row per tune, using the kit's `Row`: the name, the type, and "played at 6
  sessions". The score is the sort order and is not shown as a number;
- tapping a row opens the tune drawer, as elsewhere. Its new section, "Played here",
  lists the sessions that play the tune in this place, each with "on 63% of nights",
  linked to the session;
- a footnote saying how the list is ordered, and that sessions with fewer than 5 logged
  nights count toward "played at" but not the order;
- an Export button using the existing export bar (`lib/ExportBar.svelte`, `lib/export.js`), served by
  the new endpoint's CSV;
- empty state: "No logged nights here yet."

A region page's heading lists its towns and metros as links (the `children` it already
shows). The unscoped directory links each row's place name to its town page as now,
and adds the region beside it ("Austin, Texas"), linked to the region page.

The iOS app: BUILT 2026-12-29 (`ios/Ceol/Ceol/PlaceView.swift`, rules in
`CeolKit/Sources/CeolLogic/PlaceTunesRules.swift`, `PlaceUITests`). A place has a screen
with the same two tabs. It is reached from a long press on a session's row (not a tap on
the town as on the web: the town's text took taps meant for the session), from a
session's details, from a place's link (`/api/resolve` kind place), and from one place to the next (a
region's towns, a town's region). The Tunes tab has the search, the type filter, a row
that opens to "on 63% of nights" per session, and "Tune details" for the tune's sheet;
it has no CSV link (the web and `/help/data` have it). `native-surface.yaml` gained
`GET /api/places/{slug}/tunes` (`getPlaceTunes`), `?place=` on `listSessions`, and
`place` (a `PlaceHeading`, with `children`) on the scoped directory.

## Cleanup

Production data changes, each run by hand with the owner's go-ahead:

1. **DONE 2026-12-09** (`scripts/oneoff_062_oflahertys_cleanup.py`). Two strays were
   folded into the O'Flaherty's 2026 festival year, where they belonged:
   - `miidlothian/oflahertys-irish-music-retreat` was created by accident at 9:48pm on
     Sat 10-24 during the play-alongs. The night it meant is already instance 695 (the
     play-along with John Wynne), with its tunes. The stray had one empty instance.
     Its creator became a festival member, and the stray and the misspelled place
     `miidlothian` were deleted.
   - `middletown/hotel` is the hotel session where the instructors stay. Its nights
     were already logged into the festival. The stray session (no instances) and the
     place `middletown` were deleted. The festival's hotel nights are now "Friday Hotel
     Session" (#730), "Saturday Hotel Session" (new and empty, #811) and "Sunday Hotel
     Session" (#742).
   Both old paths 301 to `oflahertys/2026`. `/sessions/oflahertys` is unchanged.
2. **`CO` → `Colorado`**: run `normalize_area` over every place's `area`; this is
   already the rule on write.
3. **Metros** (DONE 2026-12-09): `dfw` ("Dallas–Fort Worth") over Fort Worth and
   Midlothian; `waco` over Lorena; both under `texas`. No session paths changed, and
   `/sessions/waco/waco-irish-session` 301s to `lorena/waco-irish-session` through the
   metro alias. Festival years count as sessions in the rollup, so DFW's ranking
   includes O'Flaherty's 2025 and 2026.

## Bilingual

Every new string follows spec 057: the Svelte strings through `t()` with Irish in
`frontend/src/lib/i18n/ga/`, and the server's `api_error` and CSV headers through `_()`.
CSV column names stay English: they are field names, the same in the JSON. The help page
has an Irish twin. Tune, session and place names are data and are not translated.

## Build order

1. **Score and API.** `services/place_tunes.py` (the score, one query per call, the
   descendant set by a recursive CTE), the `serializers.py` payload builders, the two
   tune endpoints and `/api/places`, CSV. Unit tests for the score's arithmetic and
   threshold, then API tests against the seed database.
2. **Regions.** Schema 069, the `places.py` rules (region on create, area edit, the
   `check_parent` widening, the reading of each `kind == "place"` check), the
   migration script, the admin page's region heading. Tests: a new town lands under its
   region; a region is never a path prefix; `/sessions/texas` resolves.
3. **Contract.** `specs/api/open-data.yaml`, `tests/contract/test_open_data.py`.
4. **Place page Tunes tab.** `sessionsdir` tabs, the Tunes tab, the drawer's "Played
   here", the export, the directory's region link, Irish. Vitest for the filter and
   sort logic.
5. **Help.** `/help/data` and its Irish twin. A line in the release notes.
6. **Production.** Run schema 069 and the region migration. Do the cleanup.
   Answer the user who asked, with the endpoints.

## Tests

- The score: shares, the sum, a session under the threshold that counts in `sessions`
  but not in `score`, a tune played twice on one night counting once, deleted and break
  rows ignored, unlinked rows ignored.
- The rollup: a tune at a town under a metro under a region appears in all three.
- `/api/sessions/<path>/tunes` returns every row (no 20-row page). Its `plays` match the
  Tunes tab's `play_count` for the same session.
- CSV: headers, quoting of a name with a comma, the long form with
  `detail=sessions`.
- Regions: creation on a new town; slug clash suffix; re-parent on area edit; never a
  path prefix; festival slug → 404 on the place endpoint.
- Contract: each endpoint against `open-data.yaml`.
- Vitest: the Tunes tab's filter and search.

## Out of scope

- Comparing two places side by side in the UI (the overlap question). The API's
  `detail=sessions` answers it for anyone with a script. A page for it waits until
  someone asks for one.
- Time windows ("this year's top tunes"). Possibly a `?since=` later, additively.
- Sets: which tunes are played together.
- An API key or rate limit. These are cheap, cached, public aggregates. Revisit if
  traffic says so.

## As built (2026-12-09)

Where the build differs from the plan above, the build wins:

- **The Tunes tab doesn't add a section to the tune drawer.** A row expands in place
  to list the sessions that play the tune ("on 63% of nights", each linked to the
  tune on that session's page), and a "Tune details" button opens the app-wide
  drawer as the /tunes page does. That leaves the shared drawer unchanged.
- **Export is a "Download as CSV" link** to the API's CSV, carrying the type filter.
  It doesn't use the export bar: the bar's POST-with-ids contract adds nothing for a
  list that is already a public GET.
- **`GET /api/open-data.yaml`** serves the contract file, and `/help/data` links to
  it, because the repository isn't public.
- **A routing fix that predates this spec.** `GET /api/sessions/<path>/<date>/tunes`
  used a bare `<date>`, which matched any text, so it took
  `/api/sessions/austin/mueller/tunes` as path `austin` with date `mueller`. Its
  converter is now `isodate` (YYYY-MM-DD only). Nothing in the web or the app calls
  that endpoint.
- **CORS:** the open endpoints send `Access-Control-Allow-Origin: *`, so a page on
  another site can read them. They carry no cookies' worth of personalization.
- **Seed data** has the four regions as parents of the seeded towns, as production
  will after the migration.
- **The native surface's `Place.kind`** gained `region`. A town's `parent` is now
  its region. An app build from before this change that resolves `/sessions/texas`
  will meet a kind it doesn't know. The next build regenerates the client from the
  symlinked YAML.
- **Denver.** The production preview found Denver stored as area "CO", country
  "Denver". `migrate_062_regions.py` fixes that row explicitly (`FIXES`) before
  normalizing, so it lands under Colorado, United States.

### Production, in order

1. `psql "$PROD_URL" -f schema/069_place_regions.sql`. The old code ignores the new
   kind.
2. Deploy.
3. `DATABASE_URL="$PROD_URL" python3 scripts/migrate_062_regions.py` (dry run), then
   `--apply`. This comes after the deploy because the old admin page can't edit a town
   whose parent is a region. Rerunning finds nothing to do.
4. Metros (Cleanup 3). Done with `places.create_place` / `update_place` from a one-off
   script; the Places admin page does the same.
5. Answer the person who asked, with `/help/data` and
   `https://ceol.app/api/places/texas/tunes?detail=sessions&format=csv`.

### Tests

`tests/unit/test_place_tunes_062.py` (the score), `tests/integration/test_open_data_062.py`
(the endpoints), `tests/integration/test_regions_062.py` (regions),
`tests/contract/test_open_data.py` (the contract), and
`frontend/tests/sessionsdir.placetunes.test.js` (the tab's filters).

