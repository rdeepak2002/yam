#!/bin/bash
# Print only the verified path so both the build and tests can consume it.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/fetch.sh
theme_revision=34cd4dab1a5816ed28c85caa110be2a11dcc6317
theme=".build/whisker-quest-$theme_revision.yam"
fetch "$theme" "https://raw.githubusercontent.com/rdeepak2002/yam-whisker-quest/$theme_revision/theme.yam" \
    4195c1ad8e59348928784a8efeb67dc80cd05743064c2e8e94b69193214be689 >&2
echo "$theme"
