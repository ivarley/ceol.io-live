"""Which builds of the apps there are, and which may still talk to the server
(specs/current/logic/app-builds.md).

`clients.json` at the root of the repo is the whole of it: for each platform the
newest build people can install (`latest`), the oldest one still let in (`min`), and
where a person goes to update (`url`). A cutoff is set by hand, by raising `min`, and
takes effect when it is deployed; `latest` is written with `python clients.py <platform>
<build>` once a build is out in the store. A build is one number that only goes up:
CURRENT_PROJECT_VERSION on the iPhone, the version code on Android.

An app says what it is on every request, `X-Ceol-Client: ios/1.1 (build 66)`. A build
below `min` is answered 426 on every /api/ request before anything else is looked at,
so it can neither read nor write. `GET /api/app-config` is always answered: it is how
a refused app hears that it no longer is. A development build (`(build dev)`) and a
caller that names no build are never refused.
"""

import json
import re
from pathlib import Path

FILE = Path(__file__).resolve().parent / "clients.json"
PLATFORMS = ("ios", "android")
STATUS = 426
CODE = "upgrade_required"
# Never refused, so a build that was told to update can hear it no longer has to.
ALWAYS_ANSWERED = ("/api/app-config",)

_HEADER = re.compile(r"^\s*([a-z]+)/\S*\s+\(build\s+([0-9]+)\)", re.IGNORECASE)

_loaded = None


def table():
    """The file, read again only when it has changed."""
    global _loaded
    stamp = FILE.stat().st_mtime
    if _loaded is None or _loaded[0] != stamp:
        _loaded = (stamp, json.loads(FILE.read_text()))
    return _loaded[1]


def release(platform):
    """What an app on this platform is told: `{latest, min, url}`. None for a
    platform there is no app for (the web)."""
    row = table().get(platform)
    if not isinstance(row, dict):
        return None
    return {
        "latest": int(row.get("latest") or 0),
        "min": int(row.get("min") or 0),
        "url": row.get("url") or None,
    }


def named(header):
    """The platform and build an X-Ceol-Client value names, `("ios", 66)`. None when
    it names no app or no build number (a development build, the web, a script)."""
    found = _HEADER.match(header or "")
    if not found or found.group(1).lower() not in PLATFORMS:
        return None
    return found.group(1).lower(), int(found.group(2))


def below_cutoff(header):
    """The release to tell a caller whose build is below its platform's cutoff;
    None for everybody else."""
    who = named(header)
    if who is None:
        return None
    told = release(who[0])
    return told if told and who[1] < told["min"] else None


def refused(path, header):
    """The release to answer a 426 with, when this request comes from a build below
    its platform's cutoff."""
    if not path.startswith("/api/") or path in ALWAYS_ANSWERED:
        return None
    return below_cutoff(header)


def set_latest(platform, build, file=FILE):
    """A build is out: `python clients.py ios 67`. Never lowers the number."""
    data = json.loads(Path(file).read_text())
    data[platform]["latest"] = max(int(build), int(data[platform].get("latest") or 0))
    Path(file).write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    import sys

    if len(sys.argv) != 3 or sys.argv[1] not in PLATFORMS or not sys.argv[2].isdigit():
        sys.exit("usage: python clients.py ios|android <build>")
    set_latest(sys.argv[1], int(sys.argv[2]))
    print(
        f"clients.json: the newest {sys.argv[1]} build is {release(sys.argv[1])['latest']}. "
        "Commit and push it to tell the phones."
    )
