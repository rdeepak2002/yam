#!/bin/bash
# Publish only an explicitly selected, tested public preview. Never upload a
# developer bundle, a private Git revision, or the rest of the build folder.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?Pass the public preview build directory}
action=${2:---verify-only}
case $action in
    --verify-only) ;;
    --publish) notes=${3:?Pass a short public release summary} ;;
    *) echo "Expected --verify-only or --publish" >&2; exit 1 ;;
esac
repo=rdeepak2002/yam-site
app="$output/YAM.app"
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == dev.yam.workspace ]]
[[ $(plutil -extract SUEnableAutomaticChecks raw "$plist") == false ]]
if plutil -extract SUFeedURL raw "$plist" >/dev/null 2>&1; then
    echo "Rebuild with YAM_PUBLIC_PREVIEW=1" >&2
    exit 1
fi
# Screen Recording may be granted to a development signature only. In
# that case exercise native windows on the corresponding signed build.
window_app=${YAM_WINDOW_TEST_APP:-$app}
codesign --verify --deep --strict "$window_app"
for key in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion; do
    expected=$(plutil -extract "$key" raw "$plist")
    actual=$(plutil -extract "$key" raw "$window_app/Contents/Info.plist")
    if [[ "$expected" != "$actual" ]]; then
        echo "Window test build differs from preview at $key" >&2
        exit 1
    fi
done
codesign --verify --deep --strict "$app"
codesign -dv "$app" 2>&1 | grep -Fx 'Signature=adhoc'
file="YAM-$version-arm64.dmg"
image="$output/$file"
test -f "$image" && test ! -L "$image" || exit 1
hdiutil verify "$image"
volume=$(mktemp -d)
trap 'if [[ -d "$volume/YAM.app" ]]; then hdiutil detach "$volume"; fi; rmdir "$volume"' EXIT
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$volume" "$image"
# Compare checksums and symlink targets without traversing Sparkle aliases.
changes=$(/usr/bin/rsync -rnclip --delete "$app/" "$volume/YAM.app/")
if [[ -n $changes ]]; then
    echo "Disk image differs from the tested app" >&2
    exit 1
fi
hdiutil detach "$volume"
# Exercise the packaged helpers in addition to the standalone development CLI.
# These tests need the foreground. Keep them serial, with disposable
# workspaces and a separate Chrome profile, before creating the release.
python3 tests/window_lifecycle.py "$window_app" --capture-quit
python3 tests/chrome_input.py "$window_app"
python3 tests/panel_selector.py "$window_app"
python3 tests/browser_upload.py "$app"
python3 tests/agent_sidebar.py "$app"
python3 tests/pane_navigation.py "$app"
python3 tests/editor_review.py "$app"
bash tests/installer.sh "$image"
YAM_TEST_EXECUTABLE="$app/Contents/Helpers/yam" bash scripts/check-agents.sh
python3 tests/desktop_soak.py "$app" --rounds 6
python3 tests/machine_selection.py "$app"
python3 tests/panel_tools.py "$app"
python3 tests/terminal_focus.py "$app"
codesign --verify --deep --strict "$app"
(cd "$output" && shasum -a 256 "$file" > "$file.sha256")
if [[ $action == --verify-only ]]; then exit 0; fi
[[ $(gh repo view "$repo" --json visibility --jq .visibility) == PUBLIC ]]
gh release create "v$version" "$image" "$image.sha256" -R "$repo" --target main --prerelease \
    --title "YAM $version for Mac · Apple silicon preview" \
    --notes "$notes

Requires Apple silicon and macOS 15 or later. Open the disk image and drag YAM to Applications. Apple hasn’t notarized this preview, so macOS may block opening it. Updates are manual."
# Pages refreshes on the release event. Keep the offline copy current too.
python3 scripts/pages/release.py docs/index.html
grep -Fq "/v$version/$file\"" docs/index.html
