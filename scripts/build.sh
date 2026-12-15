#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/ghostty.sh
mode=${1:-debug}
case "$mode" in
    debug) cargo build --locked; flags=(-g -Onone -D DEBUG -j 4) ;;
    release)
        bash scripts/release-deps.sh
        # Rust includes dependency source paths in panic locations. Keep a
        # home directory containing spaces intact as a single rustc argument.
        sep=$'\x1f'
        rustflags=${CARGO_ENCODED_RUSTFLAGS-${RUSTFLAGS:-}}
        if [[ -z ${CARGO_ENCODED_RUSTFLAGS+x} ]]; then rustflags=${rustflags// /$sep}; fi
        CARGO_ENCODED_RUSTFLAGS="${rustflags:+$rustflags$sep}--remap-path-prefix=$HOME=/build" \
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
    lab) name=YAM-Lab; identifier=dev.yam.workspace.lab; flags+=(-D YAM_TEST_DENIAL) ;;
    denied) name=YAM-Denied; identifier=dev.yam.workspace.denied; flags+=(-D YAM_TEST_DENIAL) ;;
    *) name=YAM ;;
esac
bash scripts/terminal-deps.sh
output=${YAM_BUILD_DIR:-dist}
mkdir -p "$output"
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
if [[ ! -e .build/YAM-dark.icns || docs/yam-dark.svg -nt .build/YAM-dark.icns || scripts/icon.swift -nt .build/YAM-dark.icns ]]; then
    xcrun swift scripts/icon.swift --dark
    iconutil --convert icns .build/YAM-dark.iconset -o .build/YAM-dark.icns
fi
cp .build/YAM.icns "$app/Resources/ShellSprout.icns"
cp .build/YAM-dark.icns "$app/Resources/ShellSprout-dark.icns"
cp docs/gallery/blender-{light,dark}.png "$app/Resources/"
source scripts/fetch.sh
sounds=.build/sounds
mkdir -p "$sounds" "$app/Resources/Herdr"
source_url=https://raw.githubusercontent.com/motionharvest/herdr/9ec969d61593c09a0e9f823495c3725a0dc7e039
fetch "$sounds/done.mp3" "$source_url/assets/sounds/done.mp3" cb9c93492c808e33946edac2ab5915758267e65914bc4b794a5ca6dc6e655741
fetch "$sounds/request.mp3" "$source_url/assets/sounds/request.mp3" 44c077ce28a0a48cec29da204beb627fd17140e5bde1f92dbaecf3d478bdda6f
fetch "$sounds/LICENSE" "$source_url/LICENSE" a7fa24f74382fb3e4d320a608533a7c2999dbc0f780f1f734c8b891b31f0d9bd
cp "$sounds"/{done.mp3,request.mp3,LICENSE} "$app/Resources/Herdr/"
echo "Original Herdr notification MP3s (AGPL-3.0-or-later) from $source_url/assets/sounds" > "$app/Resources/Herdr/NOTICE"
if [[ -n ${YAM_BUILD:-} ]]; then
    plutil -replace CFBundleVersion -string "$YAM_BUILD" "$app/Info.plist"
fi
if [[ -n ${YAM_VERSION:-} ]]; then
    plutil -replace CFBundleShortVersionString -string "$YAM_VERSION" "$app/Info.plist"
fi
if [[ $name != YAM || ${YAM_PUBLIC_PREVIEW:-0} == 1 ]]; then
    plutil -remove SUFeedURL "$app/Info.plist"
    plutil -replace SUEnableAutomaticChecks -bool false "$app/Info.plist"
    plutil -replace CFBundleIdentifier -string "$identifier" "$app/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Info.plist"
fi
cp "target/$mode/yam" "$app/Helpers/yam"
cp docs/migrate-herdr.md mac/terminal.conf runtime/editor.lua "$app/Resources/"
theme=$(bash scripts/theme.sh)
cp "$theme" "$app/Resources/whisker-quest.yam"
bash scripts/quest.sh > "$app/Resources/quest.js"
cp assets/fonts/{Galmuri9.ttf,LICENSE-Galmuri-OFL.txt} "$app/Resources/"
cp runtime/AGENTS.md runtime/theme_host.py runtime/theme_language.py "$app/Resources/"
cp -R "$ghostty"/zig-out/share/{terminfo,ghostty} "$app/Resources/"
cp "$ghostty/LICENSE" "$app/Resources/Ghostty-LICENSE"
xcrun swiftc -swift-version 6 -target arm64-apple-macos15.0 "${flags[@]}" \
    -I "$kit/Headers" shared/*.swift mac/*.swift "$kit/libghostty-internal.a" \
    -framework Carbon -framework AppKit -framework Metal -framework CoreText \
    -framework IOSurface -framework QuartzCore -lc++ -o "$app/MacOS/YAM"
if [[ $mode == release ]]; then
    # Ghostty's static archive carries absolute paths in its debug map.
    # Strip only debug symbols before signing the executable below.
    xcrun strip -S "$app/MacOS/YAM"
fi
bash scripts/bundle.sh "$app" "$mode"
# A local Apple Development identity keeps the app's designated requirement
# stable without invoking release notarization or using the update key.
sign=(codesign --force --sign "${YAM_IDENTITY:-${YAM_LOCAL_IDENTITY:--}}")
if [[ -n ${YAM_IDENTITY:-} ]]; then sign+=(--options runtime --timestamp); fi
"${sign[@]}" --identifier dev.yam.cli "$app/Helpers/yam"
if [[ -n ${YAM_IDENTITY:-} ]]; then sign+=(--entitlements mac/YAM.entitlements); fi
"${sign[@]}" --identifier "$identifier" "$bundle"
codesign --verify --deep --strict "$bundle"
cmp -s "$app/MacOS/YAM" "$app/Helpers/yam" && exit 1
"$app/Helpers/yam" --help | grep -q 'Control a running YAM workspace'
if [[ -d $output/$name.app ]]; then mv "$output/$name.app" "$stage/previous.app"; fi
mv "$bundle" "$output/"
if [[ -d $stage/previous.app ]]; then rm -rf "$stage/previous.app"; fi
rmdir "$stage"
