#!/bin/sh
# Archive the iPhone app and upload it to App Store Connect (TestFlight): `make ios-testflight`.
#
# Signing and the upload use an App Store Connect API key with the App Manager role (a
# Developer-role key can archive but cannot make the distribution certificate the upload
# needs), so nothing depends on an Apple ID signed into Xcode. The key comes from
# ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH in the environment, or from secrets/asc.env at
# the repo root (gitignored; ASC_ENV names another file). A relative ASC_KEY_PATH is read
# from the env file's folder.
#
# The build number goes up by one (CURRENT_PROJECT_VERSION in the project). On success the
# bump is left for you to commit as "iOS: build N"; on failure it is put back.
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
PROJECT=ios/Ceol/Ceol.xcodeproj
PBXPROJ=$PROJECT/project.pbxproj
TEAM=G2NCTV4C27

ASC_ENV=${ASC_ENV:-secrets/asc.env}
if [ -z "${ASC_KEY_ID:-}" ] && [ -f "$ASC_ENV" ]; then
  # shellcheck disable=SC1090
  . "$ASC_ENV"
  case "${ASC_KEY_PATH:-}" in /*|"") ;; *) ASC_KEY_PATH="$(cd "$(dirname "$ASC_ENV")" && pwd)/$ASC_KEY_PATH" ;; esac
fi
if [ -z "${ASC_KEY_ID:-}" ] || [ -z "${ASC_ISSUER_ID:-}" ] || [ -z "${ASC_KEY_PATH:-}" ]; then
  echo "No App Store Connect API key: set ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH, or write them in $ASC_ENV"
  exit 1
fi
[ -f "$ASC_KEY_PATH" ] || { echo "The key file $ASC_KEY_PATH is missing"; exit 1; }

OLD=$(grep -m1 -oE 'CURRENT_PROJECT_VERSION = [0-9]+;' "$PBXPROJ" | grep -oE '[0-9]+')
if [ "$(grep -oE 'CURRENT_PROJECT_VERSION = [0-9]+;' "$PBXPROJ" | sort -u | wc -l | tr -d ' ')" != 1 ]; then
  echo "The targets disagree on CURRENT_PROJECT_VERSION; make them one number first"; exit 1
fi
BUILD=$((OLD + 1))
sed -i '' "s/CURRENT_PROJECT_VERSION = $OLD;/CURRENT_PROJECT_VERSION = $BUILD;/g" "$PBXPROJ"
put_back() { sed -i '' "s/CURRENT_PROJECT_VERSION = $BUILD;/CURRENT_PROJECT_VERSION = $OLD;/g" "$ROOT/$PBXPROJ"; }

OUT=${OUT:-${TMPDIR:-/tmp}/ceol-testflight}
rm -rf "$OUT"; mkdir -p "$OUT"
cat > "$OUT/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
</dict></plist>
PLIST

echo "archiving build $BUILD (log: $OUT/archive.log)"
xcodebuild archive -project "$PROJECT" -scheme Ceol -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$OUT/Ceol.xcarchive" -derivedDataPath ios/.derived-release \
  -skipPackagePluginValidation -skipMacroValidation -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  > "$OUT/archive.log" 2>&1 || { grep -E "error:" "$OUT/archive.log" | sort -u; put_back; echo "archive failed; build number put back"; exit 1; }

echo "uploading (log: $OUT/export.log)"
xcodebuild -exportArchive -archivePath "$OUT/Ceol.xcarchive" -exportOptionsPlist "$OUT/export.plist" \
  -exportPath "$OUT/export" -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  > "$OUT/export.log" 2>&1 || { grep -E "error" "$OUT/export.log" | sort -u; put_back; echo "upload failed; build number put back"; exit 1; }

grep -E "Upload succeeded" "$OUT/export.log" | head -1
echo "build $BUILD is uploaded; it shows in TestFlight once Apple has processed it."
echo "commit the bump: git commit -m \"iOS: build $BUILD\" $PBXPROJ"
# clients.json tells the phones which build is the newest (specs/current/logic/app-builds.md).
# That is the App Store's build, not TestFlight's, so it is not written here.
echo "once build $BUILD is out on the App Store: python3 clients.py ios $BUILD, then commit and push clients.json"
