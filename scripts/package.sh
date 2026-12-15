#!/bin/bash
# Create a drag-to-Applications image, optionally notarize, then sign the feed.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${YAM_BUILD_DIR:-dist}
app="$output/YAM.app"
plist="$app/Contents/Info.plist"
if [[ ${1:-} == --feed ]]; then
    [[ -n ${YAM_IDENTITY:-} && -n ${YAM_NOTARY_PROFILE:-} ]] || {
        echo "An update feed requires a signed and notarized release." >&2
        exit 1
    }
    [[ ${YAM_BUILD:-} =~ ^[1-9][0-9]*$ && $YAM_BUILD == "$(plutil -extract CFBundleVersion raw "$plist")" ]] || {
        echo "Set YAM_BUILD to the release build number before generating the feed." >&2
        exit 1
    }
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and identifier "dev.yam.workspace"' "$app"
fi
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
        --download-url-prefix "https://github.com/rdeepak2002/yam-site/releases/download/v$version/" "$stage/feed"
    "$tools/sign_update" --account "$account" --verify "$stage/feed/appcast.xml"
    mv "$stage/feed/appcast.xml" "$output/appcast.xml"
fi
mv "$image" "$output/$artifact"
shasum -a 256 "$output/$artifact"
