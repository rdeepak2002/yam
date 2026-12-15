#!/bin/bash
# Print only the verified path so both the build and tests can consume it.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/fetch.sh
theme_revision=0d6d0dcfc13cc3f5dc76f49179011ada24ba18b7
theme=".build/whisker-quest-$theme_revision.yam"
fetch "$theme" "https://raw.githubusercontent.com/rdeepak2002/yam-whisker-quest/$theme_revision/theme.yam" \
    dafa1383a836edba489ca4e61a12d2c90e316b7c8c85645212ea89cd90693062 >&2
echo "$theme"
