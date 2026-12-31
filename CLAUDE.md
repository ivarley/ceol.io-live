# CLAUDE.md

## What Ceol is for

Ceol (ceol.app; formerly ceol.io) is a companion to thesession.org for players of Irish traditional music: it tracks the tunes you know and are learning, the sessions you play at, and what was actually played at each of those sessions. thesession.org holds the world's tune data; Ceol holds the social layer — what is really played, where, and by whom.

The user-facing version of this lives at `/help` (`templates/help.html`, Irish in `templates/ga/help.html`). Keep them in step.

## Work Process

The high level view of the system is documented in the /specs directory. Before beginning work on any task, read any specs that are relevant to the task.

## Two languages (spec 057)

Every string a person reads exists in English and Irish. This holds for all work, new or changed, on every surface: web pages, the iOS app, the sentences the API returns, emails and help.

- **Web (Svelte):** wrap text in `t('…')` / `tn(n, 'one', 'other')` (or `tc(context, '…')` where one English word needs two Irish ones) from `frontend/src/lib`, format dates with `formatDate()`, and add the Irish to the area's file in `frontend/src/lib/i18n/ga/`.
- **Server and Jinja:** wrap text in `_('…')` (in Python, every `api_error()` / `flash()` message and `"message"`/`"error"` value; the module carries `# i18n-converted`), then `make i18n-extract`, write the Irish in `translations/ga/LC_MESSAGES/messages.po` (`scripts/i18n_po.py set`), then `make i18n-compile`.
- **Help pages:** prose is written once per language: `templates/help_x.html` and its Irish twin `templates/ga/help_x.html` (routes render `i18n.localized(name)`). Change both together; a new page or release-notes month needs its twin in the same change. The shared frame `help_base.html` uses `_()`.
- **Blog posts:** the same as help: a post is `templates/blog/<slug>.html` and its twin `templates/ga/blog/<slug>.html` (body fragments), with its title, summary and date in both languages in `blog.py`. `/blog`, `/blog/<slug>` and the RSS feed `/blog/rss` (`?lang=ga` for the Irish feed) render from those. A system admin emails a post to the update subscribers from the post's page (`POST /api/blog/<slug>/send`, once per post, each reader in their language; `email_message.blog_slug`, migration 066).
- **iOS:** `Text("…")` and other SwiftUI literals localize themselves; any other text a person reads goes through `tr("…")` (`ios/Ceol/Ceol/L10n.swift`). Write the Irish in `ios/Ceol/i18n-ga/*.json`, then `make ios-strings` syncs `Localizable.xcstrings` from the build and applies it. CeolKit logic held to shared fixtures keeps its English; the view translates its output.
- **What not to translate:** names of tunes, sessions, places and people (data), and the language names themselves.
- **Review and terms:** Claude drafts the Irish and marks it for review (`"review": true` in ga.json, `#, review` in the .po). Use the terms in [the Irish glossary](specs/current/ui/irish-glossary.md).
- **Enforcement:** `tests/unit/test_i18n_catalogs.py` and `frontend/tests/i18n.test.js` fail when a marked string has no Irish, and when a converted file still has bare English. A converted file carries the marker `i18n-converted` in a comment (`{# i18n-converted #}` in a template); a new file is written converted.

## Quick Reference

**Stack**: Flask 3.1 + PostgreSQL + Svelte 5 (interactive pages) + Jinja2 shells + Bootstrap 4.5 (legacy pages)
**Entry**: `app.py` | **Routes**: `web_routes.py` (HTML), `api_routes.py` + `api_person_tune_routes.py` (JSON), `api_app_routes.py` (native auth handshake, `/api/me`, `/api/app-config`, `/api/home`, `/api/resolve`), `live_logging_routes.py` (live-logging ops + the `/api/tunes/*` search family), `recording_routes.py` (audio segmenter)
**Payloads**: `serializers.py` — one function per payload; the page shell's embedded `__PAGE_DATA__` and the API return the same dict (spec 035)
**API auth**: `api_auth.py` — `@api_login_required` / `@api_admin_or_self_required` / `@public_api`; `api_error()` is THE error envelope (`{success:false, error, message, code}`); Bearer tokens via `app.py` request_loader, minted by the native login (`X-Ceol-Client` header)
**Native surface**: `specs/api/native-surface.yaml` (OpenAPI) + `tests/contract/test_native_surface.py` — the endpoints a native client may depend on; additive changes only (spec 052)
**Frontend**: `frontend/src/<page>/` + shared kit `frontend/src/lib/` → Vite builds to `static/<page>/` (gitignored, rebuilt on deploy); how-to: [Svelte Pages](specs/current/ui/svelte-pages.md)
**Deploy**: Render.com (Gunicorn) | **DB**: `database.py` | **Auth**: `auth.py` (Flask-Login)

## Documentation Structure

### [UI Layer](specs/current/ui/README.md)
Frontend, templates, interactions, theming
- [Svelte Pages](specs/current/ui/svelte-pages.md) - Thin shell + `__PAGE_DATA__` + page bundle; how to add/change a page; the component kit
- [Templates & Pages](specs/current/ui/templates.md) - HTML structure, base layouts, shells vs. Jinja pages
- [Session Logging UI](specs/current/ui/session-logging.md) - Legacy pill editor, now UNREACHABLE (spec 035 Step 6 deletes it)
- [Theming](specs/current/ui/theming.md) - CSS variables (dark-only palette)
- [AJAX Patterns](specs/current/ui/ajax.md) - Serializer layer, API auth decorators, Bearer tokens

### [Data Layer](specs/current/data/README.md)
Database schema, models, persistence
- [Core Schema](specs/current/data/schema.md) - Tables, relationships, constraints
- [Session Model](specs/current/data/session-model.md) - Sessions, instances, recurrence
- [Tune Model](specs/current/data/tune-model.md) - Tunes, aliases, settings, linking
- [People & Attendance](specs/current/data/people-model.md) - Users, persons, attendance tracking
- [History & Audit](specs/current/data/history.md) - Audit trail tables and functions

### [Logic Layer](specs/current/logic/README.md)
Business logic, services, external integrations
- [Authentication](specs/current/logic/auth.md) - Login, registration, email verification
- [Session Management](specs/current/logic/session-logic.md) - Auto-creation, recurrence handling
- [Tune Services](specs/current/logic/tune-logic.md) - Search, linking, popularity tracking
- [Attendance System](specs/current/logic/attendance.md) - Check-in, roles, permissions (Feature 001)
- [Live Logging](specs/current/logic/live-logging.md) - Real-time multi-user session logging (Feature 024)
- [Offline Support](specs/current/logic/offline.md) - Service worker, offline bundle, tune-list op-queue, connection indicator
- [App Builds](specs/current/logic/app-builds.md) - The newest build of each app, and the cutoff that makes people update
- [External APIs](specs/current/logic/external-apis.md) - thesession.org, SendGrid
- [Active Sessions](specs/current/logic/active-sessions.md) - Real-time session tracking

### [Services Layer](specs/current/services/README.md)
Internal services, microservices, background jobs
- [ABC Renderer](specs/current/services/abc-renderer.md) - Node.js microservice for ABC → PNG
- [Active Sessions Cron](specs/current/services/active-sessions-cron.md) - 15-min job tracking live sessions
- [thesession.org Merge Sync](specs/current/services/thesession-merge-sync.md) - Weekly job auto-applying upstream tune merges (Feature 031); piggybacks the active-sessions cron
- [Streaming Service](specs/current/logic/live-logging.md) - Async SSE sidecar for live logging (Feature 024)

## Feature Index

- **Session Tracking**: [Data](specs/current/data/session-model.md) | [Logic](specs/current/logic/session-logic.md) | [UI](specs/current/ui/svelte-pages.md)
- **Attendance (Feature 001)**: [Data](specs/current/data/people-model.md) | [Logic](specs/current/logic/attendance.md)
- **Tune Management**: [Data](specs/current/data/tune-model.md) | [Logic](specs/current/logic/tune-logic.md)
- **Per-Instrument Tune Status**: [Data + UI](specs/current/data/people-model.md) (`person_tune_instrument` overrides, `person_instrument.is_auto`, canonical instruments in `instruments.py`)
- **User System**: [Data](specs/current/data/people-model.md) | [Logic](specs/current/logic/auth.md)
- **Recording Segmenter (Feature 050)**: [Spec](specs/changes/inprogress/050-recording-segmenter.md) — audio → per-tune timestamps at `/admin/recordings`, the training corpus for tune recognition. Supersedes the abandoned Feature 022 audio recording.
- **Live Logging (Feature 024)**: [Logic](specs/current/logic/live-logging.md) | [Spec](specs/changes/024-live-logging-architecture.md)
- **Offline Support**: [Logic](specs/current/logic/offline.md)
- **Native iOS readiness (Feature 052)**: [Spec](specs/changes/inprogress/052-native-ios-readiness.md) | [API conventions](specs/current/ui/ajax.md) | [Native surface](specs/api/native-surface.yaml) — section A (API/auth) BUILT; section B (web UI reshaping) has a clickable prototype and a 7-stage plan (spec §B8), stages 0-5 BUILT (kit Row/Toolbar/SectionHeader; the three session tabs; Home; the phone tab bar)
- **App Store readiness**: `/privacy` and `/support` (help pages, `help_privacy.html` / `help_support.html` and Irish twins: the App Store's privacy and support URLs; keep the policy in step with `ios/Ceol/Ceol/PrivacyInfo.xcprivacy` and the App Privacy answers); Report (guideline 1.2) in every app screen's "⋯" (`PageMenu`, `ReportView.swift`), the web menu, web `/me` and `/about`, all through `/report` or `POST /api/report`, which emails support@ceol.app. The app is iPhone-only (`TARGETED_DEVICE_FAMILY = 1`); `/samples` plays two session clips to try Listen with (`recording.LISTEN_SAMPLES`, cut into S3 by `scripts/make_listen_samples.py`)
- **Account Deletion (Feature 054)**: [Spec](specs/changes/inprogress/054-account-deletion.md) | [Data](specs/current/data/people-model.md) — `POST /api/me/delete-account`: the login and private data go at once, the name stays on rosters
- **Places and session paths (Feature 055)**: [Spec](specs/changes/inprogress/055-places-and-session-paths.md) | [Data](specs/current/data/session-model.md) — BUILT (`places.py`, `place_routes.py`, `schema/058_places.sql`, `scripts/migrate_055_places.py`, not yet run in production): a `place` table (towns, metros, festival prefixes), paths are exactly `{place}/{name-or-year}`, the place matcher, `path_redirect`, alias/redirect resolution, place pages (`/sessions/<town>`), the Places admin page (`/admin/places`), the `place` object in session payloads and the native surface. Still to do: run the migration in production, then drop `session.city/state/country`
- **Festival years (Feature 056)**: [Spec](specs/changes/inprogress/056-festival-years.md) — BUILT (`festivals.py`, `frontend/src/festival/`, `frontend/src/festivalpage/`): a festival is a `place` of kind festival whose years are sessions under its slug; `/sessions/<festival>` jumps to the near year or shows the picker; "Copy to a new year"; the year switcher (on the iOS year screen too, `yearSwitcher` in `SessionsViews.swift`); the sheet's festival mode; one directory row per festival
- **Bilingual interface (Feature 057)**: [Spec](specs/changes/inprogress/057-bilingual-interface.md) | [Glossary](specs/current/ui/irish-glossary.md) — BUILT (`i18n.py`, `frontend/src/lib/i18n/`, `translations/`, `ios/Ceol/i18n-ga/`, `templates/ga/`): the language setting and switch, the catalogs, the missing-string tests, the agreed glossary, the whole web interface, the iOS app, the server's messages, the emails (built in the recipient's language) and the help pages. The drafted Irish awaits the product owner's review
- **Finding a night's tunes on the server (Feature 053)**: [Design](specs/changes/inprogress/053%20files/find-tunes-on-the-server.md) — the segmenter's "Find the tunes automatically" (system admins, unlogged nights) queues a `listen_job` (`listen_job_routes.py`, schema 061); the listening service claims it, pauses for live listening, and posts the tunes with their confidence; `/admin/listen-jobs` lists every job. The service also prefers each session's own tunes, then popular ones (`/api/session-instances/<id>/known-tunes`)
- **Ceol Listen lab (Feature 053)**: [Spec](specs/changes/inprogress/053-ceol-listen-lab.md) | [`lab/`](lab/README.md) — tune-recognition lab: blackboard, experts, task bench, replay harness, and `lab listen` (the detector live behind a certainty meter). Not deployed; own venv in its worktree, own tests (`make lab-test`). The listening service (`listen/`) decides for the app; the app can also hear and decide on the phone with no connection (CeolKit's `CeolHearing` and `CeolDeciding`), from a decider file rebuilt weekly from thesession.org's dump (`lab/corpus/decider_file.py`, `jobs/publish_decider_data.py`, `GET /api/listen/decider-data`).
- **Listen on the web (Feature 061)**: [Spec](specs/changes/inprogress/061-web-listen.md) — stage 1 BUILT: the right to listen on the server (`user_account.can_listen_on_server`, migration 067), given on `/admin/people/<id>`, reported by `/api/me`, checked by the listening service and the iPhone's "Listening on" choice. Stage 2 BUILT: `/listen/test` streams the microphone to the listening service (`frontend/src/listentest/`, `GET /api/listen/connection`, the token in the service's start message); its field test at a session is to do. Stage 3 BUILT: `/listen` (`frontend/src/listenpage/`), the meter in Ad-hoc mode, reached from a fifth tab, Home's "What tune is this?" and the "Add a tune" searches (`TuneSearch` `offerListen`, `window.CEOL_LISTENS`). Stages 4-6 (Log mode, recording on the server, opening it up) to do
- **Listen, with a home of its own (Feature 059)**: [Spec](specs/changes/inprogress/059-listen-tab.md) — iOS only: the Listen tab (`ios/Ceol/Ceol/ListenScreen.swift`), Log mode (the meter logs a night's tunes) and Ad-hoc mode (it only says what is playing, offering the tune to your tunebook, a session's list or a night's log); Recent Tunes Heard; recording optional. A tune the meter logs by itself is provisional until a person checks it (`source='listen'`, `confidence` 99; `isProvisional`), on the web's meter too: thumbs down / thumbs up / next under the sure tune. While it figures there is one button, "Give a hint", and its sheet: the next tune has started, "This isn't a tune" (nothing named for a minute), "I know the name" (typed and matched as in a session log, `GET /api/tunes/match`; a tune picked is "this is it", else its words a hint, `NameHint`) and the type (a filter over the type and its like, `TYPE_FAMILIES` / `ListenWire.typeFamilies`): `tap` actions `none` (why `changed`), `not_tune`, `name` and `type`, kept alike in the listener (`lab/tools/listen.py`) and the phone's `Decider`; one layout on both, spec 059 "The meter's screens"
- **Move to ceol.app (Feature 058)**: [Spec](specs/changes/inprogress/058-move-to-ceol-app.md) — Phase 0 BUILT (`domains.py`): the login cookies' domain and the streaming address follow the request's host; `MOVE_TO_HOST` / `MOVE_FROM_HOSTS` / `MOVE_SWITCHED` turn on the move (`noindex` on the new host, then redirects, retired service workers and 308s on the old one, and a dismissible "Ceol has moved" banner on the new). Phases 1-4 (DNS, Render, SendGrid, the switch, wording) to do
- **The app without signing in (Feature 060)**: [Spec](specs/changes/inprogress/060-app-without-signing-in.md) — BUILT: the iOS app opens as a guest (`AppModel.Phase.guest`, `GuestViews.swift`); reading is open, and whatever needs an account opens the sign-in sheet (`askToSignIn`) and returns you to where you were. Notation images, the local tune preview and the decider data are `@public_api`, with a signed-out rate limit on the images
- **Export (web)**: `export_routes.py` + `export_pdf.py` — Me → "Export my data" → `/export` (chooser) → the real page in export mode (`/my-tunes?export=1`, `/sessions/<path>?tab=tunes|logs&export=1`): the page's own filters pick the rows, the export bar (`frontend/src/lib/ExportBar.svelte`, `lib/export.js`) POSTs the ids in display order to `POST /api/export/my-tunes` / `/api/export/sessions/<path>/tunes` / `/logs` and gets JSON, CSV or PDF back (`fpdf2`, fonts in `static/fonts/`); people in a log only for a member. `check: true` lists the notation images still to render so the client warms them through `GET /api/tunes/settings/<id>/image?kind=full` first. iOS has the same (`ios/Ceol/Ceol/Export.swift`, rules in `CeolKit/Sources/CeolLogic/ExportRules.swift`): Me → Export my data → the chooser, `AppModel.exporting` puts the Tunes tab or a session page in export mode, the `/check` twins and `getSettingImage` warm the PDF, the file goes to the share sheet; the endpoints are in the native surface
- **App builds and the cutoff**: [Logic](specs/current/logic/app-builds.md) — `clients.json` holds, per platform, the newest build in the store (`latest`), the cutoff (`min`) and where to update (`url`); `clients.py` reads it. **To make people update the apps, raise `min` and deploy**: the server then answers 426 to every `/api/` request from an older build (`refuse_old_apps` in `app.py`), and `/api/app-config` (never refused) says `force_upgrade` and `app`. The apps (`Updates` in the kits, `AppModel.mustUpdate`) keep their unsent work and show one screen until updated; a newer build shows as a dismissible banner on Home (once per `latest`) and as "Update available" on Me. Set `latest` with `python clients.py ios <build>` once a build is out in the store
- **Build check**: `build_info.py` → `GET /api/build`; the live logger shell carries `build` in `__LIVE_CONFIG__` and offers a reload (never automatic) when the two differ
- **Place tunes and the open read API (Feature 062)**: [Spec](specs/changes/inprogress/062-place-tunes-and-open-api.md) — DEPLOYED (`open_data_routes.py`, `services/place_tunes.py`, schema 069, `scripts/migrate_062_regions.py`; help at `/help/data`): regions (`place.kind = 'region'`, so `/sessions/texas`), a per-session-weighted tune ranking per place, `GET /api/sessions/<path>/tunes`, `GET /api/places/<slug>/tunes`, `GET /api/places` (additive-only, `specs/api/open-data.yaml`), a Tunes tab on place pages; the iOS app has the place page too (`ios/Ceol/Ceol/PlaceView.swift`, `getPlaceTunes` in the native surface)
- **Svelte UI Consolidation (Feature 035)**: [UI](specs/current/ui/svelte-pages.md) | [Spec](specs/changes/inprogress/035-svelte-ui-consolidation.md) — `/my-tunes`, `/sessions`, `/sessions/<path>`, `/me`, `/admin/people/<id>`, `/admin/sessions/<path>` migrated to Svelte shells

## Development

Run the app with [`./start`](start). It is idempotent and brings up everything the app needs from any state — Postgres, the venv, the webpack and Vite bundles, `.env`, the seeded local database, and the live-logging streaming sidecar — then runs the Flask dev server.

```bash
./start                   # run the app: http://localhost:3232
./start --reset-db        # drop and reseed the local database first
```

Two things `./start` gets right that a bare `flask run` does not:

- **`localhost`, not `127.0.0.1`.** The session cookie is host-scoped and the streaming sidecar authenticates with that same cookie, so mixing the two spellings kills live updates and nothing else — a miserable thing to debug. The e2e suite uses `localhost` too.
- **The streaming sidecar has to be running.** Without it live logging still accepts ops and catch-up on reconnect fills the gap, but nothing arrives live, which reads as "the logger is broken".

Port 3232 (not Flask's default) because another local app owns 5001 on this machine; override with `PORT`.

```bash
make install              # Python test/dev deps — ./start installs runtime deps only
make test                 # pytest + npm test + frontend Vitest
make test-e2e             # Playwright
make lint                 # flake8 + black --check
make format               # black
make reset-test-db        # drop and recreate the local database
make seed-test-db         # refresh seed data only
make help                 # every target
```

See [scripts/LOCAL_DEVELOPMENT.md](scripts/LOCAL_DEVELOPMENT.md) for detailed setup instructions.

**Test login**: `ian` / `password123` (admin) or `sarah_fiddle` / `password123` (regular user)

## Key Files

**Request handling**
- [`app.py`](app.py) - Flask app construction, Flask-Login setup, the Bearer-token `request_loader`, template filters, and the `add_url_rule` block that binds every route imported from the route modules
- [`web_routes.py`](web_routes.py) - every HTML page route; migrated pages are thin shells that call a serializer
- [`api_routes.py`](api_routes.py) - the bulk of the JSON API
- [`api_person_tune_routes.py`](api_person_tune_routes.py) - my-tunes / person-tune JSON API
- [`api_app_routes.py`](api_app_routes.py) - the app-shell API: token login / exchange / logout, `/api/me`, `/api/me/profile`, `/api/app-config`, `/api/home`, `/api/resolve`, the app→web handoff, the AASA file (spec 052)
- [`live_logging_routes.py`](live_logging_routes.py) - the live-logging referee: the server-authoritative op endpoint and its op vocabulary (spec 024)
- [`recording_routes.py`](recording_routes.py) - the recording segmenter's API (spec 050)
- [`export_routes.py`](export_routes.py) / [`export_pdf.py`](export_pdf.py) - My Tunes / session tunes / session logs as JSON, CSV or PDF, from the ids a page in export mode sends
- [`serializers.py`](serializers.py) - page/API payload builders; one function per wire shape, shared by the page shell's `__PAGE_DATA__` and the API (spec 035)
- [`api_auth.py`](api_auth.py) - API auth decorators, the `@public_api` marker, `api_error()` + the error envelope, `X-Ceol-Client` parsing

**Data and auth**
- [`database.py`](database.py) - connection handling, the history/audit writer, and shared query helpers
- [`auth.py`](auth.py) - User model, login, registration, email verification
- [`models/`](models) / [`services/`](services) - the few pieces that have been pulled out of the route modules (person-tune, person merge, thesession sync, merge scanning)
- [`schema/schema.md`](schema/schema.md) - complete database documentation

**Domain utilities**
- [`active_session_manager.py`](active_session_manager.py) - which session instances are currently live, and who is at them
- [`recurrence_utils.py`](recurrence_utils.py) / [`session_instance_auto_create.py`](session_instance_auto_create.py) - recurrence patterns, and creating upcoming instances from them
- [`timezone_utils.py`](timezone_utils.py) - UTC storage, per-session and per-user display conversion
- [`session_path.py`](session_path.py) / [`session_fields.py`](session_fields.py) - validation shared by both session write paths
- [`instruments.py`](instruments.py) - the canonical instrument vocabulary
- [`fractional_indexing.py`](fractional_indexing.py) - CRDT-compatible list ordering for tune sets
- [`recording.py`](recording.py) - session audio: S3 storage and waveform-envelope extraction (spec 050)
- [`email_utils.py`](email_utils.py) - SendGrid delivery

**Frontend and out-of-process**
- [`frontend/`](frontend) - Svelte sources (`src/<page>/`, shared kit in `src/lib/`), one Vite config per bundle; `frontend/tests/` is Vitest
- [`templates/`](templates) - Jinja2: page shells for Svelte pages, full pages for the legacy ones
- [`streaming/`](streaming) - async SSE sidecar for live logging (Starlette + asyncpg), deployed separately
- [`listen/`](listen/README.md) - the listening service (spec 053): a phone streams audio over a WebSocket, the lab's detector answers with the tune; deployed separately, own requirements
- [`jobs/`](jobs) - Render cron jobs: active-session tracking, thesession.org merge sync
- [`abc-renderer/`](abc-renderer) - Node.js microservice, ABC notation → PNG
- [`ios/`](ios/README.md) - the native iOS app (spec 052): `Ceol/` (Xcode, screens) and `CeolKit/` (Swift package: the API client generated from `native-surface.yaml`, the design tokens); `make ios-test`
- [`e2e/`](e2e) - Playwright specs; [`spike/`](spike) - standalone exploration scripts, deliberately excluded from pytest collection
