#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/ghostty.sh
mode=${1:-debug}
case "$mode" in
    debug) cargo build --locked; flags=(-g -Onone -D DEBUG -j 4) ;;
    release)
        bash scripts/release-deps.sh
        cargo build --locked --release
        flags=(-O -whole-module-optimization -F .build/distribution/sparkle -framework Sparkle
               -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
        ;;
    *) echo "Usage: bash scripts/build.sh [debug|release]" >&2; exit 1 ;;
esac
identifier=dev.yam.workspace
case ${YAM_DEVELOPMENT:-0} in
    1) name=YAM-Dev; identifier=dev.yam.workspace.dev ;;
    qa) name=YAM-QA; identifier=dev.yam.workspace.qa ;;
    denied) name=YAM-Denied; identifier=dev.yam.workspace.denied; flags+=(-D YAM_TEST_DENIAL) ;;
    *) name=YAM ;;
esac
mkdir -p dist
stage=$(mktemp -d .build/staging.XXXXXX)
bundle=$stage/$name.app
app="$bundle/Contents"
ghostty=.build/ghostty-1.4.0
kit=$ghostty/macos/GhosttyKit.xcframework/macos-arm64
mkdir -p "$app/MacOS" "$app/Helpers" "$app/Resources"
cp mac/Info.plist "$app/"
if [[ ! -e .build/YAM.icns || docs/yam.svg -nt .build/YAM.icns || scripts/icon.swift -nt .build/YAM.icns ]]; then
    xcrun swift scripts/icon.swift
    iconutil --convert icns .build/YAM.iconset -o .build/YAM.icns
fi
cp .build/YAM.icns "$app/Resources/"
if [[ -n ${YAM_BUILD:-} ]]; then
    plutil -replace CFBundleVersion -string "$YAM_BUILD" "$app/Info.plist"
fi
if [[ -n ${YAM_VERSION:-} ]]; then
    plutil -replace CFBundleShortVersionString -string "$YAM_VERSION" "$app/Info.plist"
fi
if [[ $name != YAM ]]; then
    plutil -replace CFBundleIdentifier -string "$identifier" "$app/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Info.plist"
fi
cp "target/$mode/yam" "$app/Helpers/yam"
cp docs/migrate-herdr.md mac/terminal.conf "$app/Resources/"
cp runtime/AGENTS.md runtime/theme_host.py themes/skyport.py "$app/Resources/"
cp -R "$ghostty"/zig-out/share/{terminfo,ghostty} "$app/Resources/"
cp "$ghostty/LICENSE" "$app/Resources/Ghostty-LICENSE"
xcrun swiftc -swift-version 6 -target arm64-apple-macos15.0 "${flags[@]}" \
    -I "$kit/Headers" shared/*.swift mac/*.swift "$kit/libghostty-internal.a" \
    -framework Carbon -framework AppKit -framework Metal -framework CoreText \
    -framework IOSurface -framework QuartzCore -lc++ -o "$app/MacOS/YAM"
if [[ $mode == release ]]; then bash scripts/bundle.sh "$app"; fi
sign=(codesign --force --sign "${YAM_IDENTITY:--}")
if [[ -n ${YAM_IDENTITY:-} ]]; then sign+=(--options runtime --timestamp); fi
"${sign[@]}" --identifier dev.yam.cli "$app/Helpers/yam"
"${sign[@]}" --identifier "$identifier" "$bundle"
codesign --verify --deep --strict "$bundle"
cmp -s "$app/MacOS/YAM" "$app/Helpers/yam" && exit 1
"$app/Helpers/yam" --help | grep -q 'Control a running YAM workspace'
if [[ -d dist/$name.app ]]; then mv "dist/$name.app" "$stage/previous.app"; fi
mv "$bundle" dist/
if [[ -d $stage/previous.app ]]; then rm -rf "$stage/previous.app"; fi
rmdir "$stage"
