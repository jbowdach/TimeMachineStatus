#!/bin/bash
set -euo pipefail
umask 077

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

[[ $# == 1 && $1 =~ ^30\.[1-9][0-9]*$ ]] ||
    fail "Usage: $0 30.N (positive build suffix)"
build=$1
cd "$(dirname "$0")/.."
[[ -z $(git status --porcelain) ]] || fail "The checkout must be clean."

# Local property list. All paths are absolute. packageCache is optional.
config="$HOME/Library/Application Support/TMSFork/config"
[[ -r "$config" ]] || fail "Missing local config: $config"
feed_url=$(plutil -extract feedURL raw -o - "$config")
[[ "$feed_url" =~ ^https://[^/?#[:space:]]+(/[^?#[:space:]]*)?/appcast\.xml$ ]] ||
    fail "feedURL must be an HTTPS URL ending in /appcast.xml."
feed=$(plutil -extract feedDirectory raw -o - "$config")
release_root=$(plutil -extract releaseDirectory raw -o - "$config")
appcast_tool="$(plutil -extract sparkleDirectory raw -o - "$config")/bin/generate_appcast"
identity=$(plutil -extract signingIdentity raw -o - "$config")
team=$(plutil -extract developmentTeam raw -o - "$config")
[[ "$feed" == /* && "$release_root" == /* && -x "$appcast_tool" ]] ||
    fail "Configure absolute release and feed directories and the Sparkle tools."

mkdir -p "$feed" "$release_root"
feed_lock="$feed/.release-lock"
mkdir "$feed_lock" || fail "A feed release is in progress."
cleanup() {
    rm -f "$feed_lock/$zip_name" "$feed_lock/appcast.xml"
    rmdir "$feed_lock"
}
trap cleanup EXIT

appcast="$feed/appcast.xml"
zip_name="TimeMachineStatus-$build.zip"
[[ ! -e "$feed/$zip_name" ]] || fail "This build already has a download."
if [[ -e "$appcast" ]]; then
    python3 - "$appcast" "$build" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
root = ET.parse(sys.argv[1]).getroot()
build = sys.argv[2]
for item in root.findall("./channel/item"):
    version = item.findtext(namespace + "version")
    if not version:
        enclosure = item.find("enclosure")
        version = enclosure.get(namespace + "version") if enclosure is not None else None
    if not version or not re.fullmatch(r"30\.[0-9]+", version):
        sys.exit("The appcast contains an unrecognized build number.")
    if int(build.split(".")[1]) <= int(version.split(".")[1]):
        sys.exit("The build must be newer than every build in the appcast.")
PY
fi

work="$release_root/$build"
mkdir -p "$work"
[[ ! -e "$work/TimeMachineStatus.xcarchive" && ! -e "$work/export" ]] ||
    fail "Archive or export already exists. Move it aside before retrying."
options=()
if package_cache=$(plutil -extract packageCache raw -o - "$config" 2>/dev/null); then
    options=(-clonedSourcePackagesDirPath "$package_cache" -disableAutomaticPackageResolution)
fi
xcodebuild archive -project TimeMachineStatus.xcodeproj -scheme TimeMachineStatus \
    -configuration Release -destination 'generic/platform=macOS' \
    -archivePath "$work/TimeMachineStatus.xcarchive" -derivedDataPath "$release_root/DerivedData" \
    "${options[@]}" CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity" \
    "DEVELOPMENT_TEAM=$team" PROVISIONING_PROFILE_SPECIFIER= \
    "CURRENT_PROJECT_VERSION=$build" "TMS_FEED_URL=$feed_url"

python3 - "$work/ExportOptions.plist" "$identity" "$team" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "wb") as output:
    plistlib.dump(dict(method="developer-id", destination="export", signingStyle="manual",
                       signingCertificate=sys.argv[2], teamID=sys.argv[3]), output)
PY
xcodebuild -exportArchive -archivePath "$work/TimeMachineStatus.xcarchive" \
    -exportOptionsPlist "$work/ExportOptions.plist" -exportPath "$work/export"

app="$work/export/TimeMachineStatus.app"
plist="$app/Contents/Info.plist"
codesign --verify --deep --strict --verbose=2 "$app"
[[ $(plutil -extract CFBundleVersion raw -o - "$plist") == "$build" &&
   $(plutil -extract CFBundleShortVersionString raw -o - "$plist") == 0.3.0 &&
   $(plutil -extract SUFeedURL raw -o - "$plist") == "$feed_url" ]] ||
    fail "The exported app has unexpected build or feed metadata."

# Generate against a private copy. Publish the signed download before the appcast.
stage="$work/feed"
mkdir "$stage"
[[ ! -e "$appcast" ]] || cp -p "$appcast" "$stage/appcast.xml"
shopt -s nullglob
for old_zip in "$feed"/*.zip; do
    cp -p "$old_zip" "$stage/"
done
ditto -c -k --keepParent "$app" "$stage/$zip_name"
"$appcast_tool" --account tms-fork --download-url-prefix "${feed_url%/*}/" \
    --maximum-versions 0 --maximum-deltas 0 "$stage"

python3 - "$stage/appcast.xml" "$stage/$zip_name" "$feed_url" "$build" <<'PY'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
appcast, archive, feed_url, build = sys.argv[1:]
archive = Path(archive)
url = feed_url.rsplit("/", 1)[0] + "/" + archive.name
for item in ET.parse(appcast).findall("./channel/item"):
    enclosure = item.find("enclosure")
    if enclosure is None or enclosure.get("url") != url:
        continue
    version = item.findtext(namespace + "version") or enclosure.get(namespace + "version")
    if (version == build and enclosure.get(namespace + "edSignature") and
            enclosure.get("length") == str(archive.stat().st_size)):
        break
else:
    sys.exit("The generated appcast has no signed enclosure for this build.")
PY

cp -p "$stage/$zip_name" "$feed_lock/$zip_name"
cp -p "$stage/appcast.xml" "$feed_lock/appcast.xml"
mv "$feed_lock/$zip_name" "$feed/$zip_name"
mv -f "$feed_lock/appcast.xml" "$appcast"
printf 'App: %s\nAppcast: %s\nDownload: %s\n' "$app" "$appcast" "$feed/$zip_name"
