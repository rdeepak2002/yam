#!/bin/bash
# Refresh the two site posters and README preview together after a film edit.
# Override the timestamp for a new cut, then inspect both themes before publishing.
set -euo pipefail
cd "$(dirname "$0")/../docs/gallery"
timestamp=${1:-57.933333}
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
for suffix in "" -dark; do
    ffmpeg -nostdin -v error -ss "$timestamp" -i "yam$suffix.mp4" \
        -vf scale=1600:900:flags=lanczos -frames:v 1 "$stage/film-still$suffix.png"
    test -s "$stage/film-still$suffix.png"
done
cp "$stage"/film-still{,-dark}.png .
cp film-still.png film-preview.png
