#!/bin/bash
# Run only for the owner's trusted, developer-paired iPhone. No secrets in the app bundle.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
device=${1:?请指定已信任的 iPhone UDID}
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
build="$HOME/Library/Developer/Xcode/DerivedData/DaymarkPersonal"
xcodebuild -project Daymark.xcodeproj -scheme Daymark -configuration Debug \
    -destination "platform=iOS,id=$device" -derivedDataPath "$build" build
app="$build/Build/Products/Debug-iphoneos/Daymark.app"
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
expected=$(awk -F '[[:space:]]*=[[:space:]]*' '/^DAYMARK_APP_ID[[:space:]]*=/ {print $2}' Signing.local.xcconfig)
[[ -n "$expected" && "$bundle" == "$expected" ]]
xcrun devicectl device install app --device "$device" "$app"
stage=$(mktemp -d)
trap 'rm -f "$stage/Daymark-link"; rmdir "$stage"' EXIT
# Copy only through the developer pairing, never via Bonjour or build settings.
security find-generic-password -s app.daymark.lan.v1 -a local-group -w > "$stage/Daymark-link"
grep -Eq "^[A-Za-z0-9+/]{43}=$" "$stage/Daymark-link"
xcrun devicectl device copy to --device "$device" --domain-type appDataContainer \
    --domain-identifier "$bundle" --source "$stage/Daymark-link" --destination Library/Caches/Daymark-link
xcrun devicectl device process launch --device "$device" "$bundle"
