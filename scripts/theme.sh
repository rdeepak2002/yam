#!/bin/bash
# Print only the verified path so both the build and tests can consume it.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/fetch.sh
theme_revision=96f2d0ec3e61a2fe6c6885707d42bf08b5a50918
theme=".build/whisker-quest-$theme_revision.yam"
fetch "$theme" "https://raw.githubusercontent.com/rdeepak2002/yam-whisker-quest/$theme_revision/theme.yam" \
    531b80f9c8a2da9c1fc89b8efe7d211189478ea1e92100ae623ba9293b48a986 >&2
echo "$theme"
