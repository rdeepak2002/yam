#!/bin/bash
# Stage only public web assets. Never export a checkout, a .git directory,
# private engineering notes, builds, recordings or the app source.
set -euo pipefail
cd "$(dirname "$0")/.."
target=$(mktemp -d .build/site.XXXXXX)
mkdir "$target/gallery" "$target/fonts"
cp docs/{index.html,mobile.html,site.css,site.js,yam.svg,yam-dark.svg} "$target"
cp docs/fonts/{barlowcondensed,yellowtail}{.ttf,-LICENSE.txt} "$target/fonts/"
cp docs/gallery/{field,blender,editor,review,machines,quest,duo}-{light,dark}.png "$target/gallery/"
cp docs/gallery/{Kestrel.png,film-still.png,film-still-dark.png,miami.webp,yam.mp4,yam-dark.mp4,yam.vtt} "$target/gallery/"
if grep -Ei '(github.com|githubusercontent.com)/rdeepak2002/yam([^[:alnum:]_-]|$)|git clone|\.zip' "$target"/*.{html,css,js}; then exit 1; fi
# Public delivery logic only. Pages stages web assets separately from CI files.
mkdir -p "$target/.github/workflows"
cp scripts/pages/site.yml "$target/.github/workflows/"
cp scripts/pages/release.py "$target/.github/"
touch "$target/.nojekyll"
echo "$target"
