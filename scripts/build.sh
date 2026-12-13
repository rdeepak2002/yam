#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/ghostty.sh
mode=${1:-debug}
case "$mode" in
    debug) cargo build --locked; flags=(-g -Onone) ;;
    release) cargo build --locked --release; flags=(-O -whole-module-optimization) ;;
    *) echo "Usage: bash scripts/build.sh [debug|release]" >&2; exit 1 ;;
esac
bundle=dist/YAM.app
identifier=dev.yam.workspace
if [[ ${YAM_DEVELOPMENT:-0} == 1 ]]; then
    bundle=dist/YAM-Dev.app
    identifier=dev.yam.workspace.dev
fi
app="$bundle/Contents"
ghostty=.build/ghostty-1.4.0
kit=$ghostty/macos/GhosttyKit.xcframework/macos-arm64
mkdir -p "$app/MacOS" "$app/Helpers" "$app/Resources"
cp mac/Info.plist "$app/"
if [[ ${YAM_DEVELOPMENT:-0} == 1 ]]; then
    plutil -replace CFBundleIdentifier -string "$identifier" "$app/Info.plist"
    plutil -replace CFBundleName -string YAM-Dev "$app/Info.plist"
fi
cp "target/$mode/yam" "$app/Helpers/yam"
cp mac/terminal.conf "$app/Resources/"
cp runtime/AGENTS.md "$app/Resources/"
if [[ ! -d "$app/Resources/terminfo" ]]; then
    cp -R "$ghostty"/zig-out/share/{terminfo,ghostty} "$app/Resources/"
    cp "$ghostty/LICENSE" "$app/Resources/Ghostty-LICENSE"
fi
xcrun swiftc -swift-version 6 -target arm64-apple-macos15.0 "${flags[@]}" \
    -I "$kit/Headers" mac/*.swift "$kit/libghostty-internal.a" \
    -framework Carbon -framework AppKit -framework Metal -framework CoreText \
    -framework IOSurface -framework QuartzCore -lc++ -o "$app/MacOS/YAM"
codesign --force --sign - --identifier dev.yam.cli "$app/Helpers/yam"
codesign --force --sign - --identifier "$identifier" "$bundle"
cmp -s "$app/MacOS/YAM" "$app/Helpers/yam" && exit 1
"$app/Helpers/yam" --help | grep -q 'Control a running YAM workspace'
