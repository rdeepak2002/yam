#!/bin/bash
# Check the packaged app, including which connection code made it into the executable.
set -euo pipefail
app=${1:?Pass the built YAMMobile.app}
info="$app/Info.plist"
manifest="$app/PrivacyInfo.xcprivacy"
plutil -lint "$info" "$manifest"
for key in NSLocalNetworkUsageDescription NSCameraUsageDescription CFBundleShortVersionString CFBundleVersion; do
    test -n "$(plutil -extract "$key" raw "$info")"
done
test "$(plutil -extract NSPrivacyTracking raw "$manifest")" = false
plutil -extract NSPrivacyAccessedAPITypes json -o - "$manifest" | grep -q CA92.1
test -s "$app/Assets.car"
if ! LC_ALL=C grep -aq 'Use the Local network code from your own Mac' "$app/YAMMobile"; then
    echo 'Missing LAN restriction. Build with -xcconfig ios/AppStore.xcconfig.' >&2
    exit 1
fi
echo 'Mobile store build has the LAN restriction, permission descriptions, assets and privacy manifest.'
