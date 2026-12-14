#!/bin/bash
# Create a drag-to-Applications image, optionally notarize, then sign the feed.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${YAM_BUILD_DIR:-dist}
app="$output/YAM.app"
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Expected a numeric release version.' >&2; exit 1; }
[[ -d "$app/Contents/Frameworks/Sparkle.framework" ]] || { echo 'Build release first.' >&2; exit 1; }
codesign --verify --deep --strict "$app"
stage=$(mktemp -d .build/installer.XXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/volume" "$stage/feed"
ditto "$app" "$stage/volume/YAM.app"
ln -s /Applications "$stage/volume/Applications"
artifact="YAM-$version-arm64.dmg"
image="$stage/feed/$artifact"
hdiutil create -volname YAM -format UDZO -fs HFS+ -srcfolder "$stage/volume" "$image"
if [[ -n ${YAM_IDENTITY:-} ]]; then
    codesign --force --sign "$YAM_IDENTITY" --timestamp "$image"
    xcrun notarytool submit "$image" --keychain-profile "${YAM_NOTARY_PROFILE:?Set YAM_NOTARY_PROFILE}" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
else
    echo "Local ad-hoc build. This image is not Apple notarized."
fi
hdiutil verify "$image"
if [[ ${1:-} == --feed ]]; then
    tools=.build/distribution/sparkle/bin
    account=dev.yam.workspace
    if [[ $("$tools/generate_keys" --account "$account" -p) != "$(plutil -extract SUPublicEDKey raw "$plist")" ]]; then
        echo "The Sparkle key for this app is unavailable." >&2
        exit 1
    fi
    "$tools/generate_appcast" --account "$account" \
        --download-url-prefix "https://github.com/rdeepak2002/yam/releases/download/v$version/" "$stage/feed"
    "$tools/sign_update" --account "$account" --verify "$stage/feed/appcast.xml"
    mv "$stage/feed/appcast.xml" "$output/appcast.xml"
fi
mv "$image" "$output/$artifact"
shasum -a 256 "$output/$artifact"
