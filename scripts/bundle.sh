#!/bin/bash
# Prepare the native runtime before the outer bundle is signed.
set -euo pipefail
app=$1
deps=.build/distribution
resources="$app/Resources"
runtime="$resources/Runtime"
licenses="$resources/Licenses"
mkdir -p "$licenses"
cp "$deps/mux/tmux" "$app/Helpers/tmux"
strip -x "$app/Helpers/tmux"
cp "$deps/mux/COPYING" "$licenses/tmux.txt"
echo 'YAM build of tmux 3.8a. Modified xcalloc to explicitly clear allocations on macOS.' >> "$licenses/tmux.txt"
head -n 15 "$deps/mux/xmalloc.c" >> "$licenses/tmux.txt"
cp "$deps/event/LICENSE" "$licenses/libevent.txt"
cp "$deps/utf/LICENSE.md" "$licenses/utf8proc.md"

# Sign from the innermost executable out. Leave Sparkle's own signed
# components intact for local builds without a Developer ID.
sign=(codesign --force --sign "${YAM_IDENTITY:--}")
if [[ -n ${YAM_IDENTITY:-} ]]; then
    sign+=(--options runtime --timestamp)
fi
"${sign[@]}" "$app/Helpers/tmux"
"$app/Helpers/tmux" -V
if [[ ${2:-release} == debug ]]; then exit 0; fi

mkdir -p "$runtime/bin" "$runtime/lib" "$app/Frameworks"
cp -L "$deps/runtime/bin/python3" "$runtime/bin/python3"
# Only ship stdlib modules. No developer tools, installer, Tk or user packages.
rsync -a --exclude=site-packages --exclude=__pycache__ --exclude=ensurepip \
    --exclude=idlelib --exclude=tkinter --exclude='_tkinter.*' \
    "$deps/runtime/lib/python3.14" "$runtime/lib/"
ditto "$deps/sparkle/Sparkle.framework" "$app/Frameworks/Sparkle.framework"
cp -R "$deps/licenses/" "$licenses/Python"
cp "$deps/sparkle/LICENSE" "$licenses/Sparkle.txt"
if [[ -n ${YAM_IDENTITY:-} ]]; then
    framework="$app/Frameworks/Sparkle.framework/Versions/B"
    for file in "$framework"/XPCServices/*.xpc "$framework/Updater.app" "$framework/Autoupdate" "$framework"; do
        "${sign[@]}" "$file"
    done
fi
for file in "$runtime/bin/python3" "$runtime"/lib/python*/lib-dynload/*.so; do
    "${sign[@]}" "$file"
done
"$runtime/bin/python3" -IB -c 'import json, ssl, sqlite3, subprocess, termios, zlib'
