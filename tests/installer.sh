#!/bin/bash
# Install into a new path with spaces, without changing the user's Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
image=${1:?Pass the release dmg path}
testdir=$(mktemp -d /tmp/yam-install.XXXXXX)
volume="$testdir/mount"
destination="$testdir/Test Applications/YAM.app"
mkdir "$volume" "$testdir/Test Applications"
trap 'if [[ -d "$volume/YAM.app" ]]; then hdiutil detach "$volume"; fi; rm -rf "$testdir"' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$volume" "$image"
test "$(readlink "$volume/Applications")" = /Applications
ditto "$volume/YAM.app" "$destination"
hdiutil detach "$volume"
codesign --deep --strict --verify "$destination"
contents="$destination/Contents"
if LC_ALL=C grep -aFq -- "$HOME/" "$contents/MacOS/YAM" "$contents/Helpers/yam"; then
    echo "A release executable contains the build user's home directory." >&2
    exit 1
fi
python="$contents/Resources/Runtime/bin/python3"
tools="$contents/Helpers"
# Existing tests use python3 in the demo pane as well as the internal YAM driver.
env -u YAM_PANE YAM_TEST_EXECUTABLE="$tools/yam" \
    PATH="$tools:$contents/Resources/Runtime/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "$python" -B tests/sessions.py
# A writable Python bundle must not add bytecode files under the signing seal.
codesign --deep --strict --verify "$destination"
