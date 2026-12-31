# App builds: the newest one, and the cutoff

The iPhone and Android apps know whether they are the newest build, and the server can
stop answering builds below a cutoff: for a change old builds cannot speak to, or a build
that loses work. The same design as Tsundoku's (its `specs/native.md` §8), fitted to
what Ceol already had (`X-Ceol-Client`, `/api/app-config`).

## To make people update

Raise `min` for the platform in `clients.json`, commit, and deploy. From that deploy on,
every build below it is refused. Usually the number to write is the build that carries
the fix. To take a cutoff back, lower it and deploy.

## A build is one number that only goes up

`CURRENT_PROJECT_VERSION` on the iPhone (66), the version code on Android. Each platform
counts by itself; the release scripts raise it (`scripts/ios_testflight.sh`,
`scripts/android_release.sh`). The version people read ("1.1") is not compared with
anything.

The app says what it is on every request: `X-Ceol-Client: ios/1.1 (build 66)` or
`android/1.1 (build 3)`. A build made on a developer's machine says `(build dev)`, is
never refused and is never told to update. So is any caller that names no build number:
the web, scripts, tests.

## `clients.json` is what the server knows

At the root of the repo, read by `clients.py`:

    {"ios":     {"latest": 52, "min": 0, "url": "https://apps.apple.com/app/id6817016920"},
     "android": {"latest": 0,  "min": 0, "url": "https://play.google.com/store/apps/details?id=app.ceol"}}

- `latest` is the newest build people can install **from the store**. Set it with
  `python clients.py ios 67` (it never lowers the number), commit and push, once the
  build is out. A TestFlight upload is not that: writing it then would tell everyone on
  the App Store build to update to something they cannot get. `0` means no build is out,
  and nobody is told anything.
- `min` is the cutoff, set by hand.
- `url` is where *Update* goes. It is the server's to say, so a change of store page
  changes this file and no app.

## What an app is told

`GET /api/app-config` carries it, for the platform asking:

    200 {…, "force_upgrade": false, "app": {"latest": 52, "min": 0, "url": "…"}}

`app` is null for a caller that is not an app. `force_upgrade` is true for a build below
`min`; it is the one thing builds from before `app` act on (iPhone builds up to 66 show
their "Time to update" screen at launch when it is true). This endpoint needs no sign-in
and is never refused: it is how a refused app hears that it no longer is.

The older `MIN_CLIENT_VERSION_<PLATFORM>` environment variables still set
`force_upgrade` by version name. Nothing sets them; a cutoff belongs in `clients.json`.

## Below the cutoff, everything is 426

Every `/api/` request from a build below its platform's `min`, other than
`/api/app-config`, is answered

    426 {"success": false, "code": "upgrade_required", "error": "…", "message": "…", "app": {…}}

by a `before_request` in `app.py`, before the token is looked at and before any handler
runs, so nothing an old build sends is done. The message is in the app's language. Pages
(`/help`, the web handoff) are not refused, and neither are the streaming sidecar and the
listening service, which are separate deployments.

## In the apps

`Updates` in the kit (`ios/CeolKit/Sources/CeolAPI/Updates.swift`,
`android/kit/api/.../Updates.kt`) holds this build and what the server last said;
`AppModel` shows it (`update`, `mustUpdate`, `checkRelease`).

- **A newer build:** a banner at the top of Home (for an account and for a guest), *A
  new version of Ceol is available*, with *Update*, which opens `url`, and an ✕. The ✕
  puts it away for that `latest` (kept on the phone: `showsUpdateBanner`,
  `dismissUpdateBanner`), so it is back only when there is a newer build still. It is on
  Home alone: not over a night being logged or the meter. The Me tab has a *Version*
  row, and under it *Update available*, which stays whether or not the banner was
  dismissed. Nothing else changes.
- **Below the cutoff:** one screen, *Time to update*, in place of the whole app, signing
  in included, with a button to `url`.
- **Nothing is thrown away.** A 426 is not a refusal of what was sent. The API client
  turns it into the failure a request with no connection has (`OutdatedBuild`,
  `OutdatedBuildException`), so the tunebook queue, a night's waiting ops and a recording
  waiting to upload wait as they do offline; the sign-in is kept. The build that replaces
  this one sends them.
- **What the server said is kept** in `release.json` beside what else the phone keeps, so
  a refused app is still refused when opened with no connection, and the new build,
  reading the same file, finds it is not.
- **The app asks again** (`/api/app-config`) at launch and each time it comes forward. A
  cutoff taken back lets the app in without anybody doing anything; a launch that
  stopped at the Update screen carries on from there.

Builds from before this (iPhone 1.0 build 52 through build 66) know only
`force_upgrade`, at launch: they show their update screen then, with no button. One left
running that meets a 426 treats it as any other refusal, and its tunebook queue drops the
change it was sending. A cutoff is safest once most people are on a build that has this.

## Tests

`tests/integration/test_app_builds.py` (the file, app-config, the 426);
`UpdatesTests.swift` / `UpdatesTest.kt` (the kit); `OfflineTests.swift` (a queued change
survives a 426 and goes once the build is let in; a launch stopped and carried on);
`UpdateUITests` on both (the Update screen, Me's rows, the banner and its dismissal). A debug build takes `-CeolAppBuild <n> -CeolAppLatest <n>
-CeolAppMin <n>` (launch arguments on the iPhone, intent extras on Android) for its build
number and the server's answer; the server is then not asked.
