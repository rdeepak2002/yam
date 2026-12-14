#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/ghostty.sh
mode=${1:-debug}
case "$mode" in
    debug) cargo build --locked; flags=(-g -Onone -D DEBUG -j 4) ;;
    release) cargo build --locked --release; flags=(-O -whole-module-optimization) ;;
    *) echo "Usage: bash scripts/build.sh [debug|release]" >&2; exit 1 ;;
esac
identifier=dev.yam.workspace
case ${YAM_DEVELOPMENT:-0} in
    1) name=YAM-Dev; identifier=dev.yam.workspace.dev ;;
    qa) name=YAM-QA; identifier=dev.yam.workspace.qa ;;
    denied) name=YAM-Denied; identifier=dev.yam.workspace.denied; flags+=(-D YAM_TEST_DENIAL) ;;
    *) name=YAM ;;
esac
bundle=dist/$name.app
app="$bundle/Contents"
ghostty=.build/ghostty-1.4.0
kit=$ghostty/macos/GhosttyKit.xcframework/macos-arm64
mkdir -p "$app/MacOS" "$app/Helpers" "$app/Resources"
cp mac/Info.plist "$app/"
if [[ $name != YAM ]]; then
    plutil -replace CFBundleIdentifier -string "$identifier" "$app/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Info.plist"
fi
cp "target/$mode/yam" "$app/Helpers/yam"
cp mac/terminal.conf "$app/Resources/"
cp runtime/AGENTS.md runtime/theme_host.py themes/skyport.py "$app/Resources/"
if [[ ! -d "$app/Resources/terminfo" ]]; then
    cp -R "$ghostty"/zig-out/share/{terminfo,ghostty} "$app/Resources/"
    cp "$ghostty/LICENSE" "$app/Resources/Ghostty-LICENSE"
fi
xcrun swiftc -swift-version 6 -target arm64-apple-macos15.0 "${flags[@]}" \
    -I "$kit/Headers" shared/*.swift mac/*.swift "$kit/libghostty-internal.a" \
    -framework Carbon -framework AppKit -framework Metal -framework CoreText \
    -framework IOSurface -framework QuartzCore -lc++ -o "$app/MacOS/YAM"
codesign --force --sign - --identifier dev.yam.cli "$app/Helpers/yam"
codesign --force --sign - --identifier "$identifier" "$bundle"
cmp -s "$app/MacOS/YAM" "$app/Helpers/yam" && exit 1
"$app/Helpers/yam" --help | grep -q 'Control a running YAM workspace'
